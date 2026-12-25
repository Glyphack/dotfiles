--[[
What the plugin keeps on the device:
  settings/readlater.lua     the settings, in KOReader's own format
  readlater/api.json         the articles, and the links that wait to be saved
  readlater/api-books.json   what was sent from the owner's own books (sync.lua)

A record of an article:
  id               its address
  file             the path of the EPUB; nil when it is not on the device
  title, author    as Obsidian has them
  note             the note on the article, as last agreed with Obsidian
  progress         the reading position (0 to 1) both sides last agreed on
  remote_progress  a position from Obsidian the device has not jumped to yet
  edits            made on the device, not sent yet: { note, location =
                   "archive" or "later" }
  moved            where the device moved it, while its file is still here
  highlights       { [id] = { text, context, note, state, reason } }: state
                   is placed, pending (waits for the book to be opened) or
                   unplaced (reason: why Highlights.find did not find it)
  removed          the owner deleted the file: it is not downloaded again

The records hold the only link between the highlights in KOReader and those in
Obsidian. Without them everything is sent again and what was deleted comes back.
So a file that does not load is never taken for an empty library.
]]

local DataStorage = require("datastorage")
local ffiutil = require("ffi/util")
local json = require("rapidjson")
local lfs = require("libs/libkoreader-lfs")

local Library = {}

-- Settings.

--[[
  computers  the paired computers, the one that answered last first: { name,
             pin, secret, base }. pin is the fingerprint of its certificate,
             secret what it gave this device (never shown or logged), base
             where it was last
  folder     where the EPUBs go
  last_sync  how the last whole sync went: { tried, finished, text }
]]
local Settings = {}
Settings.__index = Settings

-- The names in the file that are not the ones used here.
local STORED = { folder = "api_folder", last_sync = "api_last_sync" }

local settings
-- The settings, the same table each time.
function Library.settings()
    settings = settings or setmetatable({
        file = require("luasettings"):open(DataStorage:getSettingsDir() .. "/readlater.lua"),
        defaults = { computers = {}, last_sync = {}, folder = Library.home() .. "/Read later API" },
    }, Settings)
    return settings
end

-- The top folder of the device's storage.
function Library.home()
    return ((require("device").home_dir or DataStorage:getDataDir()):gsub("/+$", ""))
end

function Settings:get(key)
    return self.file:readSetting(STORED[key] or key) or self.defaults[key]
end

function Settings:set(key, value)
    self.file:saveSetting(STORED[key] or key, value)
    self.file:flush()
end

function Settings:is_paired()
    return #self:get("computers") > 0
end

-- Takes the computer with this pin out of the list, and puts `first`, one that
-- was just paired or found, at its start.
function Settings:replace_computer(pin, first)
    local computers = { first }
    for _, computer in ipairs(self:get("computers")) do
        if computer.pin ~= pin then
            computers[#computers + 1] = computer
        end
    end
    self:set("computers", computers)
end

-- The records.

local Store = {}
Store.__index = Store

-- Path of the plugin's data on the device.
function Library.path(name)
    return DataStorage:getDataDir() .. "/readlater/" .. name
end

-- What is in `path`: false when there is no file, or nil and why it cannot be
-- read.
local function load(path)
    local file = io.open(path, "rb")
    if not file then
        return false
    end
    local doc, err = json.decode(file:read("*a") or "")
    file:close()
    if type(doc) ~= "table" or not (doc.records and doc.links) then
        return nil, path .. " is damaged: " .. tostring(err)
    end
    return doc
end

-- The file browser and the reader each have an instance of the plugin. They
-- share one store for a file, so that neither writes over the other's changes.
local opened = {}

-- The records in the file `name`, or nil and why they cannot be read. The
-- backup is used when the file is missing or damaged.
function Library.open(name)
    if opened[name] then
        return opened[name]
    end
    local path = Library.path(name)
    local doc, err = load(path)
    local from_backup = not doc
    if from_backup then
        local backup, backup_err = load(path .. ".bak")
        if not backup and (err or backup_err) then
            return nil, err or backup_err
        end
        doc = backup or { records = {}, links = {} }
    end
    opened[name] = setmetatable({ path = path, doc = doc, from_backup = from_backup }, Store)
    return opened[name]
end

-- The record itself, or nil: change it, then save().
function Store:get(id)
    return self.doc.records[id]
end

function Store:put(record)
    self.doc.records[record.id] = record
end

function Store:forget(id)
    self.doc.records[id] = nil
end

-- Iterates over (id, record) in the order of the ids. The record at hand may be
-- forgotten.
function Store:each()
    local ids = {}
    for id in pairs(self.doc.records) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    local i = 0
    return function()
        i = i + 1
        return ids[i], self.doc.records[ids[i]]
    end
end

-- The links (URLs) to save to Obsidian that were not sent yet, oldest first.
function Store:links()
    return self.doc.links
end

function Store:remove_link(url)
    for i, waiting in ipairs(self.doc.links) do
        if waiting == url then
            table.remove(self.doc.links, i)
            return
        end
    end
end

-- Keeps what the owner chose for an article until it is sent; nil takes it back.
function Library.set_edit(record, key, value)
    local edits = record.edits or {}
    edits[key] = value
    record.edits = next(edits) and edits or nil
end

-- Writes the records to a new file that then takes the place of the old one,
-- which becomes the backup. Returns true, or nil and why; then the old records
-- are still there, in one of the two.
function Store:save()
    local path, tmp = self.path, self.path .. ".tmp"
    lfs.mkdir(path:match("^(.*)/"))
    self.doc.version = 1
    self.doc.records = json.object(self.doc.records)
    self.doc.links = json.array(self.doc.links)
    local file, err = io.open(tmp, "wb")
    if not file then
        return nil, err
    end
    -- A full disk may only show at the flush.
    local ok
    ok, err = file:write(json.encode(self.doc))
    if ok then
        ok, err = file:flush()
    end
    ffiutil.fsyncOpenedFile(file)
    file:close()
    if not ok then
        os.remove(tmp)
        return nil, err
    end
    -- A file that did not load is no backup.
    if not self.from_backup then
        os.rename(path, path .. ".bak")
    end
    ok, err = os.rename(tmp, path)
    if not ok then
        return nil, err
    end
    ffiutil.fsyncDirectory(path)
    self.from_backup = false
    return true
end

return Library
