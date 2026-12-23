-- Ten highlights made without Wi-Fi, then Wi-Fi on a slow line and a page
-- turn, in the real KOReader: they go to the server by themselves in pieces, so
-- KOReader's loop, which reads the pen, never stands still for long.
-- bench: worker=real timeout=240
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local SyncUI = require("readlater.sync_ui")

local SLOW = 1 -- seconds for each answer

L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
L.sync("1-first")
local ui = L.open(tools)
local items = {}
for _, word in ipairs({ "expect", "output", "program", "boring", "Measure", "wrong", "question", "container",
    "declared", "commands" }) do
    items[#items + 1] = L.owner_highlight(ui, word)
end
B.sleep(SyncUI.UNTOUCHED + 1)
B.eq(items[1].readlater_id, nil, "they wait without Wi-Fi")
L.config{ { method = "GET", path = "/inbox", delay = SLOW, count = 100 },
    { method = "POST", path = "/messages", delay = SLOW, count = 100 } }
L.log()

-- The longest time between two turns of KOReader's loop.
local last, longest = SyncUI.now(), 0
local function beat()
    local now = SyncUI.now()
    longest, last = math.max(longest, now - last), now
    UIManager:scheduleIn(0.1, beat)
end
beat()
L.online = true
ui:handleEvent(Event:new("GotoViewRel", 1))
B.wait(function()
    for _, item in ipairs(items) do
        if not item.readlater_id then return false end
    end
    return true
end, 120, "all ten on the server")
B.sleep(SyncUI.UNTOUCHED + 1)
UIManager:unschedule(beat)
L.config{}
B.fact("requests", #L.log())
B.fact("longest_standstill", longest)
local sent = {}
for _, m in ipairs(L.messages()) do
    if m.kind == "highlight" then
        B.eq(sent[m.body.text], nil, "sent once: " .. m.body.text)
        sent[m.body.text] = true
    end
end
for _, item in ipairs(items) do B.check(sent[item.text], "sent: " .. item.text) end
B.check(longest < SyncUI.SEND_FOR + SLOW + 1, "the loop stood still for " .. longest .. " s")
