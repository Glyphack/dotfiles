-- The plugin in the real KOReader: it loads in the file browser and in the
-- reader, Tools holds its menu, a token file is taken, the token check goes
-- to the server over verified TLS, Library shows the folder, and a menu that
-- fails to build says why.
-- bench: worker=real timeout=120
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local UIManager = require("ui/uimanager")
local Menu = require("readlater.menu")

local fm = B.fm()
local p = B.plugin("readlater")
B.check(p, "the plugin loaded in the file browser")

-- Tools > Read later in the file browser's real menu.
local tab_index, entry, tab = L.find_entry(fm.menu)
B.check(entry, "the file browser's menu has the plugin's entry")
B.fact("fm_tab_icon", tab.icon)
B.eq(tab.icon, "appbar.tools", "it sits in the Tools tab")
B.eq(tab[1].text, "Read later", "as its first entry")
B.eq(L.texts(entry.sub_item_table_func()), "Library | Sync | Highlights not placed: none | Settings", "the menu's entries")
B.eq(#UIManager._window_stack, 1, "nothing is said without a token file")

-- The menu on screen.
fm.menu:onShowMenu(tab_index)
B.sleep(0.3)
local touchmenu = fm.menu.menu_container[1]
touchmenu:onMenuSelect(entry)
B.sleep(0.3)
B.screenshot("menu")
fm.menu:onCloseFileManagerMenu()
B.sleep(0.2)

-- A token file at the top of the storage, on disk after that in KOReader's
-- settings folder.
B.eq(p.shared.settings:get("side"), "computer", "the first choice")
L.setup_api()
local settings = p.shared.settings
local stored = B.read_file(require("datastorage"):getSettingsDir() .. "/readlater.lua")
B.check(stored and stored:find(B.worker_token, 1, true), "the token is in the plugin's settings file")

-- The token check, against the server.
L.log()
Menu.check_token(p)
B.eq(L.top_text(), "The API accepted the access token.")
B.dismiss_popups()
assert(settings:set("token", "not-the-token"))
Menu.check_token(p)
B.check(L.top_text():find("did not accept the access token", 1, true), "a wrong token is refused: " .. L.top_text())
B.dismiss_popups()
-- Without the bench's CA the certificate is refused, and nothing is sent.
assert(settings:set("cafile", nil))
Menu.check_token(p)
B.fact("untrusted_certificate_text", L.top_text())
B.check(L.top_text():find("The API could not be reached", 1, true), "an untrusted certificate is refused: " .. L.top_text())
B.dismiss_popups()
assert(settings:set("cafile", B.cafile))
assert(settings:set("token", B.worker_token))
B.eq(#L.log(), 2, "the server saw two token checks")

-- Library in the file browser.
-- (Real paths: the file browser shows where a linked folder really is.)
local realpath = require("ffi/util").realpath
local folder = realpath(B.docs) .. "/Read later API"
B.check(not L.exists(folder), "no such folder yet")
Menu.items(p)[1].callback({ closeMenu = function() end })
B.check(L.exists(folder), "Library made the folder")
B.eq(fm.file_chooser.path, folder, "and the file browser shows it")
B.screenshot("library")

-- In the reader: another instance, the same shared settings.
local html = B.docs .. "/hello.html"
B.write_file(html, "<html><body><h1>Hello</h1><p>Hello from the bench.</p></body></html>")
local ui = B.open(html)
local p2 = B.plugin("readlater")
B.check(p2 and p2 ~= p, "the reader has its own instance")
local _, reader_entry, reader_tab = L.find_entry(ui.menu)
B.check(reader_entry, "the reader's menu has the plugin's entry")
B.eq(reader_tab.icon, "appbar.tools", "in the Tools tab")
B.eq(reader_tab[1].text, "Read later", "as its first entry")
B.eq(L.texts(reader_entry.sub_item_table_func()), "Library | Sync | Highlights not placed: none | Settings")
B.check(p2.shared == p.shared, "both instances share one settings object")

-- A menu that fails to build says why, and leaves KOReader alone.
local real_items = Menu.items
Menu.items = function() error("boom") end
B.eq(#reader_entry.sub_item_table_func(), 0)
Menu.items = real_items
B.check(L.top_text():find("boom", 1, true), "the failure is shown: " .. L.top_text():sub(1, 200))
B.dismiss_popups()

-- Library from the open book, tapped in the real menu: the menu closes,
-- the book closes and the folder shows.
local ReaderUI = require("apps/reader/readerui")
local FileManager = require("apps/filemanager/filemanager")
local reader_tab_index, entry_again = L.find_entry(ui.menu)
ui.menu:onShowMenu(reader_tab_index)
B.sleep(0.3)
local reader_menu = ui.menu.menu_container[1]
reader_menu:onMenuSelect(entry_again)
B.sleep(0.2)
B.screenshot("menu-in-book")
local library_item
for _, item in ipairs(reader_menu.item_table) do
    if item.text == "Library" then
        library_item = item
    end
end
B.check(library_item, "the open submenu has Library")
reader_menu:onMenuSelect(library_item)
B.wait(function() return ReaderUI.instance == nil and FileManager.instance end, 20, "the file browser")
B.sleep(0.3)
B.eq(FileManager.instance.file_chooser.path, folder, "the file browser shows the folder")
B.check(B.sidecar_file(html), "the book's sidecar was written on the way out")
