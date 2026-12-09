-- LocalToken: the secret in <data-dir>/local-token that every request to
-- the hub's local port carries. It is read from the file each time it is
-- used, so a new token made with kobodraw-hub token -new is picked up.

local import = ...
local Util = import("util")

local LocalToken = {}
LocalToken.__index = LocalToken

local FILE_NAME = "local-token"

-- The hub's own default data folder.
function LocalToken.defaultDir()
    return os.getenv("HOME") .. "/Library/Application Support/kobo-draw"
end

-- dataDir is the hub's data folder; nil means the hub's default.
function LocalToken.new(dataDir)
    return setmetatable({ dataDir = dataDir or LocalToken.defaultDir() }, LocalToken)
end

-- Points at the data folder the hub was started with; nil means the default.
function LocalToken:setDir(dataDir)
    self.dataDir = dataDir or LocalToken.defaultDir()
end

function LocalToken:path()
    return self.dataDir .. "/" .. FILE_NAME
end

-- The token with surrounding white space trimmed, or nil and the reason it
-- cannot be read.
function LocalToken:read()
    local path = self:path()
    local file, err = io.open(path, "r")
    if not file then return nil, "cannot read the local token: " .. tostring(err) end
    local text = file:read("a") or ""
    file:close()
    local token = text:match("^%s*(.-)%s*$")
    if token == "" then return nil, "the local token file " .. path .. " is empty" end
    return token
end

-- Request headers with the token as a bearer credential, plus the entries
-- of extra. Returns nil and the reason when the token cannot be read.
function LocalToken:headers(extra)
    local token, err = self:read()
    if not token then return nil, err end
    return Util.merged(extra or {}, { Authorization = "Bearer " .. token })
end

return LocalToken
