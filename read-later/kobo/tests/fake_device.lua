--[[
The device side for the sync tests, in memory: a file system (the fs of
the sync's ctx), an Epub module whose build writes a stand-in file, and a
Kodoc module with the same functions and result shapes as kodoc.lua.

  local dev = FakeDevice.new()
  dev.kodoc, dev.epub, dev.fs      -- for ctx
  dev:open(file)                   -- the book open in dev.ui
  dev:highlight(file, text, note, context)  -- the owner highlights on the device
                                   -- (context: Kodoc's readlater_context)
  dev.books[file]                  -- { known, linked, items, page, pages,
                                   --   finished, last_read, text }

A book's text is the HTML Epub.build was given, without tags. A book is
"known" (it has a sidecar) once it was opened or highlighted. Positions
in the open book are byte offsets in its text, as strings.
]]

local Kodoc = require("readlater.kodoc")

local FakeDevice = {}
FakeDevice.__index = FakeDevice

local function plain(html)
    return (html or ""):gsub("<[^>]*>", " "):gsub("%s+", " ")
end

function FakeDevice.new()
    local dev = setmetatable({ files = {}, dirs = {}, books = {}, ui = { name = "ui" }, open_file = nil,
        jumps = {}, saves = 0, removed = {}, built = {}, epub_fail = {}, n = 0 }, FakeDevice)

    dev.fs = {
        mode = function(path)
            if dev.files[path] then return "file" end
            if dev.dirs[path] then return "directory" end
            return nil
        end,
        make_dir = function(path)
            if dev.mkdir_fails then return nil, "Read-only file system" end
            dev.dirs[path] = true
            return true
        end,
        rename = function(a, b)
            dev.files[b], dev.files[a] = dev.files[a], nil
            return true
        end,
        remove = function(path)
            dev.files[path] = nil
            return true
        end,
    }

    dev.epub = {
        build = function(args)
            dev.built[#dev.built + 1] = args
            if type(args.html) ~= "string" or not args.html:match("%S") then
                return { ok = false, kind = "no_content", error = "the document has no HTML content" }
            end
            local fail = dev.epub_fail[args.id]
            if fail then
                return { ok = false, kind = fail, error = "could not build" }
            end
            if args.progress and args.progress(0, 1) == false then
                return { ok = false, kind = "cancelled", error = "cancelled" }
            end
            local text = plain(args.html)
            dev.files[args.out_path] = "epub " .. args.id
            dev.books[args.out_path] = { known = false, linked = false, items = {}, text = text,
                page = 1, pages = 100, finished = false }
            return { ok = true, images = 0, skipped = 0 }
        end,
    }

    local kodoc = {}
    dev.kodoc = kodoc
    local function fail(kind, msg) return { ok = false, kind = kind, error = msg } end
    local function find(book, key)
        for _, item in ipairs(book.items) do
            if Kodoc.key(item) == key then return item end
        end
    end
    function kodoc.is_open(ui, file)
        return ui ~= nil and file ~= nil and dev.open_file == file
    end
    function kodoc.read(ui, file)
        local book = dev.books[file]
        if book.unreadable then
            return fail("unreadable", "the sidecar does not load")
        end
        local open = kodoc.is_open(ui, file)
        if not book.known and not open then
            return { ok = true, open = false, known = false, linked = false, highlights = {}, finished = false }
        end
        local list = {}
        for _, item in ipairs(book.items) do
            list[#list + 1] = { key = Kodoc.key(item), readlater_id = item.readlater_id, context = item.readlater_context, text = item.text, note = item.note,
                pos0 = item.pos0, pos1 = item.pos1 }
        end
        return { ok = true, open = open, known = true, linked = book.linked, highlights = list,
            page = book.page, pages = book.pages, finished = book.finished, last_read = book.last_read }
    end
    local function write_fails(file)
        local f = dev.write_fails
        return f and (f == true or f == file)
    end
    function kodoc.link(ui, file, key, readlater_id)
        local book = dev.books[file]
        if write_fails(file) then return fail("write", "the sidecar could not be written") end
        local item = find(book, key)
        if not item then return fail("not_found", "no highlight " .. key) end
        item.readlater_id = readlater_id
        book.linked = true
        return { ok = true }
    end
    function kodoc.set_note(ui, file, key, note)
        local book = dev.books[file]
        if write_fails(file) then return fail("write", "the sidecar could not be written") end
        local item = find(book, key)
        if not item then return fail("not_found", "no highlight " .. key) end
        local value = (note ~= "" and note) or nil
        if item.note == value then return { ok = true, changed = false } end
        item.note = value
        return { ok = true, changed = true }
    end
    function kodoc.add(ui, file, h)
        if not kodoc.is_open(ui, file) then return fail("not_open", "the book is not open") end
        local book = dev.books[file]
        for _, item in ipairs(book.items) do
            if h.readlater_id ~= nil and item.readlater_id == h.readlater_id then
                local r = fail("exists", "already there")
                r.key = Kodoc.key(item)
                return r
            end
        end
        local item = dev:new_item(book, h.text, h.note, h.pos0, h.pos1)
        item.readlater_id, item.readlater_context = h.readlater_id, h.context
        book.linked = true
        return { ok = true, key = Kodoc.key(item) }
    end
    function kodoc.book(ui)
        local book = dev.open_file and dev.books[dev.open_file]
        if not book then return nil end
        local text = book.text
        return {
            find = function(pattern)
                local out, from = {}, 1
                while true do
                    local a, b = text:find(pattern, from, true)
                    if not a then break end
                    out[#out + 1] = { start = tostring(a), finish = tostring(b + 1),
                        before = text:sub(math.max(1, a - 80), a - 1), after = text:sub(b + 1, b + 80) }
                    from = a + 1
                end
                return out
            end,
            text = function(a, b) return text:sub(tonumber(a), tonumber(b) - 1) end,
            before = function(a, b) return tonumber(a) < tonumber(b) end,
        }
    end
    function kodoc.jump(ui, fraction)
        if not dev.open_file then return fail("not_open", "no book is open") end
        local book = dev.books[dev.open_file]
        local page = math.floor(fraction * book.pages + 0.01) + 1
        if page == book.page then
            return { ok = true, page = page, moved = false }
        end
        book.page = page
        dev.jumps[#dev.jumps + 1] = fraction
        return { ok = true, page = page, moved = true }
    end
    function kodoc.save(ui, file)
        dev.saves = dev.saves + 1
        return { ok = true }
    end
    function kodoc.remove_file(file, ui)
        if ui and kodoc.is_open(ui, file) then return fail("open", "the book is open") end
        local state = kodoc.read(nil, file)
        if not state.ok then return state end
        for _, h in ipairs(state.highlights) do
            if h.readlater_id == nil then return fail("unsynced", "a highlight is not in Obsidian yet") end
        end
        dev.files[file] = nil
        dev.books[file] = nil
        dev.removed[#dev.removed + 1] = file
        return { ok = true }
    end
    return dev
end

function FakeDevice:new_item(book, text, note, pos0, pos1)
    self.n = self.n + 1
    local item = { datetime = "2026-12-18 10:00:" .. string.format("%02d", self.n), pos0 = pos0 or ("p" .. self.n),
        pos1 = pos1 or ("q" .. self.n), text = text, note = note, drawer = "lighten" }
    book.items[#book.items + 1] = item
    book.known = true
    return item
end

-- The owner opens the book (KOReader makes its sidecar).
function FakeDevice:open(file)
    self.open_file = file
    self.books[file].known = true
end

function FakeDevice:close()
    self.open_file = nil
end

function FakeDevice:highlight(file, text, note, context)
    local item = self:new_item(self.books[file], text, note)
    item.readlater_context = context
    return item
end

-- The book's items that are linked, by the id they carry.
function FakeDevice:by_link(file)
    local out = {}
    for _, item in ipairs(self.books[file].items) do
        if item.readlater_id then out[item.readlater_id] = item end
    end
    return out
end

function FakeDevice:remove_item(file, item)
    local items = self.books[file].items
    for i, x in ipairs(items) do
        if x == item then table.remove(items, i) return end
    end
end

return FakeDevice
