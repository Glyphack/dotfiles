--[[
Sync on the screen (sync_ui.lua) over the stand-ins of
tests/fake_koreader.lua. The sync engine itself is a stand-in here
(package.loaded["readlater.sync"] for the length of a case): these
tests are about what the owner sees and what the engine is handed.
]]

local T = require("helper")
local FakeHttps = require("fake_https")
local KO = require("fake_koreader")
local Settings = require("readlater.settings")
local Sides = require("readlater.sides")

local SyncUI = KO.load("sync_ui")
local UIManager = KO.UIManager
local with_engine = KO.with_engine

local TOKEN = "made-up-token-for-the-tests-0123456789"
local HOME = "/mnt/onboard"

local function report(fields)
    local r = {
        ok = true,
        sent = { links = 0, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 },
        taken = { articles = 0, highlights = 0, notes = 0, positions = 0 },
        placed = 0, unplaced = 0, pending = 0, removed = 0, links = 0, waiting = 0, books = 0,
        problems = {}, side = Sides.api,
    }
    for k, v in pairs(fields or {}) do
        r[k] = v
    end
    return r
end

-- A plugin instance in the file browser that syncs with the API. opts: token (false for none),
-- wifi (false: it does not come on).
local function plugin(opts)
    opts = opts or {}
    KO.reset()
    local settings = Settings.new(KO.settings_store(), HOME)
    assert(settings:set("cafile", "/test/ca.pem"))
    assert(settings:set("side", "api"))
    assert(settings:set("api_base", "https://api.example"))
    if opts.token ~= false then
        assert(settings:set("token", TOKEN))
    end
    local web = FakeHttps.new{ hosts = { ["pictures.example"] = { routes = {
        ["GET /a.png"] = { status = 200, body = "PNGDATA" },
    } } } }
    local p = { web = web, refreshed = 0 }
    p.ui = { file_chooser = { refreshPath = function() p.refreshed = p.refreshed + 1 end } }
    p.shared = {
        settings = settings,
        home = HOME,
        data = KO.temp_dir(),
        fs = { mode = function() end, remove = function() end, rename = function() end },
        net = web.net,
        zip = function() end,
        make_dir = function() return true end,
        wifi = function(text, fn, failed)
            p.wifi_text = text
            if opts.wifi == false then
                UIManager:show(KO.InfoMessage:new{ text = failed.no_wifi })
            else
                fn()
            end
        end,
    }
    return p
end

T.case("Sync without a token, or not paired, says where to set it and asks for nothing", function()
    local p = plugin{ token = false }
    with_engine({ run = function() error("must not run") end }, function()
        SyncUI.run(p)
    end)
    T.eq(p.wifi_text, nil, "Wi-Fi is not even asked for")
    T.truthy(KO.top().text:find("The address of the API or its access token is not set yet", 1, true))
    p.shared.settings:set("side", "computer")
    SyncUI.run(p)
    T.truthy(KO.top().text:find("not paired with your computer yet", 1, true))
end)

T.case("Sync without Wi-Fi says so and does not run", function()
    local p = plugin{ wifi = false }
    with_engine({ run = function() error("must not run") end }, function()
        SyncUI.run(p)
    end)
    T.truthy(KO.top().text:find("nothing was synced", 1, true))
end)

T.case("the last sync is kept for the menu: a good one, then one that broke off", function()
    local p = plugin()
    with_engine({ run = function() return report() end }, function() SyncUI.run(p) end)
    local last = p.shared.settings:get("last_sync")
    T.eq(last.text, "Sync finished.\nNothing had changed on either side.")
    T.eq(last.done, last.tried)
    T.eq(last.before_sleep, nil)
    last.done, last.tried = 5, 5
    p.shared.settings:set("last_sync", last)
    with_engine({ run = function() error("boom") end }, function() SyncUI.run(p) end)
    last = p.shared.settings:get("last_sync")
    T.eq(last.done, 5, "the last good one is still known")
    T.truthy(last.tried > 5)
    T.truthy(last.text:find("boom", 1, true))
end)

T.case("Sync while a sync runs says so and starts no second one", function()
    local p = plugin()
    local runs = 0
    with_engine({ run = function()
        runs = runs + 1
        SyncUI.run(p)
        T.eq(KO.top().text, "A sync is already running.")
        return report()
    end }, function() SyncUI.run(p) end)
    T.eq(runs, 1)
    T.falsy(SyncUI.is_running())
end)

T.case("a sync: the engine gets its tools, one message and the downloads show, then the report and a fresh file list", function()
    local p = plugin()
    local got
    with_engine({
        run = function(ctx)
            got = ctx
            T.eq(KO.PluginShare.pause_auto_suspend, true, "the device stays awake meanwhile")
            ctx.progress("Downloading 1 of 2: Small tools")
            T.falsy(ctx.cancelled())
            return report{ taken = { articles = 2, highlights = 3, notes = 0, positions = 1 }, pending = 3 }
        end,
    }, function()
        SyncUI.run(p)
    end)
    T.truthy(p.wifi_text:find("Wi-Fi", 1, true))
    -- What the engine was handed.
    T.eq(got.store, SyncUI.store(p), "the library")
    T.eq(got.settings, p.shared.settings)
    T.eq(got.ui, p.ui)
    T.eq(getmetatable(got.server), require("readlater.server"))
    T.eq(got.zip, p.shared.zip)
    T.eq(got.epub, require("readlater.epub"))
    T.eq(got.kodoc, require("readlater.kodoc"))
    for _, name in ipairs({ "mode", "remove", "rename", "make_dir" }) do
        T.eq(type(got.fs[name]), "function", "fs." .. name)
    end
    -- What the owner saw.
    T.same(KO.trapper.infos, { "Syncing with Obsidian…", "Downloading 1 of 2: Small tools" })
    T.same(KO.trapper.paused, { "Stop the sync?", "Stop", "Continue" })
    T.eq(KO.trapper.resets, 1, "the progress message is taken away")
    T.eq(KO.PluginShare.pause_auto_suspend, nil, "auto suspend is as it was")
    T.eq(p.refreshed, 1)
    T.eq(#KO.shown, 1)
    T.eq(KO.top().kind, "InfoMessage")
    T.eq(KO.top().text, table.concat({
        "Sync finished.",
        "",
        "Articles downloaded: 2",
        "Highlights taken from Obsidian: 3",
        "Reading positions taken from Obsidian: 1",
        "",
        "Highlights that wait for their book to be opened: 3",
    }, "\n"))
    T.falsy(KO.all_text():find(TOKEN, 1, true))
end)

T.case("the engine's picture fetch goes over HTTPS with the size limit, and says why when it fails", function()
    local p = plugin()
    local ctx = assert(SyncUI.context(p))
    T.eq(ctx.fetch("https://pictures.example/a.png", 100), "PNGDATA")
    T.eq(p.web.requests[1].headers["authorization"], nil, "the token goes to the server only")
    local body, why = ctx.fetch("https://pictures.example/a.png", 3)
    T.eq(body, nil)
    T.truthy(type(why) == "string" and why ~= "")
    body, why = ctx.fetch("http://pictures.example/a.png", 100)
    T.eq(body, nil, "plain http is not fetched")
    T.truthy(why)
end)

T.case("tapping the message while a download follows stops the sync at the engine's next look", function()
    local p = plugin()
    KO.trapper.dismiss_at = 2
    local looks = {}
    with_engine({
        run = function(ctx)
            looks[1] = ctx.cancelled()
            ctx.progress("Downloading 1 of 2: One")
            looks[2] = ctx.cancelled()
            ctx.progress("not shown any more")
            return report{ ok = false, stopped = { kind = "cancelled", step = "list" } }
        end,
    }, function()
        SyncUI.run(p)
    end)
    T.same(looks, { false, true })
    T.same(KO.trapper.infos, { "Syncing with Obsidian…", "Downloading 1 of 2: One" })
    T.truthy(KO.top().text:find("Sync stopped. What was done so far is saved", 1, true))
end)

T.case("a tap on the message is seen before the next request, without another line on the screen", function()
    local p, looks = plugin(), {}
    KO.trapper.answer = true
    with_engine({
        run = function(ctx)
            for i = 1, 2 do
                -- A request that takes a second; the tap comes in the second one.
                KO.clock = KO.clock + 1
                if i == 2 then UIManager:scheduleIn(0, function() KO.trapper:tap() end) end
                looks[i] = ctx.cancelled()
            end
            return report{ ok = false, stopped = { kind = "cancelled", step = "documents" } }
        end,
    }, function()
        SyncUI.run(p)
        KO.run()
    end)
    T.same(looks, { false, true })
    T.eq(#KO.tasks, 0, "nothing is left on the schedule")
    T.same(KO.trapper.infos, { "Syncing with Obsidian…" })
    T.truthy(KO.top().text:find("Sync stopped. What was done so far is saved", 1, true))
end)

T.case("a fault inside the engine is said in one line, and auto suspend is put back", function()
    local p = plugin()
    KO.PluginShare.pause_auto_suspend = false
    with_engine({ run = function() error("boom in step three") end }, function()
        SyncUI.run(p)
    end)
    T.eq(KO.PluginShare.pause_auto_suspend, false)
    T.eq(KO.trapper.resets, 1)
    T.truthy(KO.top().text:find("stopped on a fault in the plugin", 1, true))
    T.truthy(KO.top().text:find("boom in step three", 1, true))
    T.falsy(KO.top().text:find("stack traceback", 1, true), "only the first line")
end)

T.case("a library file that cannot be read: nothing runs and the owner is told", function()
    local p = plugin()
    local f = assert(io.open(p.shared.data .. "/api.json", "wb"))
    f:write("{ not json")
    f:close()
    with_engine({ run = function() error("must not run") end }, function()
        SyncUI.run(p)
    end)
    T.truthy(KO.top().text:find("library file could not be read, so nothing was changed", 1, true))
end)

T.case("the report: every count that is not zero, nothing to do, a stop with its reason, problems as a list", function()
    local text, long = SyncUI.report_text(report())
    T.eq(text, "Sync finished.\nNothing had changed on either side.")
    T.falsy(long)

    text = SyncUI.report_text(report{
        sent = { links = 0, highlights = 2, notes = 1, deleted = 1, positions = 3, edits = 1, moved = 1 },
        taken = { articles = 0, highlights = 0, notes = 2, positions = 0 },
        placed = 4, unplaced = 1, removed = 2,
    })
    T.eq(text, table.concat({
        "Sync finished.",
        "",
        "Articles that left the device: 2",
        "Highlights sent to Obsidian: 2",
        "Notes sent to Obsidian: 1",
        "Highlights deleted in Obsidian: 1",
        "Reading positions sent: 3",
        "Articles whose note was sent: 1",
        "Articles archived or moved to Later: 1",
        "Notes taken from Obsidian: 2",
        "Highlights placed in their books: 4",
        "",
        "Highlights not found in the text: 1",
    }, "\n"))

    text = SyncUI.report_text(report{ links = 1,
        sent = { links = 2, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 } })
    T.eq(text, "Sync finished.\n\nLinks saved to Obsidian: 2\n\nLinks that wait for the next Sync: 1")

    -- What waits is how things stand, not something this sync did.
    text = SyncUI.report_text(report{ pending = 7 })
    T.eq(text, "Sync finished.\nNothing had changed on either side.\n\nHighlights that wait for their book to be opened: 7")

    text = SyncUI.report_text(report{ ok = false, stopped = { kind = "timeout", error = "took longer than 60 seconds", step = "documents" },
        sent = { links = 0, highlights = 1, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 } })
    T.truthy(text:find("Sync stopped. The API could not be reached: took longer than 60 seconds", 1, true))
    T.truthy(text:find("Sync again does the rest", 1, true))
    T.truthy(text:find("Highlights sent to Obsidian: 1", 1, true), "what was done is still listed")

    text = SyncUI.report_text(report{ ok = false, stopped = { kind = "token", error = "no" } })
    T.truthy(text:find("The API did not accept the access token. It must be", 1, true))

    text, long = SyncUI.report_text(report{ problems = {
        { id = "d1", title = "Small tools", text = "Obsidian could not find this passage: A small tool does" },
        { text = "The inbox has 2 articles without text." },
    } })
    T.truthy(long)
    T.truthy(text:find("To look at (2):\n• Small tools: Obsidian could not find this passage: A small tool does\n• The inbox has 2 articles without text.", 1, true))
    T.falsy(text:find("Nothing had changed", 1, true))
end)

T.case("after a good sync kobo-draw is asked for its drawings, and the report says what came of it", function()
    local p = plugin()
    local function sync(result, engine_report)
        local asked = 0
        KO.draw = result and function(callback)
            asked = asked + 1
            callback(result)
        end
        with_engine({ run = function() return engine_report or report() end }, function() SyncUI.run(p) end)
        KO.draw = nil
        return KO.top().text, asked
    end
    local nothing = "Sync finished.\nNothing had changed on either side."
    T.eq(sync(nil), nothing, "without kobo-draw")
    T.eq(sync{ ok = true, sent = 2 }, "Sync finished.\n\nPages of drawings sent: 2")
    T.eq(sync{ ok = true, sent = 0 }, nothing)
    T.eq(sync{ ok = false, reason = "not_paired", sent = 0 }, nothing, "kobo-draw without a Mac")
    T.eq(sync{ ok = false, reason = "no_answer", sent = 0 },
        nothing .. "\n\nDraw could not reach the Mac. New drawings go with the next Sync.")
    local _, asked = sync({ ok = true, sent = 1 },
        report{ ok = false, stopped = { kind = "timeout", error = "no answer", step = "documents" } })
    T.eq(asked, 0, "not after a sync that stopped")
end)

T.case("a report with problems opens as a text to page through", function()
    local p = plugin()
    with_engine({
        run = function() return report{ problems = { { title = "A", text = "kept on the device, it is open" } } } end,
    }, function()
        SyncUI.run(p)
    end)
    T.eq(KO.top().kind, "TextViewer")
    T.eq(KO.top().title, "Obsidian sync")
    T.truthy(KO.top().text:find("• A: kept on the device, it is open", 1, true))
end)

T.case("opening a book of the library: Obsidian's position is jumped to with a notice, waiting highlights are placed", function()
    local p = plugin()
    local store = assert(SyncUI.store(p))
    assert(store:put{ id = "doc1", file = "/mnt/onboard/Read later API/A.epub", title = "A" })
    local calls = {}
    local engine = {
        apply_position = function(ctx, id)
            calls[#calls + 1] = "position " .. id
            T.eq(ctx.ui, p.ui)
            return false
        end,
        place_pending = function(_, id)
            calls[#calls + 1] = "place " .. id
            return { placed = 1, unplaced = 0 }
        end,
    }
    -- Another book: nothing.
    p.ui = { document = { file = "/mnt/onboard/Books/novel.epub" } }
    with_engine(engine, function() SyncUI.opened(p) end)
    T.same(calls, {})
    -- The library's book, Obsidian had no newer position.
    p.ui = { document = { file = "/mnt/onboard/Read later API/A.epub" } }
    with_engine(engine, function() SyncUI.opened(p) end)
    T.same(calls, { "position doc1", "place doc1" })
    T.eq(#KO.shown, 0)
    -- It needs no network settings: a broken server address changes nothing.
    calls = {}
    p.shared.settings.get = function() error("no settings are read on opening a book") end
    with_engine(engine, function() SyncUI.opened(p) end)
    T.same(calls, { "position doc1", "place doc1" })
    -- And when it jumped.
    engine.apply_position = function() return true end
    with_engine(engine, function() SyncUI.opened(p) end)
    T.eq(KO.top().kind, "Notification")
    T.eq(KO.top().text, "Moved to your place in Obsidian.")
    -- In the file browser there is no document.
    p.ui = {}
    calls = {}
    with_engine(engine, function() SyncUI.opened(p) end)
    T.same(calls, {})
end)

-- Sending at once. The engine here is a stand-in with one switch per
-- article: s.waiting[id], taken away by a run unless s.fails. As a number
-- it is that many changes, of s.seconds each, after two requests of the
-- same length; the run asks before each whether to stop, as the real one.
local function sending(opts)
    -- A fresh one: it remembers a failure for a while.
    SyncUI = KO.load("sync_ui")
    local p = plugin(opts)
    local s = { p = p, waiting = {}, runs = {}, pieces = {}, online = true }
    p.shared.online = function() return s.online end
    p.shared.current = function() return p end
    p.guarded = function(_, _, action) action() end
    p.ui = { document = { file = "/mnt/onboard/Read later API/One.epub" } }
    KO.ui = p.ui
    local store = SyncUI.store(p)
    store:put({ id = "d1", file = "/mnt/onboard/Read later API/One.epub", title = "One" })
    store:put({ id = "d2", file = "/mnt/onboard/Read later API/Two.epub", title = "Two" })
    s.engine = {
        waiting = function(ctx, id)
            T.eq(ctx.store, store)
            T.eq(ctx.ui, p.ui)
            return s.waiting[id] == true and 1 or s.waiting[id]
        end,
        run = function(ctx)
            T.truthy(ctx.only, "one article, never a whole sync")
            T.eq(ctx.server.deadline, SyncUI.SEND_DEADLINE)
            s.runs[#s.runs + 1] = ctx.only
            s.said_meanwhile = KO.top() and KO.top().text
            local started = KO.clock
            while type(s.waiting[ctx.only]) == "number" do
                local written = KO.clock > started
                if not written then
                    KO.clock = KO.clock + 2 * s.seconds
                end
                if ctx.cancelled(written) then
                    s.pieces[#s.pieces + 1] = KO.clock - started
                    return report{ ok = false, stopped = { kind = "cancelled" } }
                end
                KO.clock = KO.clock + s.seconds
                if not s.refused then
                    s.waiting[ctx.only] = s.waiting[ctx.only] > 1 and s.waiting[ctx.only] - 1 or nil
                end
            end
            if s.fails then
                return report{ ok = false, stopped = { kind = "connect" } }
            end
            s.waiting[ctx.only] = nil
            return report()
        end,
    }
    function s.run(fn, seconds)
        with_engine(s.engine, function()
            fn()
            KO.run(seconds)
        end)
    end
    return s
end

T.case("a choice in the menu is sent at once, and said", function()
    local s = sending()
    s.waiting.d1 = true
    s.run(function() SyncUI.send_now(s.p, "d1") end, 1)
    T.same(s.runs, { "d1" })
    T.eq(s.said_meanwhile, "Sending to Obsidian…")
    T.eq(#KO.shown, 1)
    T.eq(KO.top().text, "Sent to Obsidian.")
    T.eq(s.p.refreshed, 0)
    T.eq(s.p.wifi_text, nil, "Wi-Fi is never asked for")
    T.eq(s.p.shared.settings:get("last_sync").tried, nil, "it is no sync")
end)

T.case("nothing is sent without Wi-Fi, without a token, or when the choice was taken back", function()
    for _, prepare in ipairs({
        function(s) s.online = false end,
        function(s) s.p.shared.settings:set("token", nil) end,
        function(s) s.waiting.d1 = nil end,
    }) do
        local s = sending()
        s.waiting.d1 = true
        prepare(s)
        s.run(function()
            SyncUI.send_now(s.p, "d1")
            SyncUI.send_soon(s.p, true)
        end)
        T.eq(#s.runs, 0)
        T.eq(#KO.shown, 0)
        T.eq(#KO.tasks, 0, "and it is not looked at again")
    end
end)

T.case("several choices in an open menu are sent together, once the menu is closed", function()
    local s = sending()
    s.waiting.d1 = true
    local menu = { kind = "menu" }
    UIManager:show(menu)
    s.run(function()
        SyncUI.send_now(s.p, "d1")
        KO.run(3)
        SyncUI.send_now(s.p, "d1")
        KO.run(30)
        T.eq(#s.runs, 0)
        UIManager:close(menu)
    end, 3)
    T.same(s.runs, { "d1" })
end)

T.case("a highlight is sent by itself, silently, a few seconds after the last touch", function()
    local s = sending()
    s.waiting.d1 = true
    s.run(function()
        SyncUI.send_soon(s.p, true)
        -- A pen that writes: nothing may stop the screen.
        for _ = 1, 20 do
            KO.run(1)
            KO.touch()
        end
        T.eq(#s.runs, 0)
        KO.run(SyncUI.UNTOUCHED * 2)
    end)
    T.same(s.runs, { "d1" })
    T.eq(#KO.shown, 0)
    T.eq(#KO.tasks, 0)
end)

T.case("a changed note, which KOReader tells nobody about, is found after a page turn", function()
    local s = sending()
    s.waiting.d1 = true
    s.run(function()
        SyncUI.send_soon(s.p, false)
        KO.run(3)
        -- More pages do not put it off.
        SyncUI.send_soon(s.p, false)
        KO.run(1.5)
        T.same(s.runs, { "d1" })
    end)
    s.run(function() SyncUI.send_soon(s.p, false) end)
    T.eq(#s.runs, 1, "nothing waits: nothing is asked of the server")
end)

T.case("a highlight in a book closed right after is still sent; one in another book is none of ours", function()
    local s = sending()
    s.waiting.d1 = true
    s.run(function()
        SyncUI.send_soon(s.p, true)
        s.p.ui = { file_chooser = {} }
        KO.ui = s.p.ui
    end)
    T.same(s.runs, { "d1" })
    s = sending()
    s.p.ui.document.file = "/mnt/onboard/Books/novel.epub"
    s.run(function() SyncUI.send_soon(s.p, true) end)
    T.eq(#s.runs, 0)
end)

T.case("what cannot be sent waits, is said for a choice in the menu, and is left alone for a while", function()
    local s = sending()
    s.waiting.d1, s.fails = true, true
    s.run(function() SyncUI.send_soon(s.p, true) end)
    T.eq(#s.runs, 1)
    T.eq(#KO.shown, 0, "silent")
    s.run(function() SyncUI.send_soon(s.p, true) end)
    s.run(function() SyncUI.send_soon(s.p, false) end)
    T.eq(#s.runs, 1, "not tried at every page")
    s.run(function() SyncUI.send_now(s.p, "d1") end)
    T.eq(#s.runs, 2, "the owner's own choice is")
    T.eq(KO.top().text, "Not sent. It waits for the next Sync.")
    UIManager:close(KO.top())
    s.fails = false
    KO.run(SyncUI.LEAVE_ALONE)
    s.run(function() SyncUI.send_soon(s.p, false) end)
    T.eq(#s.runs, 3, "tried again later")
    T.eq(s.waiting.d1, nil)
end)

T.case("while a sync runs nothing else is sent; after it, what still waits is", function()
    local s = sending()
    s.waiting.d1 = true
    local during
    with_engine({
        waiting = s.engine.waiting,
        run = function(ctx)
            if ctx.only then
                return s.engine.run(ctx)
            end
            SyncUI.send_now(s.p, "d1")
            KO.run(10)
            during = #s.runs
            return report()
        end,
    }, function()
        SyncUI.run(s.p)
        UIManager:close(KO.top())
        KO.run()
    end)
    T.eq(during, 0)
    T.same(s.runs, { "d1" })
end)

T.case("many highlights go in pieces of a few seconds, each when the screen is untouched again", function()
    for _, seconds in ipairs({ 0.3, 1, 8 }) do
        local s = sending()
        s.waiting.d1, s.seconds = 40, seconds
        s.run(function()
            SyncUI.send_soon(s.p, true)
            KO.run(SyncUI.UNTOUCHED + 0.1)
            T.eq(#s.pieces, 1)
            T.truthy(s.waiting.d1 < 40, "something went, also when the requests before it took all the time")
            -- The owner writes: the next piece waits.
            for _ = 1, 20 do
                KO.touch()
                KO.run(1)
            end
            T.eq(#s.pieces, 1)
        end)
        T.eq(s.waiting.d1, nil, "all of it went")
        for _, took in ipairs(s.pieces) do
            T.truthy(took <= math.max(SyncUI.SEND_FOR + seconds, 3 * seconds), "a piece took " .. took)
        end
        T.eq(#KO.shown, 0, "silently")
        T.eq(#KO.tasks, 0)
    end
end)

T.case("a piece in which the server takes nothing is a failure: left alone for a while", function()
    local s = sending()
    s.waiting.d1, s.seconds, s.refused = 5, 1, true
    s.run(function() SyncUI.send_soon(s.p, true) end)
    T.eq(#s.runs, 1)
    T.eq(#KO.tasks, 0)
end)

T.case("two books at once share the time", function()
    local s = sending()
    s.waiting.d1, s.waiting.d2, s.seconds = 3, 3, 1
    s.run(function()
        SyncUI.send_soon(s.p, true)
        s.p.ui.document.file = "/mnt/onboard/Read later API/Two.epub"
        SyncUI.send_soon(s.p, true)
        KO.run(SyncUI.UNTOUCHED + 0.1)
        T.eq(#s.runs, 1)
    end)
    T.eq(next(s.waiting), nil)
end)

T.case("a choice in the menu is sent to the end, under its message", function()
    local s = sending()
    s.waiting.d1, s.seconds = 10, 1
    s.engine.run = function(ctx)
        T.falsy(ctx.cancelled)
        s.waiting.d1 = nil
        return report()
    end
    s.run(function() SyncUI.send_now(s.p, "d1") end)
    T.eq(KO.top().text, "Sent to Obsidian.")
end)

T.case("each side has its own library, next to the other's", function()
    local p = plugin()
    local api = SyncUI.store(p)
    api:put{ id = "d1", file = "/f" }
    assert(api:save())
    p.shared.settings:set("side", "computer")
    local computer = SyncUI.store(p)
    T.eq(computer:get("d1"), nil)
    computer:put{ id = "https://example.org/a", file = "/g" }
    assert(computer:save())
    p.shared.settings:set("side", "api")
    T.eq(SyncUI.store(p):get("d1").file, "/f")
    T.eq(SyncUI.store(p):get("https://example.org/a"), nil)
    for _, name in ipairs({ "api.json", "computer.json" }) do
        local f = io.open(p.shared.data .. "/" .. name)
        T.truthy(f, name)
        f:close()
    end
end)

T.case("the engine gets the owner's books, without the articles of this plugin and of Readwise; for one article none", function()
    local p = plugin()
    local books = assert(SyncUI.context(p, {})).books
    for _, folder in ipairs({ "Read later", "Read later API", "Readwise" }) do
        T.truthy(books.skip(HOME .. "/" .. folder .. "/a.epub"), folder)
    end
    T.falsy(books.skip(HOME .. "/Readwise too/a.epub"))
    T.falsy(books.skip(HOME .. "/Books/a.epub"))
    T.eq(assert(SyncUI.context(p, { only = "x" })).books, nil)
end)

T.case("the report counts books and what waits; each failure names the side", function()
    local text = SyncUI.report_text(report{ waiting = 2, books = 4 })
    T.truthy(text:find("Highlights in your books sent to Obsidian: 4", 1, true), text)
    T.truthy(text:find("Articles with changes that wait until Obsidian opens: 2", 1, true), text)
    for _, kind in ipairs({ "token", "status", "bad_reply", "network" }) do
        local failure = { kind = kind, error = "why" }
        T.truthy(SyncUI.failure_text(failure, Sides.api):find("The API", 1, true), kind)
        T.truthy(SyncUI.failure_text(failure, Sides.computer):find("The reading server on your computer", 1, true), kind)
    end
    T.truthy(SyncUI.failure_text({ kind = "cert" }, Sides.computer):find("not the one this e-reader is paired with", 1, true))
end)

T.case("a closed article sends its place soon after, with Wi-Fi only", function()
    local s = sending()
    local function close()
        SyncUI.closed(s.p)
        s.p.ui = { file_chooser = {} }
        KO.ui = s.p.ui
    end
    s.waiting.d1 = true
    s.online = false
    s.run(close)
    T.eq(#s.runs, 0)
    s.online = true
    s.p.ui = { document = { file = "/mnt/onboard/Read later API/One.epub" } }
    KO.ui = s.p.ui
    s.run(function()
        close()
        T.eq(#s.runs, 0, "closing does not wait for it")
    end)
    T.same(s.runs, { "d1" })
    T.eq(#KO.shown, 0, "and nothing is shown")
end)
