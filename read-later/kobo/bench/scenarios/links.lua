-- Save to Obsidian on a link, in the real KOReader: a link of a downloaded
-- article is tapped, KOReader's link dialog has the button, the link waits in
-- the library (no network is asked), the menu lists it, and the next Sync
-- sends it. The page comes down once Obsidian saved it. A link saved twice
-- waits once.
-- bench: worker=real timeout=240
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local LINK = "https://en.wikipedia.org/wiki/Douglas_McIlroy"

L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
local r = L.sync("1-first")
B.eq(L.problems(r), "", "first sync: nothing to look at")
L.log()

-- The link as the built book has it, on whichever page it is.
local ui = L.open(tools)
local found
for page = 1, ui.document:getPageCount() do
    ui:handleEvent(Event:new("GotoPage", page))
    B.sleep(0.2)
    for _, link in ipairs(ui.document:getPageLinks() or {}) do
        if link.uri == LINK then found = link end
    end
    if found then break end
end
B.check(found, "the book has the article's link to the web as it was")

-- Tapping it: KOReader's dialog for a link to the web, with our button.
local function button(text)
    local dialog = ui.link.external_link_dialog
    for _, row in ipairs(dialog and dialog.buttons or {}) do
        for _, b in ipairs(row) do
            if b.text == text then return b end
        end
    end
end
local function tap_link(url)
    B.check(ui.link:onGotoLink({ xpointer = url }), "KOReader took the link: " .. url)
    B.sleep(0.3)
    B.check(ui.link.external_link_dialog, "the link dialog is up")
end
tap_link(found.uri)
B.check(button("Save to Obsidian"), "the dialog has Save to Obsidian")
B.check(button("Copy"), "next to KOReader's own buttons")
B.screenshot("link-dialog")
button("Save to Obsidian").callback()
B.sleep(0.3)
B.eq(L.top_text(), "Saved. It goes to Obsidian at the next Sync.", "said so")
B.screenshot("link-saved")
B.eq(table.concat(L.store():links(), " "), LINK, "the link waits in the library")
B.eq(#L.log(), 0, "nothing was asked of the network")
B.close_dialogs()

-- The same link again waits once.
tap_link(found.uri)
button("Save to Obsidian").callback()
B.sleep(0.3)
B.eq(L.top_text(), "This link already waits for the next Sync.")
B.close_dialogs()
B.eq(#L.store():links(), 1)

-- A link that is not to the web gets no button.
ui.link:onGoToExternalLink("mailto:someone@example.org")
B.sleep(0.2)
B.eq(button("Save to Obsidian"), nil, "no button for a mail address")
B.close_dialogs()

-- The menu lists what waits.
local _, entry = L.find_entry(ui.menu)
local items = entry.sub_item_table_func()
local waiting = L.menu_item(items, "Links to save at the next Sync: 1")
waiting.callback()
B.sleep(0.3)
B.screenshot("links-waiting")
B.close_dialogs()

-- The next Sync sends it, first of all. Until Obsidian saved the page
-- nothing comes down, then it does.
r = L.sync("2-link")
B.eq(L.problems(r), "")
B.eq(r.sent.links, 1)
B.eq(r.links, 0, "none waits")
B.eq(#L.store():links(), 0)
L.same(L.messages()[1], { kind = "save_link", article = "", body = { url = LINK } })
B.eq(L.log()[1].method, "POST", "the link goes first")
L.dots()
local page = L.html("mcilroy", "<p>He wrote many small tools.</p>", { title = "Douglas McIlroy" })
r = L.sync("3-saved")
B.eq(r.sent.links, 0, "nothing is sent twice")
B.eq(r.taken.articles, 1)
B.check(L.exists(L.record(page).file), "the saved page is a file in the library")
