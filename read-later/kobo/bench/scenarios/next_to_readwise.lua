-- Next to the kobo-readwise plugin, which hooks into the same places of
-- KOReader: both are in Tools and in the link dialog, both see the device go
-- to sleep, and neither uses the other's files.
--   bench/run.sh --also <koboreadwise.koplugin> bench/scenarios/next_to_readwise.lua
-- bench: worker=real timeout=120
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Device = require("device")
local UIManager = require("ui/uimanager")

B.check(B.plugin("koboreadwise"), "run it with --also <koboreadwise.koplugin>")
L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
B.eq(L.sync("1-first").taken.articles, 1)
local ui = L.open(tools)

local function entries(menu)
    local _, _, tab = L.find_entry(menu)
    local found = {}
    for _, item in ipairs(tab) do
        if item.text == "Read later" or item.text == "Readwise" then found[#found + 1] = item.text end
    end
    table.sort(found)
    return table.concat(found, " | ")
end
B.eq(entries(ui.menu), "Read later | Readwise")

B.check(ui.link:onGotoLink({ xpointer = "https://example.org/a" }), "KOReader took the link")
B.sleep(0.3)
local buttons = {}
for _, row in ipairs(ui.link.external_link_dialog.buttons) do
    for _, b in ipairs(row) do buttons[b.text] = b end
end
B.check(buttons["Save to Readwise"], "Save to Readwise is there")
buttons["Save to Obsidian"].callback()
B.close_dialogs()
B.eq(#L.store():links(), 1, "and Save to Obsidian saves here")

-- An own highlight goes to Obsidian only; the other plugin takes no notice.
L.owner_highlight(ui, "Make it work.")
B.close()
B.eq(L.sync("2-highlight").sent.highlights, 1)

-- The device goes to sleep once, after the sync of this plugin. The other one
-- has no token and lets it pass.
local slept, synced = 0, 0
Device.hasWifiToggle = function() return true end
Device.suspend_wait_timeout = 0.1
Device.suspend = function() slept = slept + 1 end
Device.simulateSuspend = function() Device:onPowerEvent("Suspend") end
Device.powerd.getCapacity = function() return 80 end
local NetworkMgr = require("ui/network/manager")
NetworkMgr.isWifiOn = function() return true end
NetworkMgr.isConnected = function() return true end
NetworkMgr.turnOffWifi = function(_, done) if done then done() end end
local SyncUI = require("readlater.sync_ui")
local run = SyncUI.engine
SyncUI.engine = function(...)
    B.eq(slept, 0, "before the sleep")
    synced = synced + 1
    return run(...)
end
B.plugin("readlater").shared.settings:set("last_sync", nil)
B.later(0, function() UIManager.event_handlers.Suspend() end)
B.wait(function() return slept > 0 end, 60, "the sleep")
B.sleep(1)
B.eq(synced .. " " .. slept, "1 1", "one sync, one sleep")
Device:onPowerEvent("Resume")

local dir = require("datastorage"):getDataDir()
B.check(L.exists(dir .. "/readlater/api.json"), "this plugin's own folder")
B.eq(L.exists(dir .. "/koboreadwise/api.json"), false)
