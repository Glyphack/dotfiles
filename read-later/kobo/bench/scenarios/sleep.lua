-- The sync before sleep in the real KOReader, next to the real
-- ereader-dashboard plugin, which wraps the same handler. The Linux build
-- does not really sleep and has no Wi-Fi to turn on, so both are made here the way
-- a Kobo has them: KOReader's own Device:onPowerEvent draws the sleep
-- screen, turns Wi-Fi off and calls Device:suspend, which only counts; the
-- radio is a stand-in under KOReader's own NetworkMgr. The dashboard's
-- weather request is replaced by a mark.
-- bench: worker=real timeout=300 also=ereader-dashboard
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local Screensaver = require("ui/screensaver")
local UIManager = require("ui/uimanager")
local SyncUI = require("readlater.sync_ui")
local handlers = UIManager.event_handlers

-- What happened, in order.
local events = {}
local function note(what) events[#events + 1] = what end
local function story()
    return table.concat(events, ", ")
end

-- The device.
Device.hasWifiToggle = function() return true end
Device.hasSeamlessWifiToggle = function() return true end
Device.suspend_wait_timeout = 0.1
Device.suspend = function() note("sleep") end
Device.resume = function() end
local battery = 80
Device.powerd.getCapacity = function() return battery end
local draw = Screensaver.show
Screensaver.show = function(...)
    note("sleep screen")
    return draw(...)
end
-- What KOReader's handlers call on this build, for the emulator.
Device.simulateSuspend = function() Device:onPowerEvent("Suspend") end
Device.simulateResume = function()
    note("woken")
    Device:onPowerEvent("Resume")
end
local function release()
    UIManager:unschedule(UIManager.poweroff_action)
    handlers.PowerRelease()
end
local function press()
    UIManager:scheduleIn(2, UIManager.poweroff_action)
end
UIManager.poweroff_action = function() note("powered off") end

-- What a Kobo does when its cover closes and opens.
local function cover(closed)
    Device.is_cover_closed = closed
    if closed then
        handlers.Suspend()
    else
        handlers.Resume()
    end
end

-- The radio. fails: no known network around, which a Kobo's says at once.
local radio = { on = false, connected = false, connects_in = 1 }
NetworkMgr.isWifiOn = function() return radio.on end
NetworkMgr.isConnected = function() return radio.connected end
NetworkMgr.turnOnWifi = function(_, done)
    note("wifi on")
    radio.on = true
    if radio.fails then
        return false
    end
    if radio.connects_in then
        UIManager:scheduleIn(radio.connects_in, function() radio.connected = radio.on end)
    end
    done()
end
NetworkMgr.turnOffWifi = function(_, done)
    if radio.on then
        note("wifi off")
    end
    radio.on, radio.connected = false, false
    if done then
        done()
    end
end

-- The two plugins.
local p = L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
local canal = L.article("old-canal", { title = "A Walk Along the Old Canal" })
local dashboard = B.plugin("ereader-dashboard")
B.check(dashboard, "the dashboard plugin loaded")
require("dashboard_picture").fetch = function()
    note("dashboard" .. (radio.connected and "" or " offline"))
    return { save = function() end }
end
local settings = p.shared.settings
local run = SyncUI.engine
SyncUI.engine = function(...)
    note("sync")
    return run(...)
end
local function set_dashboard(on, last)
    dashboard = B.plugin("ereader-dashboard")
    dashboard.settings:saveSetting("enabled", on)
    dashboard.settings:saveSetting("last_attempt_time", last)
    dashboard.settings:flush()
end

-- One sleep: `during` runs while the plugins work; then waits until the
-- device sleeps, or until `ends`. Returns what happened, as text, and wakes
-- the device up. wifi_was_on: what KOReader has it at before and after.
local wifi_was_on = false
local function sleep(during, ends)
    events = {}
    NetworkMgr.wifi_was_on = wifi_was_on
    G_reader_settings:saveSetting("wifi_was_on", wifi_was_on)
    Device.screen_saver_mode = false
    B.later(0, function() handlers.Suspend() end)
    if during then
        during()
    end
    B.wait(ends or function() return story():find("sleep$") end, 60, "the sleep")
    -- Anything that comes too late would show up now.
    B.sleep(1)
    local told = story()
    Device.is_cover_closed = false
    if Device.screen_saver_mode then
        Device:onPowerEvent("Resume")
    end
    B.eq(#B.window_stack(), 1, "nothing of the sync is left on the screen")
    B.eq(NetworkMgr.wifi_was_on, wifi_was_on, "KOReader treats Wi-Fi at the next wake up as before")
    B.eq(G_reader_settings:readSetting("wifi_was_on"), wifi_was_on)
    B.log(told)
    return told
end
local function message()
    B.wait(function() return L.top_text():find("Press the power button to skip", 1, true) end, 10, "the message")
end
local function due()
    settings:set("last_sync", nil)
end

-- Both due: one Wi-Fi session, the sync, then the dashboard, then sleep.
set_dashboard(true, 0)
B.eq(sleep(function()
    message()
    B.screenshot("before-sleep")
end), "wifi on, sync, dashboard, sleep screen, wifi off, sleep")
for _, id in ipairs({ tools, canal }) do
    B.check(L.exists(L.record(id).file), id .. " came down")
end
B.check(SyncUI.last_line(settings):find(", before sleep$"), SyncUI.last_line(settings))
B.check(settings:get("last_sync").text:find("Articles downloaded: 2", 1, true), settings:get("last_sync").text)

-- Neither due, then only the dashboard, then only the sync.
B.eq(sleep(), "sleep screen, sleep")
set_dashboard(true, 0)
B.eq(sleep(), "wifi on, dashboard, wifi off, sleep screen, sleep", "the dashboard alone works as before")
due()
B.eq(sleep(), "wifi on, sync, sleep screen, wifi off, sleep")
set_dashboard(false, 0)

-- Already asleep: the charger, for one. KOReader goes back to sleep.
due()
events = {}
Device.screen_saver_mode = true
handlers.Suspend()
B.sleep(0.5)
B.eq(story(), "sleep")
Device.screen_saver_mode = false

-- A battery that is nearly empty.
battery = 10
B.eq(sleep(), "sleep screen, sleep")
battery = 80

-- The power button while the sync runs, then while Wi-Fi connects.
due()
B.eq(sleep(function()
    B.wait(function() return story():find("sync", 1, true) end, 10, "the sync")
    press()
    B.sleep(0.05)
    release()
end), "wifi on, sync, sleep screen, wifi off, sleep")
B.check(SyncUI.last_line(settings):find("not finished", 1, true), SyncUI.last_line(settings))
local function skip()
    press()
    B.sleep(0.05)
    release()
end
due()
B.eq(sleep(function()
    message()
    skip()
end), "wifi on, sleep screen, wifi off, sleep")

-- With the dashboard due too, one press is enough as well: it finds Wi-Fi
-- still connecting and does not wait, or gets the weather at once.
due()
set_dashboard(true, 0)
local at = SyncUI.now()
B.eq(sleep(function()
    message()
    skip()
end), "wifi on, wifi off, sleep screen, sleep")
B.check(SyncUI.now() - at < 5, "it did not wait for Wi-Fi again")
due()
set_dashboard(true, 0)
B.eq(sleep(function()
    B.wait(function() return story():find("sync", 1, true) end, 10, "the sync")
    skip()
end), "wifi on, sync, dashboard, sleep screen, wifi off, sleep")
set_dashboard(false, 0)

-- Held down for six seconds: not powered off, and the release does not wake
-- the device.
due()
B.eq(sleep(function()
    message()
    press()
    B.sleep(6)
    release()
end), "wifi on, sleep screen, wifi off, sleep")

-- The button, then the cover closes: the sync goes on.
due()
B.eq(sleep(function()
    message()
    B.sleep(0.5)
    cover(true)
end), "wifi on, sync, sleep screen, wifi off, sleep")
B.check(not SyncUI.last_line(settings):find("not finished", 1, true), "the sync went on: " .. SyncUI.last_line(settings))

-- No Wi-Fi around.
due()
radio.connects_in = nil
local before = os.time()
B.eq(sleep(), "wifi on, sleep screen, wifi off, sleep")
B.check(os.time() - before < 25, "20 seconds at most")
B.eq(sleep(), "sleep screen, sleep", "not tried again at the next sleep")
radio.connects_in = 1
due()
radio.fails, wifi_was_on = true, true
B.eq(sleep(), "wifi on, wifi off, sleep screen, sleep", "a Kobo that finds no network")
due()
radio.fails = nil
B.eq(sleep(), "wifi on, sync, sleep screen, wifi off, sleep", "Wi-Fi as KOReader left it, not on")
wifi_was_on = false

-- The cover opened again during the sync: awake, Wi-Fi off.
due()
Device.is_cover_closed = true
B.eq(sleep(function()
    B.wait(function() return story():find("sync", 1, true) end, 10, "the sync")
    cover(false)
end, function() return story():find("wifi off", 1, true) end), "wifi on, sync, woken, wifi off")

-- A fault in the engine: sleep all the same.
due()
local Sync = require("readlater.sync")
local real = Sync.run
Sync.run = function() error("boom") end
B.eq(sleep(), "wifi on, sync, sleep screen, wifi off, sleep")
Sync.run = real
B.check(settings:get("last_sync").text:find("boom", 1, true), "the report says so")

-- Switched off.
due()
settings:set("sleep_sync", false)
B.eq(sleep(), "sleep screen, sleep")
settings:set("sleep_sync", true)

-- In a book finished on the device: the sync before sleep archives it in
-- Obsidian, and the page stays where it was. Its file leaves with a later
-- sync, once the book is closed.
local ui = L.open(canal)
ui.doc_settings:saveSetting("summary", { status = "complete" })
local page = ui:getCurrentPage()
due()
B.eq(sleep(function() end), "wifi on, sync, sleep screen, wifi off, sleep")
local messages = L.messages()
L.same(messages[#messages], { kind = "move", article = canal, body = { to = "archive" } })
B.eq(B.ui() and B.ui().document.file, ui.document.file, "the book is still open")
B.eq(ui:getCurrentPage(), page)
B.check(L.exists(ui.document.file), "and its file is there")
local file = ui.document.file
B.close()
due()
sleep()
B.eq(L.exists(file), false, "closed: the next sync takes it off the device")

-- Also when something waits to be sent, at most once an hour.
local function last_sync(minutes, done)
    local at = os.time() - minutes * 60
    settings:set("last_sync", { tried = at, done = done or at, text = "Sync finished." })
end
L.dots()
last_sync(90)
B.eq(sleep(), "sleep screen, sleep", "nothing waits")
ui = L.open(tools)
L.owner_highlight(ui, "Make it work.")
B.close()
last_sync(30)
B.eq(sleep(), "sleep screen, sleep", "not twice in an hour")
last_sync(61, 0)
B.eq(sleep(), "sleep screen, sleep", "a failed one gets the longer pause")
last_sync(61)
B.eq(sleep(), "wifi on, sync, sleep screen, wifi off, sleep")
B.eq(L.messages()[1].body.text, "Make it work.")
B.check(settings:get("last_sync").text:find("Highlights sent to Obsidian: 1", 1, true), "kept for the menu")
last_sync(61)
B.eq(sleep(), "sleep screen, sleep", "it was sent")
