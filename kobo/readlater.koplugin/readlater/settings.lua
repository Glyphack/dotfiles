--[[
The owner's choices, in KOReader's settings folder (readlater.lua):
  address, secret, pin  from pairing (pair.lua): where the computer is, the
                   secret it gave this device (never shown, logged or put in a
                   report) and the fingerprint of its certificate
  folder           where the EPUBs go
  last_sync        no choice, but kept here: how the last whole sync went
                   (sync_ui.lua, SyncUI.remember)
  sleep_sync       whether a sync runs when the device goes to sleep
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
        defaults = { sleep_sync = true, last_sync = {}, folder = home .. "/Read later API" },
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

-- True when the plugin can ask the computer for something.
function Settings:is_paired()
    return self:get("secret") ~= nil
end

return Settings
