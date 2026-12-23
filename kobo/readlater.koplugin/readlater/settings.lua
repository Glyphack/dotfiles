--[[
The owner's choices, in KOReader's settings folder (readlater.lua), with one
table of defaults and one check per setting:
  side             what the plugin syncs with (sides.lua)
  token            the access token (a secret: never shown in full, logged
                   or put in a report). With the computer it is the secret
                   that computer gave this device at pairing
  api_base         the address of the server: https, a host and maybe a port
  folder           where the EPUBs go; default a folder named after the side
                   under KOReader's home folder
  last_sync        no choice, but kept here: how the last whole sync went
                   (sync_ui.lua, SyncUI.remember)
  pin              the fingerprint of the certificate of the computer, kept
                   at pairing (pair.lua)
  sleep_sync       whether a sync runs when the device goes to sleep
  cafile           only the bench sets this, for its own certificate

Those of Settings.OF_A_SIDE are kept for each side apart, so changing sides
back and forth forgets nothing. get and set mean the chosen side unless one
is given.

Settings:get reads a stored value its check refuses (edited by hand, or
written by another version) as not set, and leaves it in the file.

The LuaSettings object comes in as an argument, so tests pass a fake.
Settings:take_token_file reads the address and the token from a text file the
owner put on the device over USB, because typing a long token on an e-ink
keyboard is error prone.
]]

local Server = require("readlater.server")
local Sides = require("readlater.sides")
local Tls = require("readlater.tls")

local Settings = {}
Settings.__index = Settings

-- The settings each side has for itself.
Settings.OF_A_SIDE = { token = true, api_base = true, folder = true, last_sync = true, pin = true }

-- Defaults; the folder differs by side (Settings.new).
Settings.DEFAULTS = {
    side = Sides.LIST[1].id,
    token = "",
    sleep_sync = true,
    last_sync = {},
    cafile = nil,
}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- One check per setting: the value to keep (trimmed, copied), or nil and
-- why it is refused.
Settings.CHECKS = {
    side = function(v)
        if type(v) ~= "string" or not Sides[v] or Sides[v].id ~= v then
            return nil, "nothing the plugin can sync with"
        end
        return v
    end,
    token = function(v)
        if type(v) ~= "string" then
            return nil, "the token is not text"
        end
        v = trim(v)
        if v == "" or #v > 200 or v:find("[^\33-\126]") or v:find("://", 1, true) then
            return nil, "that is not an access token"
        end
        return v
    end,
    folder = function(v)
        if type(v) ~= "string" or v:sub(1, 1) ~= "/" or v:find("%c") then
            return nil, "the folder must be a full path"
        end
        v = v:gsub("(.)/+$", "%1")
        return v
    end,
    sleep_sync = function(v)
        if type(v) ~= "boolean" then
            return nil, "not on or off"
        end
        return v
    end,
    last_sync = function(v)
        if type(v) ~= "table" then
            return nil, "not a record of a sync"
        end
        return v
    end,
    api_base = function(v)
        local host, why = Server.parse_base(v)
        if not host then
            return nil, why
        end
        return (v:gsub("/$", ""))
    end,
    pin = function(v)
        local pin = Tls.normalize_fingerprint(v)
        if pin ~= v then
            return nil, "not the fingerprint of a certificate"
        end
        return pin
    end,
    cafile = function(v)
        if type(v) ~= "string" or v:sub(1, 1) ~= "/" then
            return nil, "the certificate file must be a full path"
        end
        return v
    end,
}

local function copy(v)
    if type(v) ~= "table" then
        return v
    end
    local t = {}
    for k, x in pairs(v) do
        t[k] = copy(x)
    end
    return t
end

-- `store` is any object with readSetting, saveSetting, delSetting and
-- flush (LuaSettings); `home` is KOReader's home folder.
function Settings.new(store, home)
    return setmetatable({ store = store, home = type(home) == "string" and home:gsub("/+$", "") or "" }, Settings)
end

-- Opens the plugin's settings file inside KOReader.
function Settings.open(home)
    local DataStorage = require("datastorage")
    local LuaSettings = require("luasettings")
    return Settings.new(LuaSettings:open(DataStorage:getSettingsDir() .. "/readlater.lua"), home)
end

-- The chosen side (an entry of sides.lua).
function Settings:side()
    return Sides[Settings.get(self, "side")]
end

-- The name a setting is stored under.
function Settings:name(key, side)
    return Settings.OF_A_SIDE[key] and (side or self:side()).id .. "_" .. key or key
end

-- The value of a setting (a copy for tables), its default while it is not
-- set or its stored value is refused by its check.
function Settings:get(key, side)
    local check = assert(Settings.CHECKS[key], "unknown setting")
    local v = self.store:readSetting(self:name(key, side))
    if v ~= nil then
        v = check(v)
    end
    if v == nil then
        v = Settings.DEFAULTS[key]
    end
    if v == nil and key == "folder" then
        v = self.home ~= "" and self.home .. "/" .. (side or self:side()).folder or nil
    end
    return copy(v)
end

-- Stores a setting; nil goes back to the default. Returns true, or nil and
-- why the value is refused (then nothing changes).
function Settings:set(key, value, side)
    local check = assert(Settings.CHECKS[key], "unknown setting")
    local name = self:name(key, side)
    if value == nil then
        self.store:delSetting(name)
    else
        local v, why = check(value)
        if v == nil then
            return nil, why
        end
        self.store:saveSetting(name, v)
    end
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
    text = trim(text)
    return text:match("^[%w%-]+%.[%w%-%.]+:?%d*/?$") and "https://" .. text or text
end

--[[
Reads the address of the server (the first line that is not blank) and the
access token (the next one) for `side` from the text file at `path`, stores
them and removes the file. A byte order mark is ignored. fs has mode, read and
remove. Returns true when they were taken (and, when the file could not be
removed, a second value saying so), or false and why not; then the file is
left alone. The token is never in a returned text.
]]
function Settings:take_token_file(path, fs, side)
    local data = fs.read(path)
    if not data then
        return false, "the token file cannot be read"
    end
    local lines = {}
    for l in data:gsub("^\239\187\191", ""):gmatch("[^\r\n]+") do
        if l:find("%S") then
            lines[#lines + 1] = trim(l)
        end
    end
    if #lines == 0 then
        return false, "the token file is empty"
    elseif not Settings.CHECKS.api_base(lines[1]) then
        return false, "its first line is not an https address"
    elseif not (lines[2] and Settings.CHECKS.token(lines[2])) then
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
