--[[
A sync when the device goes to sleep, once a day, and also when
something waits to be sent, at most once an hour.

KOReader sleeps through UIManager.event_handlers.Suspend, which draws the
sleep screen, turns Wi-Fi off and suspends. This module wraps that handler
once, runs a sync first when one is due, and then calls what it replaced.
Other plugins that wrap it the same way (ereader-dashboard, kobo-readwise)
work before or after this one, because each calls the one it replaced; so the saved
handler is never put back, which would cut out a wrapper added later.

The one promise: the device goes to sleep. What the wrapper replaced is
called exactly once for every sleep, after a fault too (finish), and a
sync that got stuck is given up after GIVE_UP seconds. The only exception
is a cover that was opened again during the sync: the owner is back, and
the device stays awake.

One Wi-Fi session for everyone: Wi-Fi is left as it is for the next
wrapper and for KOReader's handler, which turns it off itself. Also while it
still connects: KOReader refuses a second attempt then, so the next wrapper
does not wait for Wi-Fi again, and one press of the power button leads to
sleep. Only KOReader's wifi_was_on is put back, so it does not turn Wi-Fi on
at the next wake up because of this sync.

The sync runs in a coroutine that gives KOReader's loop a turn before each
request, so that a press of the power button is seen. It then means "sleep
now". Two things need care there:
- KOReader powers the device off when the button is held for two seconds,
  by scheduling poweroff_action at the press and unscheduling it at the
  release. With a slow request in between, the release would be read too
  late. So the action is taken off the schedule after every turn.
- A press during the last request would be read when the device already
  sleeps, and wake it. So there is one more, longer turn at the end.
]]

local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local SyncUI = require("readlater.sync_ui")
local now = SyncUI.now

local Sleep = {}

-- Due when the last sync that finished is this old, and the last one tried
-- too: a day without Wi-Fi must not slow down every sleep. In seconds.
Sleep.EVERY = 20 * 3600
Sleep.TRY_AGAIN = 2 * 3600
-- The same when something waits to be sent.
Sleep.WAITING = 3600
-- Percent of battery under which there is no sync, unless charging.
Sleep.BATTERY = 15
-- Seconds: for Wi-Fi to connect, for one request, for the whole sync, and
-- until a sync that does not come back is left behind.
Sleep.CONNECT = 20
Sleep.REQUEST = 15
Sleep.LIMIT = 120
Sleep.GIVE_UP = 240
-- Seconds of a turn of KOReader's loop: before a request, while Wi-Fi
-- connects, and before the device sleeps.
Sleep.TURN = 0.1
Sleep.WIFI_TURN = 0.25
Sleep.LAST_TURN = 0.3
-- Seconds the device waits at most for a button that is still held down: a
-- release that is read when it sleeps wakes it.
Sleep.RELEASE = 30

-- The handler this module replaced, the function that gives the newest
-- plugin instance, and the sync under way.
local original, current, running

-- Seconds since `at`; long ago when it is not known or the clock was set
-- back since.
local function age(at)
    local seconds = os.time() - (tonumber(at) or 0)
    return seconds >= 0 and seconds or math.huge
end

function Sleep.due(plugin)
    local settings = plugin.shared.settings
    if not settings:get("sleep_sync") or not settings:is_paired() or SyncUI.is_running() then
        return false
    end
    local power = Device:getPowerDevice()
    if power:getCapacity() < Sleep.BATTERY and not power:isCharging() then
        return false
    end
    local last = settings:get("last_sync")
    if age(last.done) >= Sleep.EVERY and age(last.tried) >= Sleep.TRY_AGAIN then
        return true
    end
    -- After a try that failed the longer pause counts here too.
    return age(last.tried) >= (last.done == last.tried and Sleep.WAITING or Sleep.TRY_AGAIN)
        and SyncUI.anything_waiting(plugin)
end

-- The cover closed, before or during this, and is open now.
local function reopened(run)
    return run.by_cover and not Device.is_cover_closed
end

local function stopped(run)
    return run.skip or run.done or reopened(run) or now() >= run.deadline
end

-- Lets KOReader's loop run for `seconds`; only inside the coroutine.
local function turn(run, seconds)
    local co = coroutine.running()
    UIManager:scheduleIn(seconds, function() coroutine.resume(co) end)
    coroutine.yield()
    if UIManager.poweroff_action and UIManager:unschedule(UIManager.poweroff_action) then
        run.pressed, run.skip = true, true
    end
end

local function hide(run)
    if run.message then
        UIManager:close(run.message)
        run.message = nil
    end
end

-- The message on the screen, with a line of what takes long, at most once a
-- second: e-ink is slow.
local function show(run, text)
    if run.done or (run.shown and now() - run.shown < 1) then
        return
    end
    hide(run)
    run.message = InfoMessage:new{
        text = _("Syncing with Obsidian before sleep…\nPress the power button to skip.")
            .. (text and "\n\n" .. text or ""),
        dismissable = false,
    }
    UIManager:show(run.message)
    UIManager:forceRePaint()
    run.shown = now()
end

-- True once Wi-Fi is connected, turned on for this when it was off.
local function connect(run)
    if NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then
        return true
    end
    show(run, _("Waiting for Wi-Fi…"))
    local limit = now() + Sleep.CONNECT
    local wifi_was_on = NetworkMgr.wifi_was_on == true
    -- true: under way; false: failed, and KOReader cleared wifi_was_on; nil:
    -- an earlier attempt still runs, whose wifi_was_on is not ours to change.
    local started = NetworkMgr:enableWifi(nil, false)
    if started ~= nil then
        run.wifi_was_on = wifi_was_on
    end
    run.turned_on = started == true
    while started ~= false do
        -- pending_connection ends once KOReader has settled on the result.
        if not NetworkMgr.pending_connection then
            return NetworkMgr:isConnected() == true
        end
        if stopped(run) or now() >= limit then
            return false
        end
        turn(run, Sleep.WIFI_TURN)
    end
    return false
end

local function work(run)
    local plugin = run.plugin
    if not connect(run) then
        SyncUI.remember(plugin, true, stopped(run) and _("The sync was skipped before Wi-Fi was connected.")
            or _("Wi-Fi did not connect, so nothing was synced."))
        return
    end
    run.shown = nil
    show(run)
    run.deadline = now() + Sleep.LIMIT
    local report, why = SyncUI.engine(plugin, {
        progress = function(text) show(run, text) end,
        cancelled = function()
            turn(run, Sleep.TURN)
            return stopped(run)
        end,
        deadline = Sleep.REQUEST,
    })
    SyncUI.remember(plugin, true, report and SyncUI.report_text(report) or why, report and report.ok)
end

local function clean_up(run, stay_awake)
    UIManager:unschedule(run.give_up)
    UIManager:allowStandby()
    hide(run)
    -- KOReader's handler turns off the Wi-Fi it sees.
    if run.turned_on and (stay_awake or not NetworkMgr:isWifiOn()) then
        NetworkMgr:disableWifi()
    end
    if run.wifi_was_on ~= nil then
        NetworkMgr.wifi_was_on = run.wifi_was_on
        G_reader_settings:saveSetting("wifi_was_on", run.wifi_was_on)
    end
end

-- Ends the run, once: puts everything back, then lets the device sleep,
-- from KOReader's loop and not from inside the coroutine.
local function finish(run)
    if run.done then
        return
    end
    run.done = true
    UIManager:nextTick(function()
        local stay_awake = reopened(run)
        local ok, err = pcall(clean_up, run, stay_awake)
        if not ok then
            logger.err("readlater: cleaning up after the sync before sleep failed:", err)
        end
        running = nil
        if not stay_awake then
            original()
        end
    end)
end

local function start(plugin)
    local run = {
        plugin = plugin,
        by_cover = Device.is_cover_closed == true,
        deadline = math.huge,
    }
    run.give_up = function()
        logger.err("readlater: the sync before sleep did not come back, sleeping without it")
        finish(run)
    end
    running = run
    UIManager:preventStandby()
    UIManager:scheduleIn(Sleep.GIVE_UP, run.give_up)
    coroutine.resume(coroutine.create(function()
        local ok, err = xpcall(function()
            -- Kept first, so that a sync that ends badly is not tried at
            -- every sleep.
            SyncUI.remember(plugin, true, _("The sync was cut off."))
            work(run)
        end, debug.traceback)
        if not ok then
            logger.err("readlater: the sync before sleep failed:", err)
        end
        ok, err = pcall(function()
            turn(run, Sleep.LAST_TURN)
            local limit = now() + Sleep.RELEASE
            while run.pressed and now() < limit do
                turn(run, Sleep.LAST_TURN)
            end
        end)
        if not ok then
            logger.err("readlater:", err)
        end
        finish(run)
    end))
end

local function on_suspend()
    if running then
        if Device.is_cover_closed and not running.by_cover then
            -- The cover, after the button that started this: no second press.
            running.by_cover = true
        else
            -- The button again: it was released, and means "sleep now".
            running.pressed, running.skip = false, true
        end
        return
    end
    local plugin = current()
    local due = false
    -- Already asleep (the charger, the cover of a sleeping device): KOReader
    -- only goes back to sleep.
    if plugin and not Device.screen_saver_mode then
        plugin:guarded(false, function() due = Sleep.due(plugin) end)
    end
    if due then
        start(plugin)
    else
        original()
    end
end

-- Wraps KOReader's handler, once per KOReader start. get_plugin returns the
-- newest plugin instance (main.lua), or nil.
function Sleep.install(get_plugin)
    current = get_plugin
    if original or not UIManager.event_handlers.Suspend then
        return
    end
    original = UIManager.event_handlers.Suspend
    UIManager.event_handlers.Suspend = on_suspend
end

return Sleep
