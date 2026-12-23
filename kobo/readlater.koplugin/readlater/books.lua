--[[
The highlights and notes in the owner's own books: every book KOReader knows
of that is not in a folder this plugin syncs. They only go one way, to
Obsidian. This module finds the ones that are new or have another note
since they were last sent, and keeps the record of what was sent. The
engine sends them (sync.lua, send_books).

The record is a Store (store.lua), one entry per file name, because the file
name is how Obsidian finds the book's note again; a book moved to another
folder is still the same book:

  id      the file name
  sent    { [key] = { note, context } }: what the server took. key names a
          highlight by when it was made and its text. context stays as it
          was first sent, also when a better one is known later: with
          another one it would be a second entry in Obsidian
  files   { [path] = when its sidecar was written }: a closed book whose
          sidecar is still from then has nothing new and is not read

A highlight that is gone from the device stays in the record and in
Obsidian. Text that was changed counts as a new highlight.
]]

local Server = require("readlater.server")

local Books = {}
Books.__index = Books

-- opts: store, and skip(path), true for a file that is no book of the
-- owner's (path as KOReader's history has it).
function Books.new(opts)
    return setmetatable({ store = opts.store, skip = opts.skip, read = {}, dirty = false }, Books)
end

local function name_of(path)
    return path:match("[^/]*$")
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function key_of(h)
    return Server.hash(tostring(h.datetime) .. "\0" .. h.text)
end

-- What is new in one book, added to `out`. state is what Kodoc.read gave.
local function compare(out, path, state, record)
    local name = name_of(path)
    for _, h in ipairs(state.highlights) do
        local key = key_of(h)
        local old = record and record.sent[key]
        local note = h.note or ""
        if not old or trim(old.note) ~= trim(note) then
            local context = old and (old.context or "") or h.context or ""
            out[#out + 1] = {
                name = name, key = key,
                body = {
                    title = state.title or name:gsub("%.[^.]*$", ""), author = state.author or "", file = name,
                    text = h.text, context = context, note = note, was = old and old.note or "",
                },
            }
        end
    end
end

--[[
The changes to send: a list of { name, key, body }, body being what a
book_highlight message says; and the books that could not be read, as
{ title, text }, each named once. `kodoc` is the Kodoc module, ui the open
reader or nil.
]]
function Books:changes(kodoc, ui)
    local out, problems, seen = {}, {}, {}
    self.read = {}
    local open = ui and ui.document and ui.document.file
    if open then
        open = kodoc.real_path(open)
        seen[open] = true
        if not self.skip(open) then
            kodoc.note_contexts(ui)
            local state = kodoc.read(ui, ui.document.file)
            if state.ok then
                compare(out, open, state, self.store:get(name_of(open)))
            end
        end
    end
    for _, path in ipairs(kodoc.history()) do
        if not seen[path] and not self.skip(path) then
            seen[path] = true
            local record = self.store:get(name_of(path))
            local written = kodoc.sidecar_time(path)
            if written and not (record and record.files[path] == written) then
                self.read[path] = written
                local state = kodoc.read(nil, path)
                if state.ok then
                    compare(out, path, state, record)
                else
                    problems[#problems + 1] = { title = name_of(path),
                        text = "Its highlights could not be read, so they were not sent (" .. tostring(state.kind) .. ")" }
                end
            end
        end
    end
    return out, problems
end

function Books:record(name)
    local record = self.store:get(name)
    if not record then
        record = { id = name, sent = {}, files = {} }
        self.store:put(record)
    end
    return record
end

-- The server took this change.
function Books:sent(change)
    local body = change.body
    self:record(change.name).sent[change.key] = {
        note = body.note ~= "" and body.note or nil,
        context = body.context ~= "" and body.context or nil,
    }
    self.dirty = true
end

-- Writes the record, when it changed. all: everything changes() found was
-- taken, so the books it read need no look until their sidecar changes.
function Books:save(all)
    if all then
        for path, written in pairs(self.read) do
            self:record(name_of(path)).files[path] = written
            self.dirty = true
        end
        self.read = {}
    end
    if not self.dirty then
        return true
    end
    local ok, err = self.store:save()
    self.dirty = not ok
    return ok, err
end

return Books
