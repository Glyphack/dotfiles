--[[
The library: one record per article and the links that wait to be saved to
Obsidian, in one JSON file, <KOReader data dir>/readlater/<side>.json (sides.lua).
A record of an article:

  id               its address
  file             the path of the EPUB; nil when it is not on the device
  title, author    as Obsidian has them
  note             the note on the article, as last agreed with Obsidian
  progress         the reading position (0..1) both sides last agreed on
  remote_progress  a position from Obsidian the device has not jumped to yet
  edits            made on the device, not sent yet: { note, location =
                   "archive" or "later" }
  moved            where the device moved it, while Obsidian still lists it
  highlights       { [id] = { text, context, note, state, reason } }: state
                   is placed, pending (waits for the book to be opened) or
                   unplaced (reason: Placement.find's kind)
  rejected         { [Kodoc.key] = { text, reason } }: highlights the server
                   refused. They are not sent again, and keep the file
  removed          the owner deleted the file: it is not downloaded again
  skipped          it had no text; how many bytes of HTML it had then
  missing_since    when it was first missing from an Inbox answer that is
                   not trusted

books.lua keeps the record of the owner's own books in a Store too.

The records hold the only link between the owner's KOReader highlights and
those in Obsidian, so losing them would make the next sync send everything
again or forget what was deleted. Hence:
- save() writes the whole file to <file>.tmp, checks every write, flush
  and close (a full disk may only show at the flush or the close), syncs
  it to storage, reads it back, then renames the old file to <file>.bak
  and the new one into place, and syncs the folder. A crash or a power
  loss leaves the old file, the new one, or the old one as the backup.
- Loading: no file and no backup is an empty library. A file that exists
  but cannot be read or parsed is NOT an empty library: the backup is
  loaded instead, and when that fails too open() returns the error, so the
  plugin refuses to sync rather than forgetting every link.
- A record keeps fields this version does not know, and the file keeps top
  level fields it does not know: a newer version may have written them.

KOReader makes one plugin instance for the file browser and another for the
reader. The `opened` table below gives both the same store for a path, so two
copies never overwrite each other's changes.
]]

local codec = require("readlater.jsoncodec")

local Store = {}
Store.__index = Store

-- The store of each path opened in this KOReader process.
local opened = {}

-- The file operations of the store: mode and read (nil and an error when it
-- cannot), write_open, fsync(file), rename, remove, mkdir and sync_dir.
function Store.real_fs()
    local lfs = require("libs/libkoreader-lfs")
    local ffiutil = require("ffi/util")
    return {
        rename = os.rename,
        remove = os.remove,
        mkdir = lfs.mkdir,
        fsync = ffiutil.fsyncOpenedFile,
        sync_dir = ffiutil.fsyncDirectory,
        mode = function(path) return lfs.attributes(path, "mode") end,
        read = function(path)
            local f, err = io.open(path, "rb")
            if not f then
                return nil, err
            end
            local data, read_err = f:read("*a")
            f:close()
            return data, read_err
        end,
        write_open = function(path) return io.open(path, "wb") end,
    }
end

-- The library in `path`, "missing" when there is no file, or nil and why.
local function read_library(fs, path)
    if not fs.mode(path) then
        return "missing"
    end
    local data, err = fs.read(path)
    local doc
    if data then
        doc, err = codec.decode(data)
    end
    if type(doc) ~= "table" or type(doc.records) ~= "table" or type(doc.links) ~= "table" then
        return nil, path .. " is damaged: " .. tostring(err)
    end
    return doc
end

-- The store in the file `path`, or nil and why the library cannot be loaded
-- (see the top). fs: Store.real_fs() when not given.
function Store.open(path, fs)
    if opened[path] then
        return opened[path]
    end
    fs = fs or Store.real_fs()
    local source = "file"
    local doc, err = read_library(fs, path)
    if type(doc) ~= "table" then
        source = "backup"
        local backup, backup_err = read_library(fs, path .. ".bak")
        if backup == "missing" and doc == "missing" then
            backup = { records = {}, links = {} }
        elseif type(backup) ~= "table" then
            return nil, (err or path .. " is missing") .. "; " .. (backup_err or path .. ".bak is missing")
        end
        doc = backup
    end
    local store = setmetatable({ path = path, fs = fs, doc = doc, source = source }, Store)
    opened[path] = store
    return store
end

-- The record of document `id` itself, or nil: change it, then save().
function Store:get(id)
    return self.doc.records[id]
end

function Store:put(record)
    self.doc.records[record.id] = record
end

function Store:forget(id)
    self.doc.records[id] = nil
end

-- Iterates over (id, record) in the order of the ids. Records may be put
-- or forgotten while iterating.
function Store:each()
    local ids = {}
    for id in pairs(self.doc.records) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    local i = 0
    return function()
        local record
        repeat
            i = i + 1
            record = self.doc.records[ids[i]]
        until record or i > #ids
        return record and ids[i], record
    end
end

-- The links (URLs) the owner asked to save to Obsidian, oldest first, that
-- the next sync sends.
function Store:links()
    return self.doc.links
end

-- Adds a link to them. False when it already waits.
function Store:add_link(url)
    for _, waiting in ipairs(self.doc.links) do
        if waiting == url then
            return false
        end
    end
    table.insert(self.doc.links, url)
    return true
end

function Store:remove_link(url)
    for i, waiting in ipairs(self.doc.links) do
        if waiting == url then
            table.remove(self.doc.links, i)
            return
        end
    end
end

-- Writes `data` to `tmp` and checks it arrived whole. true, or nil and why;
-- on failure the temporary file is removed.
local function write_checked(fs, tmp, data)
    local f, err = fs.write_open(tmp)
    if not f then
        return nil, "cannot write " .. tmp .. ": " .. tostring(err)
    end
    local ok, werr = f:write(data)
    if ok then
        ok, werr = f:flush()
    end
    if ok then
        fs.fsync(f)
    end
    local closed, cerr = f:close()
    if ok and closed then
        if fs.read(tmp) == data then
            return true
        end
        werr = "the written file does not read back the same"
    end
    fs.remove(tmp)
    return nil, "cannot write " .. tmp .. ": " .. tostring(werr or cerr)
end

--[[
Writes the library (see the top). Returns true, or nil and why; on failure
the file on disk is the one before.
]]
function Store:save()
    local fs, path = self.fs, self.path
    local dir = path:match("^(.*)/")
    if not fs.mode(dir) then
        local ok, err = fs.mkdir(dir)
        if not ok then
            return nil, "cannot create " .. dir .. ": " .. tostring(err)
        end
    end
    local doc = self.doc
    doc.version = 1
    doc.records = codec.object(doc.records)
    doc.links = codec.array(doc.links)
    local encoded, data = pcall(codec.encode, doc)
    if not encoded then
        return nil, "cannot write the library: " .. tostring(data)
    end
    local tmp = path .. ".tmp"
    local ok, err = write_checked(fs, tmp, data)
    if not ok then
        return nil, err
    end
    -- The file there now becomes the backup, unless it did not load (the
    -- library came from the backup): then the backup is the better copy
    -- and the damaged file is replaced.
    if self.source == "file" and fs.mode(path) then
        local moved, merr = fs.rename(path, path .. ".bak")
        if not moved then
            fs.remove(tmp)
            return nil, "cannot keep the backup: " .. tostring(merr)
        end
    end
    local renamed, rerr = fs.rename(tmp, path)
    if not renamed then
        if self.source == "file" then
            fs.rename(path .. ".bak", path)
        end
        fs.remove(tmp)
        return nil, "cannot replace " .. path .. ": " .. tostring(rerr)
    end
    fs.sync_dir(dir)
    self.source = "file"
    return true
end

return Store
