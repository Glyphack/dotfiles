-- With Wi-Fi on, what the owner changes in an article reaches the server soon
-- after, in the real KOReader: a note from the menu, a highlight, a changed
-- note (KOReader tells nobody about that one), a deleted highlight, Archive.
-- Without Wi-Fi nothing is asked for. Nothing is sent twice.
-- bench: worker=real timeout=240
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Device = require("device")
local Event = require("ui/event")
local Menu = require("readlater.menu")
local SyncUI = require("readlater.sync_ui")

L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
B.eq(L.sync("1-first").taken.articles, 1)
local ui = L.open(tools)
local function plugin() return B.plugin("readlater") end

-- Waits longer than a change needs to be sent; how many requests came.
local function requests_after_a_while()
    L.log()
    B.sleep(SyncUI.UNTOUCHED * 2 + 1)
    return #L.log()
end
-- The last message once there are n, without the reading positions, which
-- turning a page sends too.
local function message(n, what)
    local list
    B.wait(function()
        list = {}
        for _, m in ipairs(L.messages()) do
            if m.kind ~= "progress" then list[#list + 1] = m end
        end
        return #list >= n
    end, 20, what)
    B.eq(#list, n, what)
    return list[n]
end

-- Offline: kept, nothing asked.
local items = Menu.document_items(plugin())
B.eq(L.texts(items), "Note | Archive at the next sync | Move to Later at the next sync")
Menu.edit_note(plugin())
B.sleep(0.2)
L.fill_dialog("Written offline")
B.eq(requests_after_a_while(), 0, "no request without Wi-Fi")
B.eq(L.record(tools).edits.note, "Written offline")

-- Wi-Fi comes on and a page is turned: the note goes.
L.online = true
ui:handleEvent(Event:new("GotoViewRel", 1))
L.same(message(1, "the note written offline"), { kind = "article_note", article = tools, body = { text = "Written offline", was = "" } })
B.wait(function() return L.record(tools).edits == nil end, 5, "the note is noted down as sent")
B.eq(requests_after_a_while(), 0, "sent once")

-- A note from the menu: sent once the menu is closed.
B.eq(L.texts(Menu.document_items(plugin())), "Note | Archive in Obsidian now | Move to Later in Obsidian now")
local tab, entry = L.find_entry(ui.menu)
ui.menu:onShowMenu(tab)
B.sleep(0.3)
local touchmenu = ui.menu.menu_container[1]
touchmenu:onMenuSelect(entry)
B.sleep(0.2)
touchmenu:onMenuSelect(L.menu_item(touchmenu.item_table, "Note"))
B.sleep(0.2)
L.fill_dialog("Written online")
B.sleep(3)
message(1, "not while the menu is open")
touchmenu:closeMenu()
L.same(message(2, "the new note").body, { text = "Written online", was = "Written offline" })
B.wait(function() return L.top_text() == "Sent to Obsidian." end, 5, "the owner is told")
B.screenshot("sent")
B.close_dialogs()

-- A highlight, then its note, then the highlight taken away.
local item = L.owner_highlight(ui, "A default is a decision you make once for everyone.")
-- While the screen is touched, by a pen for one, nothing stops it.
L.log()
for _ = 1, 10 do
    Device.input:eventAdjustHook({ type = 0, code = 0, value = 0, time = { sec = 0, usec = 0 } })
    B.sleep(1)
end
B.eq(#L.log(), 0, "not while the pen writes")
B.wait(function() return item.readlater_id end, 20, "the highlight on the server")
B.eq(message(3, "the highlight").body.text, item.text)
B.eq(L.top(), ui, "nothing is shown for it")
B.check(B.sidecar_data(L.record(tools).file).annotations, "and it is in the sidecar")
B.eq(requests_after_a_while(), 0, "sent once")
item.note = "Changed without an event"
ui:handleEvent(Event:new("GotoViewRel", 1))
B.eq(message(4, "the changed note").body.note, "Changed without an event")
for i, a in ipairs(ui.annotation.annotations) do
    if a == item then
        ui.bookmark:removeItemByIndex(i)
        break
    end
end
B.eq(message(5, "the deleted highlight").kind, "unhighlight")
B.eq(requests_after_a_while(), 0, "sent once")

-- The server is down: it waits, and pages can be turned without a try each.
L.config{ { method = "POST", path = "/messages", status = 503 }, { method = "GET", path = "/inbox", status = 503 } }
item = L.owner_highlight(ui, "Write the help text first.")
B.sleep(SyncUI.UNTOUCHED * 2 + 1)
B.eq(item.readlater_id, nil)
ui:handleEvent(Event:new("GotoViewRel", -1))
B.eq(requests_after_a_while(), 0, "left alone for a while")
L.config{}

-- Archive, asked for in the menu, is tried all the same and takes the
-- waiting highlight along. The open book stays until a sync.
L.menu_item(Menu.document_items(plugin()), "Archive in Obsidian now").callback()
L.same(message(7, "archived").body, { to = "archive" })
B.sleep(0.5)
B.check(item.readlater_id, "the highlight went along")
local file = L.record(tools).file
B.check(L.exists(file), "still here")
B.close()
local r = L.sync("2-after")
B.eq(r.removed, 1)
B.eq(L.exists(file), false)
B.eq(r.sent.highlights + r.sent.edits + r.sent.moved, 0, "nothing was left to send")
