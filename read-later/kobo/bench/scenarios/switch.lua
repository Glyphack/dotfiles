-- The computer and the API on one device, each with its real folder, records,
-- token and highlights: switching there and back in the menu loses nothing,
-- and neither side gets or removes anything of the other.
-- bench: worker=real timeout=300
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Menu = require("readlater.menu")

local p = L.setup()
local settings = p.shared.settings
B.eq(settings:get("side"), "computer", "the first choice")

-- The switch, tapped in the real menu.
local function choose(side)
    local screen = B.ui() or B.fm()
    local tab, entry = L.find_entry(screen.menu)
    screen.menu:onShowMenu(tab)
    B.sleep(0.3)
    local menu = screen.menu.menu_container[1]
    menu:onMenuSelect(entry)
    B.sleep(0.2)
    menu:onMenuSelect(L.menu_item(menu.item_table, "Settings"))
    B.sleep(0.2)
    for _, item in ipairs(menu.item_table) do
        if item.text_func and item.text_func():find("Sync with", 1, true) then
            menu:onMenuSelect(item)
            break
        end
    end
    B.sleep(0.2)
    menu:onMenuSelect(L.menu_item(menu.item_table, side))
    B.sleep(0.2)
    B.screenshot("choose-" .. side)
    menu:backToUpperMenu()
    B.sleep(0.2)
    local rows = L.texts(menu.item_table)
    B.screenshot("settings-" .. side)
    menu:closeMenu()
    B.close_dialogs()
    return rows
end
local rows = choose("API")
B.eq(rows, "Access token: not set | Check the access token | Sync when the device goes to sleep | Last sync: never | "
    .. "Sync with: API | Address of the server: not set")
L.setup_api()
local tools = L.article("small-tools", { title = "The Craft of Small Tools" })
B.eq(L.sync("1-api").taken.articles, 1)
local ui = L.open(tools)
L.owner_highlight(ui, "Make it work.")
B.close()
local api_file = L.record(tools).file

-- The computer: nothing of the API's is there, and before pairing nothing is
-- asked of anybody.
rows = choose("Computer")
B.check(rows:find("^Pair with your computer | Check the connection"), rows)
L.log()
L.start_sync()
B.sleep(0.5)
B.check(L.top_text():find("not paired with your computer yet", 1, true), L.top_text())
B.close_dialogs()
B.eq(L.record(tools), nil, "the API's records are not the computer's")
B.eq(settings:get("token"), "")
B.eq(#L.log(), 0, "the API is not asked")
-- As after pairing, with the certificate of the bench's server, whose pin is
-- checked as with the real one (../../bench tests the reading server itself).
local digest = io.popen("openssl x509 -in '" .. B.bench .. "/work/tls/server.pem' -noout -fingerprint -sha256"):read("*a")
assert(settings:set("pin", digest:match("=(.*)"):gsub("[^%x]", ""):lower()))
assert(settings:set("api_base", B.worker))
assert(settings:set("token", B.worker_token))
local r = L.sync("2-computer")
B.eq(L.problems(r), "")
B.eq(r.taken.articles, 1)
local computer_file = L.record(tools).file
B.check(computer_file ~= api_file and L.exists(computer_file) and L.exists(api_file), "a file for each")
ui = L.open(tools)
B.eq(L.kobo_highlights(ui), "", "a book of its own")
B.close()
-- Another certificate: nothing is sent.
assert(settings:set("pin", ("ab"):rep(32)))
L.log()
local shown
r, shown = L.sync("3-another-computer")
B.eq(r.stopped.kind, "cert")
B.check(shown:find("not the one this e-reader is paired with", 1, true), shown)
B.eq(#L.log(), 0)

choose("API")
r = L.sync("4-api-again")
B.eq(L.problems(r), "")
B.eq(r.taken.articles, 0, "nothing is downloaded twice")
B.eq(r.removed, 0)
B.eq(r.sent.highlights, 1, "the highlight made before the switch")
B.eq(L.messages()[1].body.text, "Make it work.")
B.check(L.exists(computer_file) and L.exists(api_file), "both are still here")

-- An article of the other side opens as a book that is not synced.
ui = B.open(computer_file)
B.eq(L.texts(Menu.items(B.plugin("readlater"))):find("Move to Later", 1, true), nil, "no entries for it")
B.close()
