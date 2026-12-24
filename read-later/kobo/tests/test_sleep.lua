--[[
The sync before sleep (sleep.lua) over the stand-ins of
tests/fake_koreader.lua, with a stand-in for the sync engine. What every
case checks (sleep): KOReader's own handler ran exactly once, after the
sync, and everything the sync changed is back as it was.
]]

local T = require("helper")
local KO = require("fake_koreader")
local Settings = require("readlater.settings")

local HOME = "/mnt/onboard"
local HOUR = 3600
local handlers = KO.UIManager.event_handlers
local radio, device = KO.radio, KO.device

-- A fresh Sleep around a handler of KOReader that counts its calls, and
-- the plugin instance it works with. d.slept: the calls; d.wifi_at_sleep:
-- whether Wi-Fi was on then, d.slept_at: the clock. opts: token (false for none).
local function start(opts)
    opts = opts or {}
    KO.reset()
    local d = { slept = 0 }
    handlers.Suspend = function()
        d.slept = d.slept + 1
        d.wifi_at_sleep, d.slept_at = radio.on, KO.clock
        d.shown_at_sleep = #KO.shown
        device.screen_saver_mode = true
        if radio.on then
            radio:disableWifi()
        end
    end
    d.saved = { wifi_was_on = false }
    _G.G_reader_settings = { saveSetting = function(_, key, value) d.saved[key] = value end }
    local settings = Settings.new(KO.settings_store(), HOME)
    settings:set("cafile", "/test/ca.pem")
    settings:set("side", "api")
    settings:set("api_base", "https://api.example")
    if opts.token ~= false then
        settings:set("token", "a-token")
    end
    d.settings = settings
    d.plugin = {
        ui = {},
        shared = {
            settings = settings,
            home = HOME,
            data = KO.temp_dir(),
            net = {}, fs = {}, zip = function() end,
        },
        guarded = function(_, _, action) pcall(action) end,
    }
    local Sleep
    Sleep, d.SyncUI = KO.load("sleep", "sync_ui")
    Sleep.install(function() return d.plugin end)
    d.Sleep = Sleep
    d.runs = 0
    -- The engine: `requests` requests of `seconds` each, asked for with
    -- cancelled() like the real one.
    d.requests, d.seconds = 3, 1
    d.engine = { run = function(ctx)
        d.runs = d.runs + 1
        d.paused = KO.PluginShare.pause_auto_suspend
        d.standby = KO.standby
        d.deadline = ctx.server.deadline
        local report = { ok = true, taken = {}, sent = {}, problems = {}, placed = 0, unplaced = 0, pending = 0,
            removed = 0, links = 0 }
        for _ = 1, d.requests do
            ctx.progress("Downloading 1 of 3: One")
            if ctx.cancelled() then
                report.ok, report.stopped = false, { kind = "cancelled" }
                return report
            end
            if d.on_request then
                d.on_request()
            end
            KO.clock = KO.clock + d.seconds
            d.done_requests = (d.done_requests or 0) + 1
        end
        return report
    end }
    d.SyncUI.report_text = function(r) return r.ok and "Sync finished." or "Stopped." end
    -- What KOReader calls when the device is to sleep, then its loop.
    function d.suspend(seconds)
        KO.with_engine(d.engine, function()
            handlers.Suspend()
            KO.run(seconds)
        end)
    end
    return d
end

-- The device sleeps, once, and nothing of the sync is left behind.
local function sleeps(d)
    T.eq(d.slept, 1, "KOReader's handler ran exactly once")
    T.eq(d.shown_at_sleep, 0, "the message is gone before the sleep screen is drawn")
    T.eq(#KO.tasks, 0, "nothing is left on the schedule")
    T.eq(KO.standby, 0, "standby is allowed again")
    T.falsy(KO.PluginShare.pause_auto_suspend, "auto suspend is as it was")
    T.falsy(radio.wifi_was_on, "KOReader does not turn Wi-Fi on at wake up because of this")
    T.eq(d.saved.wifi_was_on, false)
end

T.case("due: Wi-Fi comes on, the sync runs, then the device sleeps with Wi-Fi left for the next handler", function()
    local d = start()
    d.suspend()
    sleeps(d)
    T.eq(d.runs, 1)
    T.eq(d.done_requests, 3)
    T.eq(d.paused, true, "no auto suspend in the middle")
    T.eq(d.standby, 1, "and no standby")
    T.eq(radio.ons, 1)
    T.eq(radio.offs, 1, "one Wi-Fi session: KOReader's handler turns it off")
    T.eq(d.wifi_at_sleep, true)
    local last = d.settings:get("last_sync")
    T.eq(last.text, "Sync finished.")
    T.eq(last.done, last.tried)
    T.truthy(d.SyncUI.last_line(d.settings):find("^Last sync: .*, before sleep$"))
end)

T.case("Wi-Fi that was on already stays on and keeps KOReader's wifi_was_on", function()
    local d = start()
    radio.on, radio.connected, radio.wifi_was_on, d.saved.wifi_was_on = true, true, true, true
    d.suspend()
    T.eq(d.slept, 1)
    T.eq(d.runs, 1)
    T.eq(radio.ons, 0)
    T.eq(d.wifi_at_sleep, true)
    T.eq(radio.wifi_was_on, true)
    T.eq(d.saved.wifi_was_on, true)
end)

T.case("the sleep is at once, with no sync and no Wi-Fi, when nothing is due", function()
    local now = os.time()
    for name, prepare in pairs({
        ["no token"] = function(d) d.settings:set("token", nil) end,
        ["switched off"] = function(d) d.settings:set("sleep_sync", false) end,
        ["synced today"] = function(d) d.settings:set("last_sync", { done = now - 19 * HOUR, tried = now - 19 * HOUR }) end,
        ["tried an hour ago"] = function(d) d.settings:set("last_sync", { tried = now - HOUR }) end,
        ["battery low"] = function() device.battery = 14 end,
        ["asleep already"] = function() device.screen_saver_mode = true end,
        ["no plugin instance"] = function(d) d.plugin = nil end,
        ["a fault in the check"] = function(d) d.plugin.shared = nil end,
    }) do
        local d = start()
        prepare(d)
        KO.with_engine(d.engine, function() handlers.Suspend() end)
        T.eq(d.slept, 1, name .. ": sleeps before the handler returns")
        T.eq(d.runs + radio.ons + #KO.tasks + #KO.shown, 0, name)
    end
end)

T.case("due again after a day, after a failed try some hours ago, with a low battery that charges, or a clock set back", function()
    local now = os.time()
    for name, prepare in pairs({
        ["a day"] = function(d) d.settings:set("last_sync", { done = now - 21 * HOUR, tried = now - 21 * HOUR }) end,
        ["failed"] = function(d) d.settings:set("last_sync", { done = now - 30 * HOUR, tried = now - 3 * HOUR }) end,
        ["charging"] = function() device.battery, device.charging = 5, true end,
        ["clock"] = function(d) d.settings:set("last_sync", { done = now + 90 * HOUR, tried = now + 90 * HOUR }) end,
    }) do
        local d = start()
        prepare(d)
        d.suspend()
        sleeps(d)
        T.eq(d.runs, 1, name)
    end
end)

T.case("a second sleep the same day does not sync", function()
    local d = start()
    d.suspend()
    device.screen_saver_mode = false
    d.suspend()
    T.eq(d.slept, 2)
    T.eq(d.runs, 1)
end)

T.case("Wi-Fi that does not come: 20 seconds, sleep with Wi-Fi off, and no new try within two hours", function()
    local d = start()
    radio.connects_in = nil
    local before = KO.clock
    d.suspend()
    sleeps(d)
    T.eq(d.runs, 0)
    T.truthy(d.slept_at - before < 22, "waited " .. d.slept_at - before)
    T.eq(radio.offs, 1)
    T.eq(radio.on, false)
    T.truthy(d.settings:get("last_sync").text:find("Wi-Fi did not connect", 1, true))
    T.truthy(d.SyncUI.last_line(d.settings):find("not finished", 1, true))
    device.screen_saver_mode = false
    d.suspend()
    T.eq(d.slept, 2)
    T.eq(radio.ons, 1, "not tried again")
end)

T.case("Wi-Fi that cannot be turned on: no wait at all", function()
    local d = start()
    radio.refuse = true
    local before = KO.clock
    d.suspend()
    sleeps(d)
    T.eq(d.runs, 0)
    T.truthy(d.slept_at - before < 1)
end)

T.case("KOReader's wifi_was_on is put back however the attempt ends", function()
    for name, prepare in pairs({
        ["it connects"] = function() end,
        ["it cannot be turned on"] = function() radio.refuse = true end,
        ["it does not connect"] = function() radio.connects_in = nil end,
    }) do
        local d = start()
        radio.wifi_was_on, d.saved.wifi_was_on = true, true
        prepare()
        d.suspend()
        T.eq(d.slept, 1, name)
        T.eq(radio.wifi_was_on, true, name)
        T.eq(d.saved.wifi_was_on, true, name)
    end
end)

T.case("Wi-Fi that is still connecting from an earlier request is waited for and not touched", function()
    local d = start()
    radio.pending_connection = true
    KO.UIManager:scheduleIn(5, function()
        radio.on, radio.connected, radio.pending_connection, radio.wifi_was_on = true, true, false, true
    end)
    d.suspend()
    T.eq(d.slept, 1)
    T.eq(d.runs, 1)
    T.eq(d.wifi_at_sleep, true)
    T.eq(radio.wifi_was_on, true, "it was the owner who turned it on")
end)

T.case("the power button skips: while Wi-Fi connects, and between two requests", function()
    local d = start()
    KO.UIManager:scheduleIn(1, function() handlers.Suspend() end)
    local before = KO.clock
    d.suspend()
    sleeps(d)
    T.eq(d.runs, 0)
    T.truthy(d.slept_at - before < 2)
    T.eq(d.wifi_at_sleep, true, "left to the next handler, which cannot start it a second time")
    T.truthy(d.settings:get("last_sync").text:find("skipped", 1, true))

    d = start()
    d.requests = 50
    d.on_request = function()
        if d.done_requests == 2 then
            KO.UIManager:nextTick(function() handlers.Suspend() end)
        end
    end
    d.suspend()
    sleeps(d)
    T.eq(d.done_requests, 3, "the request under way ends, no other starts")
end)

T.case("a press whose release is read late does not power the device off", function()
    local d = start()
    d.requests, d.seconds = 50, 10
    local off = 0
    KO.UIManager.poweroff_action = function() off = off + 1 end
    d.on_request = function()
        if d.done_requests == 2 then
            -- What KOReader does with a press: it is read after the request.
            KO.UIManager:nextTick(function() KO.UIManager:scheduleIn(2, KO.UIManager.poweroff_action) end)
            KO.UIManager:scheduleIn(11.5, function() -- released
                KO.UIManager:unschedule(KO.UIManager.poweroff_action)
                handlers.Suspend()
            end)
        end
    end
    d.suspend()
    KO.UIManager.poweroff_action = nil
    sleeps(d)
    T.eq(off, 0)
    T.eq(d.done_requests, 3, "the press alone skips the rest")
end)

T.case("a press during the last request is read before the sleep and does not wake the device", function()
    local d = start()
    local woken = 0
    d.requests = 1
    d.on_request = function()
        KO.UIManager:scheduleIn(1.05, function()
            if device.screen_saver_mode then
                woken = woken + 1
            else
                handlers.Suspend()
            end
        end)
    end
    d.suspend()
    sleeps(d)
    T.eq(woken, 0)
end)

T.case("a button held down: the device sleeps once it is released, so that the release does not wake it", function()
    local woken = 0
    -- Pressed after two seconds, released after `held` more.
    local function hold(held)
        local d = start()
        d.requests = 50
        KO.UIManager.poweroff_action = function() error("powered off") end
        KO.UIManager:scheduleIn(2, function()
            KO.UIManager:scheduleIn(2, KO.UIManager.poweroff_action)
        end)
        KO.UIManager:scheduleIn(2 + held, function()
            KO.UIManager:unschedule(KO.UIManager.poweroff_action)
            if device.screen_saver_mode then
                woken = woken + 1
            else
                handlers.Suspend()
            end
        end)
        d.suspend()
        KO.UIManager.poweroff_action = nil
        sleeps(d)
        return d.slept_at
    end
    hold(25)
    T.eq(woken, 0)
    local before = 1000
    T.truthy(hold(500) - before < 40, "never released: it sleeps all the same")
end)

T.case("the button, then the cover closes: the sync goes on; opening it keeps the device awake", function()
    local d = start()
    local function close_cover()
        device.is_cover_closed = true
        handlers.Suspend()
    end
    d.requests = 6
    d.on_request = function()
        if d.done_requests == 2 then KO.UIManager:nextTick(close_cover) end
    end
    d.suspend()
    sleeps(d)
    T.eq(d.done_requests, 6, "closing the cover is no second press")

    d = start()
    d.requests = 6
    d.on_request = function()
        if d.done_requests == 2 then KO.UIManager:nextTick(close_cover) end
        if d.done_requests == 4 then device.is_cover_closed = false end
    end
    d.suspend()
    T.eq(d.slept, 0, "opened again: the owner is back")
    T.eq(d.done_requests, 5)

    -- A press with the cover closed is one, whoever started the sync.
    for _, by_cover in ipairs({ true, false }) do
        d = start()
        d.requests = 6
        device.is_cover_closed = by_cover
        d.on_request = function()
            if d.done_requests == 1 and not by_cover then KO.UIManager:nextTick(close_cover) end
            if d.done_requests == 3 then KO.UIManager:nextTick(function() handlers.Suspend() end) end
        end
        d.suspend()
        sleeps(d)
        T.eq(d.done_requests, 4)
    end
end)

T.case("the cover opened again: the device stays awake and Wi-Fi goes off", function()
    local d = start()
    d.requests = 50
    device.is_cover_closed = true
    d.on_request = function()
        if d.done_requests == 2 then
            device.is_cover_closed = false
        end
    end
    d.suspend()
    T.eq(d.slept, 0)
    T.eq(d.done_requests, 3)
    T.eq(radio.offs, 1)
    T.eq(radio.wifi_was_on, false)
    T.eq(#KO.shown + #KO.tasks + KO.standby, 0)
    -- The next time it closes, the device sleeps.
    device.is_cover_closed = true
    d.suspend()
    T.eq(d.slept, 1)
end)

T.case("the cover opened and closed again: the device sleeps", function()
    local d = start()
    device.is_cover_closed = true
    d.on_request = function()
        KO.UIManager:nextTick(function() device.is_cover_closed = false end)
        KO.UIManager:nextTick(function() device.is_cover_closed = true handlers.Suspend() end)
    end
    d.suspend()
    sleeps(d)
end)

T.case("a slow server: 15 seconds a request, two minutes in all", function()
    local d = start()
    d.requests, d.seconds = 1000, 15
    local before = KO.clock
    d.suspend()
    sleeps(d)
    T.eq(d.deadline, 15)
    T.truthy(d.slept_at - before < 145, "took " .. d.slept_at - before)
    T.truthy(d.SyncUI.last_line(d.settings):find("not finished", 1, true))
end)

T.case("a fault anywhere in the sync still ends in sleep, and is not tried at every sleep", function()
    local boom = function() error("boom") end
    for name, prepare in pairs({
        engine = function(d) d.engine.run = boom end,
        context = function(d) d.SyncUI.context = boom end,
        report = function(d) d.SyncUI.report_text = boom end,
        wifi = function() radio.isWifiOn = boom end,
        message = function() KO.InfoMessage.new = boom end,
    }) do
        local d = start()
        local is_on, new_message = radio.isWifiOn, KO.InfoMessage.new
        prepare(d)
        d.suspend()
        radio.isWifiOn, KO.InfoMessage.new = is_on, new_message
        sleeps(d)
        T.truthy(d.settings:get("last_sync").tried, name)
        T.falsy(d.SyncUI.is_running(), name)
    end
end)

T.case("a fault while cleaning up still ends in sleep", function()
    local d = start()
    local allow = KO.UIManager.allowStandby
    KO.UIManager.allowStandby = function() error("boom") end
    d.suspend()
    KO.UIManager.allowStandby = allow
    T.eq(d.slept, 1)
end)

T.case("a sync that never comes back is given up, and when it does come back it changes nothing", function()
    local d = start()
    local stuck
    d.engine.run = function(ctx)
        stuck = coroutine.running()
        coroutine.yield()
        ctx.progress("Late")
        T.eq(ctx.cancelled(), true)
        return { ok = false }
    end
    d.suspend()
    T.eq(d.slept, 1)
    T.eq(#KO.shown, 0)
    KO.with_engine(d.engine, function()
        coroutine.resume(stuck)
        KO.run()
    end)
    T.eq(d.slept, 1)
    T.eq(#KO.shown, 0, "no message on the sleep screen")
    T.eq(KO.standby, 0)
end)

T.case("a wrapper of another plugin, before or after this one, runs once, after the sync", function()
    local d = start()
    local order = {}
    local inner = handlers.Suspend
    handlers.Suspend = function()
        order[#order + 1] = "outer"
        inner()
    end
    -- A new plugin instance installs again: nothing may change.
    local with_other = handlers.Suspend
    d.Sleep.install(function() return d.plugin end)
    T.eq(handlers.Suspend, with_other)
    d.suspend()
    sleeps(d)
    T.eq(#order, 1)
    T.eq(d.runs, 1)
end)

T.case("also when something waits to be sent, at most once an hour", function()
    local function slept_after(minutes, waiting, failed)
        local d = start()
        local asked = 0
        d.engine.anything_waiting = function()
            asked = asked + 1
            return waiting
        end
        local at = os.time() - minutes * 60
        d.settings:set("last_sync", { tried = at, done = failed and at - 60 or at, text = "Sync finished." })
        d.suspend()
        sleeps(d)
        return d.runs, asked
    end
    T.eq(slept_after(61, true), 1)
    T.eq((slept_after(61, false)), 0)
    local runs, asked = slept_after(59, true)
    T.eq(runs + asked, 0, "the books are not even looked at")
    T.eq((slept_after(61, true, true)), 0, "a failed one waits longer")
    T.eq((slept_after(121, true, true)), 1)
    T.eq((slept_after(21 * 60, false)), 1, "the daily one stays")
end)

T.case("a fault while looking for what waits: the device sleeps", function()
    local d = start()
    d.engine.anything_waiting = function() error("broken") end
    local at = os.time() - 2 * HOUR
    d.settings:set("last_sync", { tried = at, done = at })
    d.suspend()
    sleeps(d)
    T.eq(d.runs, 0)
end)
