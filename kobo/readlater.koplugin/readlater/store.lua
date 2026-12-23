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

KOReader makes one plugin instance for the file manager and another for
the reader. Both get this same module table: plugin modules are loaded
once through require (package.loaded is process wide; pluginloader.lua
runs main.lua once and makes each instance with plugin:new), so the
`opened` table below gives every caller the same store for a path, and
two copies never overwrite each other's changes.

The file operations come in as `fs` (Store.real_fs() inside KOReader), so
tests pass a fake that can fill the disk or break a rename.
]]

local Store = {}
Store.__index = Store

-- The format written; files of other versions are read all the same.
Store.VERSION = 1

-- The store of each path opened in this KOReader process.
local opened = {}

--[[
The file operations Store uses, on the real file system:
  mode(path)          "file", "directory" or nil
  read(path)          the whole file, or nil and an error
  write_open(path)    a file opened for writing (write, flush, close), or
                      nil and an error
  fsync(file)         the opened file's data goes to storage (optional)
  rename(from, to)    true, or nil and an error; replaces `to`
  remove(path)        true, or nil and an error
  mkdir(path)         true, or nil and an error
  sync_dir(path)      the folder's entries go to storage (optional)
]]
function Store.real_fs()
    local has_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not has_lfs then
        has_lfs, lfs = pcall(require, "lfs")
    end
    local has_util, util = pcall(require, "ffi/util")
    local fs = { rename = os.rename, remove = os.remove }
    function fs.mode(path)
        if has_lfs then
            return lfs.attributes(path, "mode")
        end
        local f = io.open(path, "rb")
        if not f then
            return nil
        end
        f:close()
        return "file"
    end
    function fs.read(path)
        local f, err = io.open(path, "rb")
        if not f then
            return nil, err
        end
        local data, rerr = f:read("*a")
        f:close()
        if not data then
            return nil, rerr or "cannot read " .. path
        end
        return data
    end
    function fs.write_open(path)
        return io.open(path, "wb")
    end
    function fs.mkdir(path)
        if not has_lfs then
            return nil, "cannot create folders without lfs"
        end
        return lfs.mkdir(path)
    end
    if has_util and type(util) == "table" then
        function fs.fsync(f)
            if util.fsyncOpenedFile then
                pcall(util.fsyncOpenedFile, f)
            end
        end
        function fs.sync_dir(path)
            if util.fsyncDirectory then
                pcall(util.fsyncDirectory, path)
            end
        end
    end
    return fs
end

local function folder_of(path)
    return path:match("^(.*)/[^/]*$")
end

-- The library in `path` as { doc } (the decoded file, records and links
-- tables present), "missing" when there is no file, or nil and why.
local function read_library(fs, codec, path)
    if not fs.mode(path) then
        return "missing"
    end
    local data, err = fs.read(path)
    if not data then
        return nil, "cannot read " .. path .. ": " .. tostring(err)
    end
    local doc, derr = codec.decode(data)
    if type(doc) ~= "table" then
        return nil, path .. " is damaged: " .. tostring(derr)
    end
    if doc.records ~= nil and type(doc.records) ~= "table"
        or doc.links ~= nil and type(doc.links) ~= "table" then
        return nil, path .. " is not a library"
    end
    for id, record in pairs(doc.records or {}) do
        if type(record) ~= "table" or type(id) ~= "string" then
            return nil, path .. " has a damaged record"
        end
    end
    doc.records = doc.records or {}
    doc.links = doc.links or {}
    return { doc = doc }
end

-- The library for `path`: the file, else its backup (see the top). Returns
-- the decoded document and where it came from ("file", "backup" or "new"),
-- or nil and why.
local function load(fs, codec, path)
    local main, err = read_library(fs, codec, path)
    if type(main) == "table" then
        return main.doc, "file"
    end
    local backup, berr = read_library(fs, codec, path .. ".bak")
    if type(backup) == "table" then
        return backup.doc, "backup"
    end
    if main == "missing" and backup == "missing" then
        return { version = Store.VERSION, records = {}, links = {} }, "new"
    end
    return nil, table.concat({
        err or (path .. " is missing"),
        berr or (path .. ".bak is missing"),
    }, "; ")
end

--[[
opts: path (the library file), fs (Store.real_fs() when not given), codec
(readlater.jsoncodec when not given). Returns the store, or nil and why
the library cannot be loaded (see the top). Opening a path again returns
the same store.
]]
function Store.open(opts)
    local path = opts.path
    if opened[path] then
        return opened[path]
    end
    local fs = opts.fs or Store.real_fs()
    local codec = opts.codec or require("readlater.jsoncodec")
    local doc, source = load(fs, codec, path)
    if not doc then
        return nil, source
    end
    local store = setmetatable({ path = path, fs = fs, codec = codec, doc = doc, source = source }, Store)
    opened[path] = store
    return store
end

-- The record of document `id`, or nil. The record itself: change it, then
-- put() it (or save()).
function Store:get(id)
    return self.doc.records[id]
end

-- Adds or replaces the record of record.id. Returns true, or nil and why.
function Store:put(record)
    if type(record) ~= "table" or type(record.id) ~= "string" or record.id == "" then
        return nil, "a record needs an id"
    end
    self.doc.records[record.id] = record
    return true
end

function Store:forget(id)
    self.doc.records[id] = nil
end

-- The record whose file is `path`, or nil.
function Store:by_file(path)
    for _, record in self:each() do
        if record.file == path then
            return record
        end
    end
    return nil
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
        while true do
            i = i + 1
            local id = ids[i]
            if id == nil then
                return nil
            end
            local record = self.doc.records[id]
            if record then
                return id, record
            end
        end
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
            return true
        end
    end
    return false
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
    if ok and fs.fsync then
        fs.fsync(f)
    end
    local closed, cerr = f:close()
    if ok and closed then
        local back = fs.read(tmp)
        if back == data then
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
    local dir = folder_of(path)
    if dir and dir ~= "" and not fs.mode(dir) and fs.mkdir then
        local ok, err = fs.mkdir(dir)
        if not ok and not fs.mode(dir) then
            return nil, "cannot create " .. dir .. ": " .. tostring(err)
        end
    end
    local doc = self.doc
    doc.version = Store.VERSION
    doc.records = self.codec.object(doc.records)
    doc.links = self.codec.array(doc.links)
    local encoded, data = pcall(self.codec.encode, doc)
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
    if fs.sync_dir then
        fs.sync_dir(dir or ".")
    end
    self.source = "file"
    return true
end

return Store
