local Archiver = require("ffi/archiver")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local http = require("socket.http")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local util = require("util")
local T = ffiUtil.template
local _ = require("gettext")

local Update = {}

-- Filled by .github/workflows/koreader.yml.
local DOWNLOADS = "https://github.com/Glyphack/dotfiles/releases/download/koreader/"

-- LuaSec does not look at names.
function Update.is_for(cert, host)
    local wildcard = host:gsub("^[^.]+", "*")
    for __, name in ipairs((cert:extensions()["2.5.29.17"] or {}).dNSName or {}) do
        name = name:lower()
        if name == host:lower() or name == wildcard:lower() then
            return true
        end
    end
end

-- KOReader's own HTTPS takes any certificate, and this downloads code.
local function checked_tls()
    local connection = https.tcp{ verify = "peer", cafile = "data/ca-bundle.crt" }()
    local connect = connection.connect
    function connection:connect(host, port)
        connect(self, host, port)
        if Update.is_for(self:getpeercertificate(), host) then
            return 1
        end
        return nil, "the certificate is for another site"
    end
    return connection
end

local function download(url)
    local parts = {}
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local ok, code, __, status = http.request{ url = url, sink = ltn12.sink.table(parts), create = checked_tls }
    socketutil:reset_timeout()
    if not ok or code ~= 200 then
        error(tostring(status or code), 0)
    end
    return table.concat(parts)
end

local function unpack_zip(zip, folder)
    local archive = Archiver.Reader:new()
    assert(archive:open(zip), archive.err)
    for entry in archive:iterate() do
        assert(archive:extractToPath(entry.path, folder .. "/" .. entry.path), archive.err)
    end
    assert(not archive.err, archive.err)
    archive:close()
end

local function install(path)
    local name = path:match("[^/]*$")
    local work = path .. ".update"
    local new, old = work .. "/" .. name, work .. "/old"
    ffiUtil.purgeDir(work)
    assert(util.makePath(work))
    -- GitHub gives the old zip for a minute or two after a push to an address it knows.
    assert(util.writeToFile(download(DOWNLOADS .. name .. ".zip?" .. os.time()), work .. "/zip"))
    unpack_zip(work .. "/zip", work)
    local version = assert(util.readFromFile(new .. "/version", "r")):gsub("%s+$", "")
    local is_new = version ~= (util.readFromFile(path .. "/version", "r") or ""):gsub("%s+$", "")
    if is_new then
        assert(os.rename(path, old))
        local ok, err = os.rename(new, path)
        if not ok then
            os.rename(old, path)
            error(err, 0)
        end
        -- When the plugin is a link, only the link goes, not the files it points to.
        os.remove(old)
    end
    ffiUtil.purgeDir(work)
    return version, is_new
end

local function run(plugin)
    local info = InfoMessage:new{ text = _("Updating the plugin…") }
    UIManager:show(info)
    UIManager:forceRePaint()
    local ok, version, is_new = pcall(install, plugin.path)
    UIManager:close(info)
    if ok and is_new then
        UIManager:askForRestart(T(_("Updated to %1. KOReader has to restart to use it."), version))
        return
    end
    UIManager:show(InfoMessage:new{
        text = ok and T(_("You have the newest version: %1"), version)
            or T(_("The plugin was not updated: %1"), version),
    })
end

function Update.menu_item(plugin)
    return {
        text = _("Update the plugin"),
        keep_menu_open = true,
        callback = function()
            NetworkMgr:runWhenConnected(function()
                run(plugin)
                NetworkMgr:afterWifiAction()
            end)
        end,
    }
end

return Update
