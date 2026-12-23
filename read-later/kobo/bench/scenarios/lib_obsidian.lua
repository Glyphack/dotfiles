--[[
Not a scenario: the helpers the scenarios share. They tap the plugin's real
menu, and play the part of Obsidian for the server of the API.
  local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)

The device:
L.setup()            builds the plugin's menu once (the plugin makes its
                     shared state then) and returns the file browser's plugin
                     instance. The plugin is told Wi-Fi is off (this build
                     says it is always on), so changes wait for a sync; with
                     L.online = true they are sent at once
L.setup_api()        the same with the API chosen, its address and token taken
                     from read-later-token.txt as an owner puts it there
L.sync(name)         taps Read later > Sync in the real menu of what is on
                     screen, waits for the report, screenshots it, closes
                     it; returns the report and the text shown
L.start_sync()       only the tap; L.wait_report(name) is the rest
L.expect_report()    before a sync started some other way, then
                     L.wait_report(name)
L.store()            the library of the side in use
L.record(id)         its record of an article
L.open(id)           opens an article and waits for what the plugin does on
                     open (position, waiting highlights)
L.hit(ui, text, n)   the nth place the book has `text`
L.owner_highlight(ui, from, to, nth)  a highlight as the owner makes one
L.kobo_highlights(ui)  "text[note]" of every highlight in the open book, in
                     the book's order
L.fill_dialog(text)  types into the input dialog on top and taps Save
L.menu_item(items, text), L.texts(items), L.find_entry(menu)
L.top(), L.top_text(), L.exists(path), L.problems(report)
L.same(a, b, what)   like B.eq, for tables

Obsidian and the server:
L.url(name)          the address of an article
L.article(name, fields)  the vault's Inbox gets fixtures/articles/<name>.html,
                     and so does the server. fields: title, author, note...
L.html(name, html, fields)  the same with this text
L.vault              the articles in Obsidian's Inbox by address; moved,
                     links and books: what the messages brought besides
L.messages()         what waits in the server, without id and time
L.dots()             one sync of Obsidian: applies the messages to the vault
                     and uploads the Inbox, which deletes them. Returns how
                     many it applied
L.put()              only uploads the Inbox, as it does when you leave
L.upload(articles, applied)  this as the Inbox
L.log()              the plugin's requests since the last call
L.config(rules)      what goes wrong next (worker_server.py)
]]
return function(B)
    local L = {}
    local UIManager = require("ui/uimanager")
    local Event = require("ui/event")
    local lfs = require("libs/libkoreader-lfs")
    local rapidjson = require("rapidjson")
    local util = require("util")
    local SyncUI = require("readlater.sync_ui")
    local Kodoc = require("readlater.kodoc")

    function L.exists(path)
        return lfs.attributes(path, "mode") ~= nil
    end

    function L.texts(items)
        local out = {}
        for i, item in ipairs(items) do
            out[i] = item.text or item.text_func()
        end
        return table.concat(out, " | ")
    end

    function L.top()
        local w = UIManager._window_stack[#UIManager._window_stack]
        return w and w.widget
    end

    function L.top_text()
        local w = L.top()
        return w and type(w.text) == "string" and w.text or ""
    end

    -- The tab of a KOReader main menu that holds the plugin's entry.
    function L.find_entry(menu)
        if not menu.tab_item_table then
            menu:setUpdateItemTable()
        end
        for tab_index, tab in ipairs(menu.tab_item_table) do
            for _, item in ipairs(tab) do
                if item.text == "Read later" then
                    return tab_index, item, tab
                end
            end
        end
    end

    function L.menu_item(items, text)
        for _, item in ipairs(items) do
            if (item.text or item.text_func()) == text then
                return item
            end
        end
        B.fail("no menu entry " .. text .. " among: " .. L.texts(items))
    end

    -- One store for every instance of the plugin; the file browser's
    -- instance has its shared state from setup on.
    local first_plugin

    function L.setup()
        local p = B.plugin("readlater")
        B.check(p, "the plugin loaded")
        local _, entry = L.find_entry(B.fm().menu)
        B.check(entry, "the file browser's menu has the plugin's entry")
        entry.sub_item_table_func()
        assert(p.shared.settings:set("cafile", B.cafile))
        p.shared.online = function() return L.online == true end
        first_plugin = p
        return p
    end

    function L.store()
        return assert(SyncUI.store(first_plugin))
    end

    function L.record(id)
        return L.store():get(id)
    end

    function L.problems(report)
        local out = {}
        for _, p in ipairs(report.problems or {}) do
            out[#out + 1] = (p.title and (p.title .. ": ") or "") .. p.text
        end
        return table.concat(out, "\n")
    end

    -- The report of the last sync: SyncUI shows it through show_report.
    local last_report
    local show_report = SyncUI.show_report
    SyncUI.show_report = function(report)
        last_report = report
        return show_report(report)
    end

    -- Before a sync started some other way than L.start_sync.
    function L.expect_report()
        last_report = nil
    end

    function L.start_sync()
        L.expect_report()
        local ui = B.ui() or B.fm()
        local tab_index, entry = L.find_entry(ui.menu)
        B.check(entry, "the menu has the plugin's entry")
        ui.menu:onShowMenu(tab_index)
        B.sleep(0.3)
        local touchmenu = ui.menu.menu_container[1]
        touchmenu:onMenuSelect(entry)
        B.sleep(0.2)
        touchmenu:onMenuSelect(L.menu_item(touchmenu.item_table, "Sync"))
    end

    function L.wait_report(name)
        B.wait(function() return last_report end, 120, "the sync (" .. name .. ")")
        B.sleep(0.3)
        B.screenshot("report-" .. name)
        local text = L.top_text()
        B.log("sync " .. name .. ": " .. text:gsub("\n", " / "))
        B.close_dialogs()
        B.sleep(0.2)
        return last_report, text
    end

    function L.sync(name)
        L.start_sync()
        return L.wait_report(name)
    end

    function L.hit(ui, pattern, nth)
        local hits = ui.document:findAllText(pattern, false, 0, 10, false, Kodoc.SEARCH_FLAGS)
        ui.document:clearSelection()
        B.check(hits and hits[nth or 1], "the book has: " .. pattern)
        return hits[nth or 1]
    end

    -- A highlight made the way ReaderHighlight:saveHighlight makes one,
    -- from the start of `from` to the end of `to` (the same passage when
    -- nil); nth: on the nth place the book has `from`.
    function L.owner_highlight(ui, from, to, nth)
        local pos0, pos1 = L.hit(ui, from, nth).start, L.hit(ui, to or from, nth)["end"]
        local item = {
            page = pos0, pos0 = pos0, pos1 = pos1,
            text = util.cleanupSelectedText(ui.document:getTextFromXPointers(pos0, pos1)),
            drawer = ui.view.highlight.saved_drawer,
            color = ui.view.highlight.saved_color,
            chapter = ui.toc:getTocTitleByPage(pos0),
        }
        local index = ui.annotation:addItem(item)
        ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = 1, index_modified = index }))
        return item
    end

    function L.open(id)
        local ui = B.open(L.record(id).file)
        B.wait(function()
            local rec = L.record(id)
            if rec.remote_progress ~= nil then
                return false
            end
            for _, entry in pairs(rec.highlights or {}) do
                if entry.state == "pending" then
                    return false
                end
            end
            return true
        end, 20, "the plugin's work on opening " .. id)
        B.sleep(0.2)
        return ui
    end

    function L.fill_dialog(text)
        local dialog = L.top()
        B.check(dialog and dialog.setInputText, "an input dialog is on top")
        dialog:setInputText(text)
        dialog.buttons[1][2].callback()
        B.sleep(0.2)
    end

    local function control(method, path, body)
        local code, answer = B.request(method, B.worker_control_url .. path, body)
        B.check(code == 200, method .. " " .. path .. " on the server: " .. tostring(code))
        return answer
    end

    L.vault = { moved = {}, links = {}, books = {} }

    function L.setup_api()
        local p = L.setup()
        assert(p.shared.settings:set("side", "api"))
        local file = p.shared.home .. "/read-later-token.txt"
        B.write_file(file, B.worker .. "\n" .. B.worker_token .. "\n")
        require("readlater.menu").items(p)
        B.check(L.top_text():find("were read from", 1, true), "the token file was taken: " .. L.top_text():sub(1, 40))
        B.check(not L.top_text():find(B.worker_token, 1, true), "the token is not shown")
        B.close_dialogs()
        B.eq(L.exists(file), false, "the token file is deleted")
        B.eq(p.shared.settings:get("api_base"), B.worker)
        return p
    end

    function L.url(name)
        return "https://example.org/reading/" .. name .. "?a=1&b=two words"
    end

    function L.upload(articles, applied)
        control("PUT", "/inbox?applied=" .. (applied or 0), rapidjson.array(articles))
    end

    local order = {}
    function L.put(applied)
        local articles = {}
        for _, url in ipairs(order) do
            articles[#articles + 1] = L.vault[url]
        end
        L.upload(articles, applied)
    end

    function L.html(name, html, fields)
        local url = L.url(name)
        local a = { url = url, title = name, author = "", site = "example.org", note = "", progress = 0,
            progress_at = "", html = html:gsub("{BASE}", B.worker), highlights = rapidjson.array{} }
        for k, v in pairs(fields or {}) do a[k] = v end
        if not order[url] then order[#order + 1], order[url] = url, true end
        L.vault[url] = a
        L.put()
        return url
    end

    function L.article(name, fields)
        return L.html(name, B.read_file(B.fixtures .. "/articles/" .. name .. ".html"), fields)
    end

    function L.messages()
        local out = {}
        for i, m in ipairs(control("GET", "/messages").messages) do
            B.check(m.at:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"), "an ISO time: " .. tostring(m.at))
            out[i] = { kind = m.kind, article = m.article, body = m.body }
        end
        return out
    end

    -- What Obsidian makes of each message.
    local function note_after(old, new, was)
        if old == was or old == new then return new end
        return old == "" and new or new == "" and old or old .. "\n\n" .. new
    end
    local function find(list, body)
        for i, h in ipairs(list) do
            if h.text == body.text and h.context == body.context then return i, h end
        end
    end
    local APPLY = {
        highlight = function(a, body)
            local _, h = find(a.highlights, body)
            if h then
                h.note = note_after(h.note, body.note, body.was)
            else
                table.insert(a.highlights, { text = body.text, context = body.context, note = body.note })
            end
        end,
        unhighlight = function(a, body)
            local i, h = find(a.highlights, body)
            if h and h.note == body.was then table.remove(a.highlights, i) end
        end,
        article_note = function(a, body) a.note = note_after(a.note, body.text, body.was) end,
        progress = function(a, body, at)
            if at > a.progress_at then a.progress, a.progress_at = body.value, at end
        end,
        move = function(a, body) L.vault.moved[a.url] = body.to end,
    }

    function L.dots()
        local messages = control("GET", "/messages").messages
        for _, m in ipairs(messages) do
            if m.kind == "save_link" then
                table.insert(L.vault.links, m.body.url)
            elseif m.kind == "book_highlight" then
                table.insert(L.vault.books, m.body)
            elseif L.vault[m.article] then
                APPLY[m.kind](L.vault[m.article], m.body, m.at)
            end
        end
        for _, m in ipairs(messages) do
            if m.kind == "move" then L.vault[m.article] = nil end
        end
        L.put(#messages > 0 and messages[#messages].id or 0)
        return #messages
    end

    local function plain(v)
        if type(v) ~= "table" then return tostring(v) end
        local keys, out = {}, {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for i, k in ipairs(keys) do out[i] = tostring(k) .. " = " .. plain(v[k]) end
        return "{ " .. table.concat(out, ", ") .. " }"
    end
    function L.same(actual, expected, what)
        B.eq(plain(actual), plain(expected), what)
    end

    function L.log()
        local log = control("GET", "/__log")
        control("DELETE", "/__log")
        return log
    end

    function L.config(rules)
        control("POST", "/__config", { rules = rapidjson.array(rules) })
    end

    function L.kobo_highlights(ui)
        local out = {}
        for _, item in ipairs(ui.annotation.annotations) do
            if item.drawer then
                out[#out + 1] = item.text .. "[" .. (item.note or "") .. "]"
            end
        end
        return table.concat(out, " | ")
    end

    return L
end
