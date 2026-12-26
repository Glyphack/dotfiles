-- The records hold the only link between the highlights in KOReader and in Obsidian, so a
-- file that does not load is never taken for an empty library.

local DataStorage = require("datastorage")
local ffiutil = require("ffi/util")
local json = require("rapidjson")
local lfs = require("libs/libkoreader-lfs")

local Library = {}

local Settings = {}
Settings.__index = Settings

-- From an earlier version.
local STORED = { folder = "api_folder", last_sync = "api_last_sync" }

local settings
function Library.settings()
    settings = settings or setmetatable({
        file = require("luasettings"):open(DataStorage:getSettingsDir() .. "/readlater.lua"),
        defaults = { computers = {}, last_sync = {}, folder = Library.home() .. "/Read later API" },
    }, Settings)
    return settings
end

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

function Settings:replace_computer(pin, first)
    local computers = { first }
    for _, computer in ipairs(self:get("computers")) do
        if computer.pin ~= pin then
            computers[#computers + 1] = computer
        end
    end
    self:set("computers", computers)
end

local Store = {}
Store.__index = Store

function Library.path(name)
    return DataStorage:getDataDir() .. "/readlater/" .. name
end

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

-- The file browser and the reader each have an instance of the plugin, and must not write
-- over each other.
local opened = {}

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

function Store:get(id)
    return self.doc.records[id]
end

function Store:put(record)
    self.doc.records[record.id] = record
end

function Store:forget(id)
    self.doc.records[id] = nil
end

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

function Library.set_edit(record, key, value)
    local edits = record.edits or {}
    edits[key] = value
    record.edits = next(edits) and edits or nil
end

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
