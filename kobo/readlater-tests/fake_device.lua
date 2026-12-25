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

-- As Kodoc.key.
local function key_of(item)
    return item.datetime .. "|" .. item.pos0 .. "|" .. item.pos1
end

local FakeDevice = {}
FakeDevice.__index = FakeDevice

local function plain(html)
    return (html or ""):gsub("<[^>]*>", " "):gsub("%s+", " ")
end

function FakeDevice.new()
    local dev = setmetatable({ files = {}, dirs = {}, books = {}, ui = { name = "ui" }, open_file = nil,
        saves = 0, removed = {}, built = {}, n = 0 }, FakeDevice)

    dev.epub = {
        build = function(article, path, progress)
            dev.built[#dev.built + 1] = article
            progress(1, 1)
            dev.files[path] = "epub " .. article.id
            dev.books[path] = { known = false, linked = false, items = {}, text = plain(article.html),
                page = 1, pages = 100, finished = false }
        end,
    }

    local kodoc = {}
    dev.kodoc = kodoc
    local function find(book, key)
        for _, item in ipairs(book.items) do
            if key_of(item) == key then return item end
        end
    end
    function kodoc.is_open(ui, file)
        return ui ~= nil and file ~= nil and dev.open_file == file
    end
    function kodoc.read(ui, file)
        local book = dev.books[file]
        if book.unreadable then error("the sidecar does not load") end
        local open = kodoc.is_open(ui, file)
        if not book.known and not open then
            return { open = false, linked = false, highlights = {} }
        end
        local list = {}
        for _, item in ipairs(book.items) do
            list[#list + 1] = { key = key_of(item), readlater_id = item.readlater_id, context = item.readlater_context, text = item.text, note = item.note,
                pos0 = item.pos0, pos1 = item.pos1 }
        end
        return { open = open, linked = book.linked, highlights = list, pages = book.pages, finished = book.finished,
            progress = book.finished and 1 or (book.page - 1) / book.pages, last_read = book.last_read or 1700000000 }
    end
    local function change(file, keys, fn)
        for _, key in ipairs(keys) do
            if dev.write_fails then error("the highlights could not be written") end
            fn(assert(find(dev.books[file], key)))
        end
    end
    function kodoc.link(_, file, keys, readlater_id)
        change(file, keys, function(item) item.readlater_id, dev.books[file].linked = readlater_id, true end)
    end
    function kodoc.set_note(_, file, keys, note)
        change(file, keys, function(item) item.note = note ~= "" and note or nil end)
    end
    function kodoc.add(_, id, entry, pos0, pos1, text)
        local book = assert(dev.books[dev.open_file])
        for _, item in ipairs(book.items) do
            if item.readlater_id == id then return end
        end
        local item = dev:new_item(book, text, entry.note ~= "" and entry.note or nil, pos0, pos1)
        item.readlater_id, item.readlater_context = id, entry.context
        book.linked = true
    end
    function kodoc.note_contexts() end
    function kodoc.history() return dev.history or {} end
    function kodoc.sidecar_time(file) return dev.books[file].written end
    function kodoc.page(progress, pages)
        return math.max(1, math.min(math.floor(progress * pages + 0.01) + 1, pages))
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
    function kodoc.jump(_, progress)
        local book = dev.books[dev.open_file]
        local page = kodoc.page(progress, book.pages)
        local moved = page ~= book.page
        book.page = page
        return moved
    end
    function kodoc.save() dev.saves = dev.saves + 1 end
    function kodoc.remove_file(file)
        assert(dev.open_file ~= file)
        dev.files[file], dev.books[file] = nil, nil
        dev.removed[#dev.removed + 1] = file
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
