--[[
The owner's choices, in KOReader's settings folder (readlater.lua):
  token            the access token (a secret: never shown, logged or put in a
                   report)
  api_base         the address of the API: https, a host and maybe a port
  folder           where the EPUBs go
  last_sync        no choice, but kept here: how the last whole sync went
                   (sync_ui.lua, SyncUI.remember)
  sleep_sync       whether a sync runs when the device goes to sleep
]]

local Server = require("readlater.server")
local Text = require("readlater.text")

local Settings = {}
Settings.__index = Settings

-- The names of settings in the file that are not the ones used here.
local STORED = { token = "api_token", api_base = "api_api_base", folder = "api_folder", last_sync = "api_last_sync" }

-- What the owner types or puts in a file: the value to keep, or nil when it
-- cannot be right.
local CHECKS = {
    token = function(v)
        v = Text.trim(v)
        return v ~= "" and #v <= 200 and not v:find("[^\33-\126]") and not v:find("://", 1, true) and v or nil
    end,
    api_base = function(v)
        return Server.is_base(v) and v:gsub("/$", "") or nil
    end,
}

-- `home` is KOReader's home folder.
function Settings.open(home)
    local path = require("datastorage"):getSettingsDir() .. "/readlater.lua"
    return setmetatable({
        store = require("luasettings"):open(path),
        defaults = { token = "", sleep_sync = true, last_sync = {}, folder = home .. "/Read later API" },
    }, Settings)
end

function Settings:get(key)
    local v = self.store:readSetting(STORED[key] or key)
    if v == nil then
        return self.defaults[key]
    end
    return v
end

-- Stores a setting; nil goes back to the default. False when the value cannot
-- be right; then nothing changes.
function Settings:set(key, value)
    if value ~= nil and CHECKS[key] then
        value = CHECKS[key](value)
        if not value then
            return false
        end
    end
    self.store:saveSetting(STORED[key] or key, value)
    self.store:flush()
    return true
end

-- True when the plugin can ask the API for something.
function Settings:has_token()
    return self:get("token") ~= "" and self:get("api_base") ~= nil
end

-- An address as the owner types it: https may be left out. Only for what
-- can be a name on the internet, so that a token typed in the wrong place is
-- not taken for one, shown in the menu and looked up.
function Settings.address(text)
    text = Text.trim(text)
    return text:match("^[%w%-]+%.[%w%-%.]+:?%d*/?$") and "https://" .. text or text
end

--[[
Reads the address of the API (the first line that is not blank) and the
access token (the next one) from the text file the owner put at `path` over
USB, stores them and removes the file: typing a long token on an e-ink
keyboard is error prone. Returns true when they were taken (and, when the file
could not be removed, a second value saying so), or false and why not; then
the file is left alone. The token is never in a returned text.
]]
function Settings:take_token_file(path, fs)
    local lines = {}
    for line in (fs.read(path) or ""):gsub("^\239\187\191", ""):gmatch("[^\r\n]*%S[^\r\n]*") do
        lines[#lines + 1] = Text.trim(line)
    end
    if not CHECKS.api_base(lines[1]) then
        return false, "its first line is not an https address"
    elseif not CHECKS.token(lines[2]) then
        return false, "its second line is not an access token"
    end
    self:set("api_base", lines[1])
    self:set("token", lines[2])
    if not fs.remove(path) then
        return true, "the token was taken, but the file could not be deleted"
    end
    return true
end

return Settings
