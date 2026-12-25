--[[
What the plugin shows: small messages, and a sync with one message that can stop
it and then a report. And what happens by itself: a book that is opened gets the
position and the highlights that waited for it, and what the owner changes while
Wi-Fi is on is sent soon after, and before the device sleeps.

A sync blocks the screen while it talks to the computer. It runs inside
KOReader's Trapper, which shows the message, and another line only while articles
are downloaded. Before each request it asks whether to stop, and a tap on the
message is looked for then, so a stop takes effect after the request under way.

`plugin` is the plugin instance (main.lua): plugin.ui is KOReader's file browser
or reader, and plugin.newest the instance whose screens are there now.
]]

local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local PluginShare = require("pluginshare")
local TextViewer = require("ui/widget/textviewer")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Kodoc = require("readlater.kodoc")
local Library = require("readlater.library")
local Server = require("readlater.server")
local Sync = require("readlater.sync")

local SyncUI = {}

-- Seconds until the next look whether the message of a sync was tapped, and
-- how long a look takes. KOReader ignores taps for the first 0.8 seconds of
-- a message, so an earlier look would lose them.
local LOOK_FOR_TAP = 1
local LOOK = 0.1
-- Sending what the owner just changed, in seconds: after a choice in the
-- menu, without a touch after a change in the book, until the next look
-- while something else is on the screen, for the sending (the screen stands
-- still meanwhile), and without a try of its own after one that failed: away
-- from home each try takes a few seconds.
local AT_ONCE = 0.5
local UNTOUCHED = 4
local LOOK_AGAIN = 2
local SEND_LIMIT = 10
local LEAVE_ALONE = 600

-- Messages.

-- Shows a message until it is tapped. after_work: a tap from before it was there
-- does not close it.
function SyncUI.tell(text, after_work)
    UIManager:show(InfoMessage:new{ text = text, flush_events_on_show = after_work })
end

-- Shows a line at the top of the screen for a few seconds.
function SyncUI.notice(text)
    UIManager:show(Notification:new{ text = text })
end

-- Shows a long text to page through.
function SyncUI.show_text(title, text)
    UIManager:show(TextViewer:new{ title = title, text = text })
end

-- Shows a message while action() blocks the screen, and returns what it returns.
function SyncUI.busy(text, action)
    local info = InfoMessage:new{ text = text }
    UIManager:show(info)
    UIManager:forceRePaint()
    local a, b = action()
    UIManager:close(info)
    return a, b
end

-- Wi-Fi.

function SyncUI.online()
    return NetworkMgr:isWifiOn() and NetworkMgr:isConnected()
end

-- Runs action once Wi-Fi is connected. KOReader turns it on, and says so when
-- that does not work. The owner can go to another book meanwhile.
function SyncUI.with_wifi(action)
    if NetworkMgr:isConnected() then
        action()
    elseif NetworkMgr.pending_connection then
        SyncUI.tell(_("Wi-Fi is still connecting from an earlier request. Try again in a moment."))
    else
        NetworkMgr:turnOnWifiAndWaitForConnection(action)
    end
end

-- A sync.

-- The record of the book open in this plugin's reader, and the store it is in;
-- nil when no book is open or it is not an article.
function SyncUI.open_record(plugin)
    local doc = plugin.ui and plugin.ui.document
    local store = doc and Library.open("api.json")
    if not store then
        return nil
    end
    -- Only files of that name: whether two paths are one file asks the disk.
    local name = doc.file:match("[^/]*$")
    for __, record in store:each() do
        if record.file and record.file:match("[^/]*$") == name and Kodoc.is_open(plugin.ui, record.file) then
            return record, store
        end
    end
end

-- True while a sync runs: it lets KOReader's loop turn between requests, and two
-- must never work on one library. Whoever starts one asks first.
local running = false

-- Runs a sync and returns its report, or nil and what to tell the owner. ctx has
-- the optional parts of sync.lua's, and seconds, when it all has to be over.
function SyncUI.engine(plugin, ctx)
    local why
    ctx.store, why = Library.open("api.json")
    if not ctx.store then
        return nil, T(_("The plugin's library file could not be read, so nothing was changed: %1"), why)
    end
    if not ctx.only then
        ctx.books, why = Library.open("api-books.json")
        if not ctx.books then
            return nil, T(_("The plugin's record of your books could not be read, so nothing was changed: %1"), why)
        end
    end
    ctx.ui, ctx.server = plugin.ui, Server.new(ctx.seconds)
    -- The device must not go to sleep in the middle.
    local paused = PluginShare.pause_auto_suspend
    PluginShare.pause_auto_suspend = true
    running = true
    local ok, report = xpcall(function() return Sync.run(ctx) end, debug.traceback)
    running = false
    PluginShare.pause_auto_suspend = paused
    -- Files came and went: the file browser shows them.
    if not ctx.sending and plugin.ui.file_chooser then
        plugin.ui.file_chooser:refreshPath()
    end
    if not ok then
        logger.err("readlater: the sync failed:", report)
        return nil, T(_("The sync stopped on a fault in the plugin. What was done so far is saved.\n\n%1"),
            tostring(report):match("^[^\n]*"))
    end
    return report
end

-- What to say about what stopped a sync.
local function failure_text(r)
    if r.kind == "secret" then
        return T(_("%1 does not know this e-reader. Pair it again: Settings > Pair with your computer."), r.error)
    elseif r.kind == "cert" then
        return _("The computer that answers is not one this e-reader is paired with, so nothing was sent to it. If Cobble was set up anew there, pair again: Settings > Pair with your computer.")
    elseif r.kind == "status" then
        return T(_("Your computer could not do it (%1). Try again later."), r.error)
    elseif r.kind == "bad_reply" then
        return T(_("Your computer sent an answer the plugin does not understand: %1"), r.error)
    elseif r.kind == "save" then
        return T(_("The plugin could not write its own file: %1"), r.error)
    end
    return T(_("Your computer could not be reached: %1\n\nIt has to be awake and on the same Wi-Fi, with Cobble running."), r.error)
end

-- The report of a sync as text, and whether it has a list of problems (then it is
-- long).
local function report_text(report)
    local lines, stopped, problems = {}, report.stopped, report.problems
    local sent, taken = report.sent, report.taken
    if report.ok then
        lines[1] = _("Sync finished.")
    elseif stopped.kind == "cancelled" then
        lines[1] = _("Sync stopped. What was done so far is saved; Sync again does the rest.")
    else
        lines[1] = T(_("Sync stopped. %1\n\nWhat was done so far is saved; Sync again does the rest."),
            failure_text(stopped))
    end
    -- A block of the lines with a number, after an empty line.
    local function block(list)
        local before = #lines
        for __, line in ipairs(list) do
            if line[1] > 0 then
                if #lines == before then
                    lines[#lines + 1] = ""
                end
                lines[#lines + 1] = line[2] .. ": " .. line[1]
            end
        end
        return #lines > before
    end
    local did_something = block{
        { sent.links, _("Links saved to Obsidian") },
        { taken.articles, _("Articles downloaded") },
        { report.removed, _("Articles that left the device") },
        { sent.highlights, _("Highlights sent to Obsidian") },
        { sent.notes, _("Notes sent to Obsidian") },
        { sent.deleted, _("Highlights deleted in Obsidian") },
        { sent.positions, _("Reading positions sent") },
        { report.books, _("Highlights in your books sent to Obsidian") },
        { sent.edits, _("Articles whose note was sent") },
        { sent.moved, _("Articles archived or moved to Later") },
        { taken.highlights, _("Highlights taken from Obsidian") },
        { taken.notes, _("Notes taken from Obsidian") },
        { taken.positions, _("Reading positions taken from Obsidian") },
        { report.placed, _("Highlights placed in their books") },
        { report.drawings or 0, _("Pages of drawings sent") },
    }
    if not did_something and report.ok and #problems == 0 then
        lines[#lines + 1] = _("Nothing had changed on either side.")
    end
    -- How things stand, whatever this sync did.
    block{
        { report.links, _("Links that wait for the next Sync") },
        { report.pending, _("Highlights that wait for their book to be opened") },
        { report.unplaced, _("Highlights not found in the text") },
    }
    if report.drawings_wait then
        lines[#lines + 1] = ""
        lines[#lines + 1] = _("Draw could not reach the Mac. New drawings go with the next Sync.")
    end
    if #problems > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = T(_("To look at (%1):"), #problems)
        for __, p in ipairs(problems) do
            lines[#lines + 1] = "• " .. (p.title and p.title .. ": " or "") .. p.text
        end
    end
    return table.concat(lines, "\n"), #problems > 0
end

function SyncUI.show_report(report)
    local text, is_long = report_text(report)
    if is_long then
        SyncUI.show_text(_("Obsidian sync"), text)
    else
        SyncUI.tell(text, true)
    end
end

-- How the last whole sync went, as one line for the menu.
function SyncUI.last_line()
    local last = Library.settings():get("last_sync")
    if not last.tried then
        return _("Last sync: never")
    end
    return T(_("Last sync: %1"), os.date("%d %b %H:%M", last.tried))
        .. (last.finished and "" or _(", not finished"))
end

-- Whether Trapper's message was tapped since it is there. Trapper itself only
-- looks when it shows another text, which costs a refresh of the screen. This
-- gives KOReader's loop a turn; a tap closes the message, which resumes this
-- coroutine with false.
local function tapped()
    local co = coroutine.running()
    local function go_on() coroutine.resume(co, true) end
    UIManager:scheduleIn(LOOK, go_on)
    if coroutine.yield() then
        return false
    end
    UIManager:unschedule(go_on)
    return true
end

-- The sync itself, inside Trapper.
local function sync(plugin)
    local stopped, shown, looked = false, nil, nil
    local function progress(text)
        if not stopped and not Trapper:info(text) then
            stopped = true
        end
        shown, looked = text, Server.now()
    end
    local function cancelled()
        if not stopped and Server.now() - looked >= LOOK_FOR_TAP then
            if not tapped() then
                looked = Server.now()
            elseif Trapper:confirm(_("Stop the sync?"), _("Continue"), _("Stop")) then
                stopped = true
            else
                progress(shown)
            end
        end
        return stopped
    end
    Trapper:setPausedText(_("Stop the sync?"), _("Stop"), _("Continue"))
    progress(_("Syncing with Obsidian…"))
    local report, why = SyncUI.engine(plugin, { progress = progress, cancelled = cancelled })
    if report and report.ok then
        -- kobo-draw, when it is installed, sends its drawings to the Mac, which
        -- puts them in the vault. What it cannot send now goes the next time.
        UIManager:broadcastEvent(Event:new("KoboDrawSendNotes", function(result)
            report.drawings = result.sent
            report.drawings_wait = result.reason == "no_answer" or result.reason == "failed"
        end))
    end
    Trapper:reset()
    Library.settings():set("last_sync", { tried = os.time(), finished = report ~= nil and report.ok,
        text = report and report_text(report) or why })
    if report then
        SyncUI.show_report(report)
    else
        SyncUI.tell(why, true)
    end
end

-- Read later > Sync.
function SyncUI.run(plugin)
    if not Library.settings():is_paired() then
        SyncUI.tell(_("This e-reader is not paired with your computer yet. Settings > Pair with your computer says how."))
        return
    end
    SyncUI.with_wifi(function()
        if running then
            SyncUI.tell(_("A sync is already running."))
            return
        end
        Trapper:wrap(function() sync(plugin.newest) end)
    end)
end

-- A book was opened (plugin.ui is the reader).
function SyncUI.opened(plugin)
    local record, store = SyncUI.open_record(plugin)
    if record and Sync.opened(store, record, plugin.ui) then
        SyncUI.notice(_("Moved to your place in Obsidian."))
    end
end

--[[
Sending what the owner changed while Wi-Fi is on. The change is kept in
the library or the book first, as always, so nothing depends on this: what
is not sent here waits for the next Sync. Wi-Fi is never turned on for it.

The screen stands still during a request. So it waits until the reader or
the file browser is on top, not a menu, a dialog or another plugin's page,
and what was not asked for in the menu also waits until nobody touched the
screen for a few seconds: a pen that writes meanwhile must not lose a
stroke.
]]

-- The ids of the articles to send; whether the owner chose something in the
-- menu and is told how it went; the scheduled look at them; whether the
-- screen was touched since the last look; until when nothing is sent
-- unasked.
local queue, asked, look, touched, leave_alone_until = {}, false, nil, false, 0

-- Notes every touch, before any plugin takes it for itself.
local watching = false
local function watch_touches()
    if not watching then
        watching = true
        Device.input:registerEventAdjustHook(function() touched = true end)
    end
end

-- Sends what waits: the links and what changed in the articles `only` (a set
-- of ids), without it in every article and book. Returns whether all of it
-- went, nil when nothing waited.
local function send(plugin, only, is_shown)
    local store = Library.open("api.json")
    if not store or not Sync.waiting{ store = store, books = not only and Library.open("api-books.json") or nil,
            ui = plugin.ui, only = only, sending = true } then
        return nil
    end
    local function run()
        return SyncUI.engine(plugin, { only = only, sending = true, seconds = SEND_LIMIT })
    end
    local report
    if is_shown then
        report = SyncUI.busy(_("Sending to Obsidian…"), run)
    else
        report = run()
    end
    local is_sent = report ~= nil and report.ok and #report.problems == 0
    if not is_sent then
        leave_alone_until = Server.now() + LEAVE_ALONE
    end
    return is_sent
end

local function can_send()
    return Library.settings():is_paired() and SyncUI.online()
end

-- The device goes to sleep (main.lua) and waits for this. Returns whether there
-- was something to send.
function SyncUI.before_sleep(plugin)
    return can_send() and not running and send(plugin, nil, true) ~= nil
end

local schedule

local function send_queue(plugin)
    if not can_send() then
        queue, asked = {}, false
        return
    end
    if running or UIManager:getTopmostVisibleWidget() ~= plugin.ui then
        schedule(plugin, LOOK_AGAIN)
        return
    elseif touched and not asked then
        schedule(plugin, UNTOUCHED)
        return
    end
    local ids, told = queue, asked
    queue, asked = {}, false
    local open = SyncUI.open_record(plugin)
    if open then
        ids[open.id] = true
    end
    if told or Server.now() >= leave_alone_until then
        local sent = send(plugin, ids, told)
        if told and sent ~= nil then
            SyncUI.notice(sent and _("Sent to Obsidian.") or _("Not sent. It waits for the next Sync."))
        end
    end
end

function schedule(plugin, seconds)
    if look then
        UIManager:unschedule(look)
    end
    touched = false
    look = function()
        look = nil
        -- The screens may have changed since: the newest instance has them.
        local newest = plugin.newest
        if newest then
            newest:guarded(false, function() send_queue(newest) end)
        end
    end
    UIManager:scheduleIn(seconds, look)
end

-- The owner chose something for an article in the menu, or saved a link (id is
-- nil).
function SyncUI.send_now(plugin, id)
    if id then
        queue[id] = true
    end
    asked = true
    schedule(plugin, AT_ONCE)
end

-- The book in this plugin's reader is being closed: where the owner is in it
-- is sent soon after, when its sidecar is written and like every
-- change with Wi-Fi on (send_queue), so closing does not wait for it.
function SyncUI.closed(plugin)
    local record = SyncUI.open_record(plugin)
    if record then
        queue[record.id] = true
        watch_touches()
        schedule(plugin, UNTOUCHED)
    end
end

-- The owner changed a highlight of the open book, or turned a page. The
-- second is there because KOReader tells nobody when a note is changed.
function SyncUI.send_soon(plugin, changed)
    if changed then
        Kodoc.note_contexts(plugin.ui)
    end
    local record = changed and SyncUI.open_record(plugin)
    if record then
        queue[record.id] = true
    end
    if record or not (changed or look) then
        watch_touches()
        schedule(plugin, UNTOUCHED)
    end
end

return SyncUI
