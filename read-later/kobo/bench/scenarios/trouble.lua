-- The server or the network fails: an error, an answer that got lost, a
-- refused list, a wrong token, an owner who stops the sync, and a server that
-- lost its articles. Nothing is lost, and what arrives twice is one highlight
-- in Obsidian.
-- bench: worker=real timeout=300
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Event = require("ui/event")

local p = L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
local water = L.article("slow-water", { title = "Slow Water" })

-- 1. The server fails before anything came down, then its answer is lost.
L.config{ { method = "GET", path = "/inbox", status = 500 } }
local r, shown = L.sync("1-list-fails")
B.eq(r.ok, false)
B.check(shown:find("Sync stopped", 1, true) or shown:find("stopped", 1, true), shown)
L.config{ { method = "GET", path = "/inbox", lost = true } }
r = L.sync("2-list-lost")
B.eq(r.ok, false)
B.eq(r.taken.articles, 0)
r = L.sync("3-all-of-them")
B.eq(r.ok, true)
B.eq(r.taken.articles, 2)

-- 2. Three highlights: the server fails, then takes them but its answer is
-- lost. Both times the device does not know, so it sends again.
local ui = L.open(tools)
for i, text in ipairs{ "Make it work.", "Make it right.", "Measure before you cut." } do
    local item = L.owner_highlight(ui, text)
    item.note = "note " .. i
end
ui:handleEvent(Event:new("GotoPage", 2))
B.sleep(0.2)
B.close()
L.config{ { method = "POST", path = "/messages", status = 500 } }
r = L.sync("4-post-fails")
B.eq(r.ok, false)
B.eq(#L.messages(), 0)
L.config{ { method = "POST", path = "/messages", lost = true } }
r, shown = L.sync("5-answer-lost")
B.eq(r.ok, false)
B.eq(#L.messages(), 4, "the server has them")
B.eq(L.exists(L.record(tools).file), true)
r = L.sync("6-again")
B.eq(L.problems(r), "")
B.eq(r.sent.highlights, 3)
B.eq(r.sent.positions, 1)
B.eq(#L.messages(), 8, "they came twice")
L.dots()
B.eq(#L.vault[tools].highlights, 3, "and are in Obsidian once")
r = L.sync("7-back")
B.eq(#L.messages(), 0)
B.eq(r.taken.highlights, 0, "none came back as another one")
ui = L.open(tools)
B.eq(#ui.annotation.annotations, 3)
for _, item in ipairs(ui.annotation.annotations) do
    B.check(item.readlater_id, "each one is linked")
end

-- 3. The server refuses the list: each one goes by itself.
L.owner_highlight(ui, "Make it fast")
L.owner_highlight(ui, "Then cut.")
B.close()
L.config{ { method = "POST", path = "/messages", status = 400 } }
r = L.sync("8-list-refused")
B.eq(r.ok, true)
B.eq(r.sent.highlights, 2)
B.eq(L.problems(r), "")
-- One of two refused for good: named, and kept on the device.
L.dots()
L.sync("9-quiet")
ui = L.open(water)
L.owner_highlight(ui, "Nobody thanked her")
L.owner_highlight(ui, "chalk board")
B.close()
L.config{ { method = "POST", path = "/messages", status = 400, count = 2 } }
r = L.sync("10-one-refused")
B.eq(r.ok, true)
B.eq(r.sent.highlights, 1)
B.check(L.problems(r):find("Nobody thanked her", 1, true) or L.problems(r):find("chalk board", 1, true), L.problems(r))
L.dots()

-- 4. A wrong token: said so, and nothing leaves the device.
local settings = p.shared.settings
assert(settings:set("token", ("x"):rep(40)))
r, shown = L.sync("11-wrong-token")
B.eq(r.ok, false)
B.eq(r.stopped.kind, "token")
B.check(not shown:find("xxxx", 1, true), "the token is not shown: " .. shown)
B.check(shown:find("The API did not accept the access token", 1, true), shown)
assert(settings:set("token", B.worker_token))

-- 5. The owner stops while a list is on its way. What the server took is
-- noted down, so the next sync does not send it again.
ui = L.open(water)
L.owner_highlight(ui, "Every morning she wrote")
L.owner_highlight(ui, "Waiting is a part of the work")
ui:handleEvent(Event:new("GotoPage", ui.document:getPageCount()))
B.sleep(0.2)
B.close()
L.log()
L.config{ { method = "POST", path = "/messages", delay = 4 } }
-- KOReader's loop first turns after the request, which is when it reads a tap
-- from before.
B.later(2, function()
    B.eq(L.top_text(), "Syncing with Obsidian…", "the only message, and no menu around it")
    B.eq(#B.window_stack(), 2, "only the message over the file browser")
    L.top():onTapClose()
end)
L.start_sync()
B.wait(function() return L.top_text() == "Stop the sync?" end, 30, "the question")
L.top().ok_callback()
r = L.wait_report("12-stopped")
B.eq(r.ok, false)
B.eq(r.stopped.kind, "cancelled")
L.config{}
local sent = #L.messages()
r = L.sync("13-after-stop")
B.eq(r.ok, true)
local texts = {}
for _, m in ipairs(L.messages()) do
    if m.kind == "highlight" then texts[#texts + 1] = m.body.text end
end
table.sort(texts)
B.fact("messages_when_stopped", sent)
B.eq(table.concat(texts, " | "), "Every morning she wrote | Waiting is a part of the work", "each once")
L.dots()

-- 6. The server has lost its articles. A minute later nothing has left the
-- device; one article that is really gone does.
L.upload{}
r, shown = L.sync("14-empty")
B.eq(r.removed, 0)
B.check(shown:find("looked incomplete", 1, true), shown)
L.upload{ L.vault[tools] }
r = L.sync("15-one-left")
B.eq(r.ok, true)
B.eq(L.exists(L.record(tools).file), true)
B.log("water: " .. tostring(L.record(water) and L.record(water).file) .. " / " .. L.problems(r))

-- 7. Sync as the action a gesture or shortcut can be bound to.
B.check(require("dispatcher").registerAction, "KOReader's dispatcher is there")
L.expect_report()
B.fm():handleEvent(Event:new("ReadLaterSync"))
r = L.wait_report("16-by-action")
B.check(r.ok, "the action ran a sync")
