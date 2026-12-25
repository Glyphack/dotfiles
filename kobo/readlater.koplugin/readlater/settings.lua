--[[
The owner's choices, in KOReader's settings folder (readlater.lua):
  computers        the paired computers (pair.lua), the one that answered last
                   first: { name, pin, secret, base }. pin is the fingerprint of
                   its certificate, secret what it gave this device (never shown,
                   logged or put in a report), base where it was last
  folder           where the EPUBs go
  last_sync        no choice, but kept here: how the last whole sync went
                   (sync_ui.lua, SyncUI.sync)
]]

local Settings = {}
Settings.__index = Settings

-- The names of settings in the file that are not the ones used here.
local STORED = { folder = "api_folder", last_sync = "api_last_sync" }

-- `home` is KOReader's home folder.
function Settings.open(home)
    local path = require("datastorage"):getSettingsDir() .. "/readlater.lua"
    return setmetatable({
        store = require("luasettings"):open(path),
        defaults = { computers = {}, last_sync = {}, folder = home .. "/Read later API" },
    }, Settings)
end

function Settings:get(key)
    local v = self.store:readSetting(STORED[key] or key)
    if v == nil then
        return self.defaults[key]
    end
    return v
end

function Settings:set(key, value)
    self.store:saveSetting(STORED[key] or key, value)
    self.store:flush()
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

return Settings
