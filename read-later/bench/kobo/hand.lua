-- Not a scenario by itself: does on the Kobo what ../both.mjs tells it to, one
-- thing after another, until it is told to stop. The address to ask is in
-- hand.txt in the folder of the run.
-- bench: worker=real timeout=1500
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Api = require("readlater.server")
local Event = require("ui/event")
local Menu = require("readlater.menu")
local UIManager = require("ui/uimanager")
local rapidjson = require("rapidjson")

-- A picture of each report takes longer than the sync.
local screenshot = B.screenshot
B.screenshot = function() end

local hand = B.read_file(B.out .. "/hand.txt")
-- computer.txt in the run: the Kobo syncs through the reading server on the
-- computer (../../server), which it has to be paired with. The bench's
-- stand-in has a new address each time, so that is set again once paired.
local Pair = require("readlater.pair")
local Sides = require("readlater.sides")
local computer = L.exists(B.out .. "/computer.txt")
if computer then
    -- L.setup gave the side in use the token of the bench's Readwise.
    local secret = require("readlater.settings").open(""):get("token", Sides.computer)
    local settings = L.setup().shared.settings
    Pair.TARGETS = { "127.0.0.1" }
    if settings:side() == Sides.computer then
        assert(settings:set("token", secret ~= "" and secret or nil, Sides.computer))
    end
    if settings:get("pin", Sides.computer) then
        assert(settings:set("api_base", B.worker, Sides.computer))
    end
else
    L.setup_api()
end

local function plugin() return B.plugin("readlater") end
local function index_of(ui, id)
    for i, item in ipairs(ui.annotation.annotations) do
        if item.drawer and item.pos0 == id then return i, item end
    end
    B.fail("no highlight at " .. tostring(id))
end
-- The paragraph around it says which one of ten equal words it is.
local function shown(ui)
    local out = rapidjson.array{}
    for _, item in ipairs(ui.annotation.annotations) do
        if item.drawer then
            local block = item.pos0:match("^(.*/p%[%d+%])") or item.pos0:match("^(.*/p)/")
            out[#out + 1] = { id = item.pos0, text = item.text, note = item.note or "",
                around = block and ui.document:getTextFromXPointer(block) or "" }
        end
    end
    return out
end

local DO = {}

-- With Wi-Fi on the plugin sends a change soon after it is made.
function DO.wifi(a) L.online = a.on end

function DO.sync()
    L.expect_report()
    plugin():guarded(true, function() Menu.items(plugin()) end) -- as the tap that opens it does
    Menu.sync(plugin())
    local r, text = L.wait_report("sync")
    return { ok = r.ok, said = text, problems = L.problems(r), waiting = r.waiting or 0, taken = r.taken, sent = r.sent,
        removed = r.removed }
end

-- What is on the Kobo: every article with its highlights. Opening a book is
-- also when the plugin places what came from Obsidian, so it is done with each.
function DO.state()
    local out = rapidjson.array{}
    B.close()
    for id, record in L.store():each() do
        if record.file and L.exists(record.file) then
            local ui = L.open(id)
            out[#out + 1] = { url = id, note = record.edits and record.edits.note or record.note or "",
                page = ui:getCurrentPage(), pages = ui.document:getPageCount(), highlights = shown(ui) }
            B.close()
        end
    end
    return out
end

function DO.has(a)
    local record = L.record(a.url)
    return { yes = record ~= nil and record.file ~= nil and L.exists(record.file) }
end

function DO.open(a)
    local ui = L.open(a.url)
    return { page = ui:getCurrentPage(), pages = ui.document:getPageCount(), highlights = shown(ui) }
end
function DO.close() B.close() end

function DO.highlight(a)
    local ui = B.ui()
    local item = L.owner_highlight(ui, a.from, a.to, a.nth)
    if a.note then item.note = a.note end
    if a.note and L.online then
        ui:handleEvent(Event:new("AnnotationsModified", { item, nb_notes_added = 1, nb_highlights_added = -1 }))
    end
    return { id = item.pos0, text = item.text }
end

function DO.note(a)
    local ui = B.ui()
    local _, item = index_of(ui, a.id)
    local before = item.note or ""
    item.note = a.add and (before == "" and a.add or before .. " " .. a.add) or a.text
    ui:handleEvent(Event:new("AnnotationsModified", { item }))
    return { before = before, note = item.note }
end

function DO.unhighlight(a)
    local ui = B.ui()
    local i, item = index_of(ui, a.id)
    local note = item.note or ""
    ui.bookmark:removeItemByIndex(i)
    return { note = note }
end

function DO.article_note(a)
    -- What the plugin said about a failure can still be there.
    B.close_dialogs()
    Menu.edit_note(plugin())
    B.sleep(0.2)
    local before = L.top():getInputText()
    L.fill_dialog(a.add and (before == "" and a.add or before .. " " .. a.add) or a.text)
    B.close_dialogs()
    return { before = before }
end

function DO.link(a)
    Menu.save_link(plugin(), a.url)
    B.close_dialogs()
end

function DO.page(a)
    local ui = B.ui()
    ui:handleEvent(Event:new("GotoPage", a.page or math.max(1, math.floor(a.at * ui.document:getPageCount()))))
    B.sleep(0.2)
    return { page = ui:getCurrentPage(), pages = ui.document:getPageCount() }
end

function DO.finish()
    B.ui().doc_settings:saveSetting("summary", { status = "complete" })
    B.close()
end
function DO.later()
    for _, item in ipairs(Menu.document_items(plugin())) do
        local text = item.text or item.text_func()
        if text:find("Move to Later", 1, true) then item.callback() break end
    end
    -- With Wi-Fi on it goes at once.
    if L.online then B.sleep(1.5) end
    B.close_dialogs()
    B.close()
end

-- A book of your own on the Kobo, no article.
function DO.book(a)
    local Epub = require("readlater.epub")
    local r = Epub.build{ html = a.html, id = a.file, title = a.title, author = a.author, out_path = B.docs .. "/" .. a.file,
        zip = Epub.koreader_zip(), fs = plugin().shared.fs, fetch = function() return { ok = false, error = "none" } end }
    B.check(r.ok, "the book was made")
end
function DO.open_book(a) return { highlights = shown(B.open(B.docs .. "/" .. a.file)) } end

-- What goes wrong for the Kobo from now on (worker_server.py).
function DO.trouble(a) L.config(a.rules) end

-- The Kobo stops dead around a request: before it is sent, or after the
-- server took it and before the plugin knows.
local request = Api.request
function DO.live() Api.request = request end
function DO.die(a)
    local skip = a.skip or 0
    function Api:request(method, path, body)
        local hit = method == a.method and path:find(a.path, 1, true) == 1
        if hit and skip > 0 then
            skip, hit = skip - 1, false
        end
        if hit and a.when == "before" then os.execute("kill -9 $PPID") end
        local r = request(self, method, path, body)
        if hit then os.execute("kill -9 $PPID") end
        return r
    end
end

function DO.picture(a) return { file = screenshot(a.name) } end

-- The computer side. The reading server itself, without the bench in between,
-- is at the port in server.port.
local function settings()
    local p = plugin()
    if not p.shared then p:guarded(true, function() Menu.items(p) end) end
    return p.shared.settings
end
local function server_port() return tonumber(B.read_file(B.out .. "/../worker/server.port")) end
local pairing
-- Settings > Pair with your computer, as the tap does: the computer is found
-- on the network and the code shows. With `base` the address is typed instead.
function DO.pair_start(a)
    local PairUI = require("readlater.pair_ui")
    Pair.PORT = server_port()
    pairing = nil
    if a.base then
        local stop, reason = PairUI.begin(plugin(), a.base, function(code) pairing = { code = code } end,
            function(result) pairing.result = result end)
        return stop and { code = pairing.code } or { refused = reason }
    end
    PairUI.run(plugin())
    B.sleep(0.5)
    local top = L.top()
    local shown = top and (top.title or top.text or "") or ""
    pairing = { code = shown:match("%w%w%w%w %w%w%w%w %w%w%w%w %w%w%w%w"), dialog = true }
    if a.picture then screenshot(a.picture) end
    return { code = pairing.code, shown = shown }
end
-- How it ended, once the code was typed on the computer or refused there.
function DO.pair_result()
    for _ = 1, 100 do
        local text = L.top_text()
        if pairing.result or (pairing.dialog and (text:find("Paired with", 1, true) or not L.top().title)) then break end
        B.sleep(0.2)
    end
    local shown = L.top_text()
    B.close_dialogs()
    local s = settings()
    local secret = s:get("token", Sides.computer)
    B.check(secret == "" or not shown:find(secret, 1, true), "the secret is not shown")
    return { shown = shown, reason = pairing.result and pairing.result.reason, side = s:get("side"),
        paired = s:get("pin", Sides.computer) ~= nil and secret ~= "", base = s:get("api_base", Sides.computer) }
end
function DO.find() Pair.PORT = server_port() return { found = Pair.find(plugin().shared.net) } end
-- The address the Kobo has for the computer, as the bench or as you set it.
function DO.address(a)
    Pair.PORT = server_port()
    if a.base then assert(settings():set("api_base", a.base, Sides.computer)) end
    return { base = settings():get("api_base", Sides.computer), front = B.worker, server = "https://127.0.0.1:" .. server_port() }
end
function DO.side(a)
    assert(settings():set("side", a.side))
end
-- The computer is not on this network, or is again.
function DO.find_off() Pair.TARGETS = {} end
function DO.find_on() Pair.TARGETS = { "127.0.0.1" } end
-- What the menu says and offers for the side in use.
function DO.settings_rows() return { rows = L.texts(Menu.settings(plugin())) } end

-- kobo-draw next to this plugin (../drawing.mjs).
function DO.draw_pair(a)
    local draw = B.plugin("kobodraw")
    draw.shared.settings:set("hub_host", "127.0.0.1")
    draw.shared.settings:set("hub_port", a.port)
    draw:start_pairing({ host = "127.0.0.1", port = a.port })
    return { code = draw.shared.pair_run.dialog.text:match("%w%w%w%w[ -]%w%w%w%w[ -]%w%w%w%w[ -]%w%w%w%w") }
end
function DO.draw_paired()
    local macs = B.plugin("kobodraw").shared.macs
    for _ = 1, 50 do
        if not macs:is_empty() then break end
        B.sleep(0.1)
    end
    B.close_dialogs()
    return { yes = not macs:is_empty() }
end
-- "Draw note" on a highlight, and a stroke. The highlight is made when there
-- is none with this text yet.
function DO.draw(a)
    local ui = B.ui()
    local index
    for i, item in ipairs(ui.annotation.annotations) do
        if item.drawer and item.text == a.text then index = i end
    end
    if not index then index = index_of(ui, L.owner_highlight(ui, a.text).pos0) end
    ui.kobodraw:draw_note_for_selection(ui.highlight, index)
    B.sleep(1)
    local canvas = require("kobodraw.canvas_widget").current()
    B.check(canvas, "the drawing is open")
    local xs, ys, ps = {}, {}, {}
    for i = 1, 40 do
        xs[i], ys[i], ps[i] = 100 + i * 15, a.y + (i % 2) * 90, 0.5
    end
    canvas.note:apply(require("kobodraw.ink").change({}, {
        require("kobodraw.excalidraw").freedraw(a.id, "#1e1e1e", 5, xs, ys, ps, 1, canvas.note:now_ms()) }))
    canvas:after_change()
    canvas:onClose()
    B.sleep(1)
    B.close_dialogs()
    return { note = ui.annotation.annotations[index].note or "" }
end

-- What Draw sends by itself: its drawings, to its own program on the Mac.
function DO.draw_send()
    local answer
    UIManager:broadcastEvent(Event:new("KoboDrawSendNotes", function(result) answer = result end))
    return answer or { ok = false, reason = "nobody answered", sent = 0 }
end
-- The first entries of Tools, as the menu shows them.
function DO.tools()
    local ui = B.ui() or B.fm()
    local _, _, tab = L.find_entry(ui.menu)
    return { first = L.texts({ tab[1], tab[2], tab[3] }) }
end

local last = { hello = B.worker_control_url }
while true do
    local code, next_one = B.request("POST", hand, last)
    B.check(code == 200, "both.mjs answers: " .. tostring(code))
    if next_one.what == "stop" then break end
    if next_one.what == "wait" then
        last = { waiting = true }
        B.sleep(0.05)
    else
        last = { answer = DO[next_one.what](next_one) or { done = true } }
    end
end
