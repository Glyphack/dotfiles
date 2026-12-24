--[[
The owner's choices, in KOReader's settings folder (readlater.lua):
  side             what the plugin syncs with (sides.lua)
  token            the access token (a secret: never shown, logged or put in a
                   report). With the computer it is the secret that computer
                   gave this device at pairing
  api_base         the address of the server: https, a host and maybe a port
  folder           where the EPUBs go; default a folder named after the side
                   under KOReader's home folder
  last_sync        no choice, but kept here: how the last whole sync went
                   (sync_ui.lua, SyncUI.remember)
  pin              the fingerprint of the certificate of the computer, kept
                   at pairing (pair.lua)
  sleep_sync       whether a sync runs when the device goes to sleep
  cafile           only the bench sets this, for its own certificate

Those of OF_A_SIDE are kept for each side apart, so changing sides back and
forth forgets nothing. get and set mean the chosen side unless one is given.
]]

local Server = require("readlater.server")
local Sides = require("readlater.sides")
local Text = require("readlater.text")

local Settings = {}
Settings.__index = Settings

local OF_A_SIDE = { token = true, api_base = true, folder = true, last_sync = true, pin = true }

local DEFAULTS = { side = Sides.LIST[1].id, token = "", sleep_sync = true, last_sync = {} }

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
    return setmetatable({ store = require("luasettings"):open(path), home = home }, Settings)
end

-- The chosen side (an entry of sides.lua).
function Settings:side()
    return Sides[self:get("side")]
end

-- The name a setting is stored under.
function Settings:name(key, side)
    return OF_A_SIDE[key] and (side or self:side()).id .. "_" .. key or key
end

function Settings:get(key, side)
    local v = self.store:readSetting(self:name(key, side))
    if v == nil and key == "folder" then
        return self.home .. "/" .. (side or self:side()).folder
    elseif v == nil then
        return DEFAULTS[key]
    end
    return v
end

-- Stores a setting; nil goes back to the default. False when the value cannot
-- be right; then nothing changes.
function Settings:set(key, value, side)
    if value ~= nil and CHECKS[key] then
        value = CHECKS[key](value)
        if not value then
            return false
        end
    end
    self.store:saveSetting(self:name(key, side), value)
    self.store:flush()
    return true
end

-- True when the plugin can ask the chosen side for something: its token is
-- set, and its address, and for a paired side the certificate.
function Settings:has_token()
    return self:get("token") ~= "" and self:get("api_base") ~= nil
        and (not self:side().paired or self:get("pin") ~= nil)
end

-- An address as the owner types it: https may be left out. Only for what
-- can be a name on the internet, so that a token typed in the wrong place is
-- not taken for one, shown in the menu and looked up.
function Settings.address(text)
    text = Text.trim(text)
    return text:match("^[%w%-]+%.[%w%-%.]+:?%d*/?$") and "https://" .. text or text
end

--[[
Reads the address of the server (the first line that is not blank) and the
access token (the next one) for `side` from the text file the owner put at
`path` over USB, stores them and removes the file: typing a long token on an
e-ink keyboard is error prone. Returns true when they were taken (and, when
the file could not be removed, a second value saying so), or false and why
not; then the file is left alone. The token is never in a returned text.
]]
function Settings:take_token_file(path, fs, side)
    local lines = {}
    for line in (fs.read(path) or ""):gsub("^\239\187\191", ""):gmatch("[^\r\n]*%S[^\r\n]*") do
        lines[#lines + 1] = Text.trim(line)
    end
    if not CHECKS.api_base(lines[1]) then
        return false, "its first line is not an https address"
    elseif not CHECKS.token(lines[2]) then
        return false, "its second line is not an access token"
    end
    self:set("api_base", lines[1], side)
    self:set("token", lines[2], side)
    if not fs.remove(path) then
        return true, "the token was taken, but the file could not be deleted"
    end
    return true
end

return Settings
