-- The hub process and the ready announcement. The hub runs as its own
-- detached process, started through the shell with nohup, so it survives a
-- Hammerspoon quit or config reload. A reload starts nothing when a hub
-- from the same binary is already running.

local import = ...
local HubApi = import("api")
local JsonReader = import("json")
local LocalToken = import("token")
local Util = import("util")

local Hub = {}

-- Returns the state of the overlay connection for the ready block.
Hub.overlayStatus = function() return "not started" end

-- The local token in the hub's data folder. start points it at the folder
-- given with the data option.
Hub.token = LocalToken.new(nil)

local config = nil
local announceTimer = nil

local DEFAULTS = {
    bin = nil,
    data = nil,
    export = nil,
    clips = nil,
    obsidian = false,
    http = nil,
    tcp = nil,
    no_discovery = false,
    log = os.getenv("HOME") .. "/Library/Logs/kobo-draw/hub.log",
}

local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function dirname(path)
    return path:match("^(.*)/[^/]*$") or "."
end

-- The hub binary that mise run install puts in ~/.local/bin.
local function defaultBinary()
    return os.getenv("HOME") .. "/.local/bin/kobodraw-hub"
end

-- Matches only a process whose command line starts with the binary path, so
-- the shell running the check itself is never counted.
local function processPattern(bin)
    return "^" .. bin .. "( |$)"
end

function Hub.running(bin)
    bin = bin or defaultBinary()
    local _, ok = hs.execute("pgrep -f " .. shellQuote(processPattern(bin)) .. " >/dev/null")
    return ok == true
end

-- The shell command that starts the hub detached with the options in cfg.
local function startCommand(cfg)
    local parts = { "nohup", shellQuote(cfg.bin) }
    if cfg.data then parts[#parts + 1] = "-data " .. shellQuote(cfg.data) end
    if cfg.export then parts[#parts + 1] = "-export " .. shellQuote(cfg.export) end
    if cfg.clips then parts[#parts + 1] = "-clips " .. shellQuote(cfg.clips) end
    if cfg.obsidian then parts[#parts + 1] = "-obsidian" end
    if cfg.http then parts[#parts + 1] = "-http " .. shellQuote(cfg.http) end
    if cfg.tcp then parts[#parts + 1] = "-tcp " .. shellQuote(cfg.tcp) end
    if cfg.no_discovery then parts[#parts + 1] = "-no-discovery" end
    parts[#parts + 1] = ">> " .. shellQuote(cfg.log) .. " 2>&1 </dev/null &"
    return table.concat(parts, " ")
end

-- Starts the hub detached unless one is already running. opts: bin, data
-- (the hub's data folder, which holds the local token; nil is the hub's
-- default), export (folder, nil turns export off), clips (folder for the
-- selections the tablet sends; nil is the hub's default), obsidian (bool), http
-- and tcp (listen addresses), no_discovery (bool, the hub does not answer the
-- tablet's search of the network), log (file). Returns true when a new hub was
-- started.
function Hub.start(opts)
    local cfg = Util.merged(DEFAULTS, opts)
    cfg.bin = cfg.bin or defaultBinary()
    config = cfg
    Hub.token:setDir(cfg.data)
    if Hub.running(cfg.bin) then
        Util.log("hub already running")
        return false
    end
    hs.execute("mkdir -p " .. shellQuote(dirname(cfg.log)))
    hs.execute(startCommand(cfg))
    Util.log("hub started, log at " .. cfg.log)
    return true
end

-- Stops a hub started from this binary. The hub saves and exports pending
-- notes before it exits.
function Hub.stop(bin)
    bin = bin or defaultBinary()
    hs.execute("pkill -f " .. shellQuote(processPattern(bin)))
end

-- Stops the hub, then starts it again a second later with the options of
-- the last start call and prints the ready block.
function Hub.restart()
    local cfg = config or {}
    Hub.stop(cfg.bin)
    Util.log("hub stopped, starting it again")
    hs.timer.doAfter(1, function()
        Hub.start(cfg)
        Hub.announce()
    end)
end

------------------------------------------------------------------------------
-- Ready announcement
------------------------------------------------------------------------------

-- IPv4 addresses of this Mac, en0 first, loopback left out.
local function lanAddresses()
    local out = {}
    for _, name in ipairs(hs.network.interfaces()) do
        local details = hs.network.interfaceDetails(name)
        local addrs = details and details.IPv4 and details.IPv4.Addresses or {}
        for _, addr in ipairs(addrs) do
            if not addr:match("^127%.") then
                out[#out + 1] = { name = name, addr = addr }
            end
        end
    end
    table.sort(out, function(a, b)
        if (a.name == "en0") ~= (b.name == "en0") then return a.name == "en0" end
        return a.name < b.name
    end)
    return out
end

-- Port of a listen address like ":8787" or "127.0.0.1:8787".
local function portOf(address, default)
    return (address or ""):match(":(%d+)$") or default
end

-- Prints where everything is. statusBody is the hub's /api/status answer.
local function printReady(httpPort, tcpPort, statusBody)
    local status = JsonReader.decode(statusBody or "") or {}
    local lines = { "kobodraw: ready" }
    lines[#lines + 1] = "  live page   http://localhost:" .. httpPort .. "/"
    local addrs = lanAddresses()
    if #addrs == 0 then
        lines[#lines + 1] = "  tablet      no network address yet; the hub listens on port " .. tcpPort
    end
    for i, a in ipairs(addrs) do
        local label = i == 1 and "  tablet      hub address " or "              or          "
        lines[#lines + 1] = label .. a.addr .. " (" .. a.name .. "), port " .. tcpPort
    end
    if config then
        lines[#lines + 1] = "  export      " .. (config.export or "off") .. (config.obsidian and " (Obsidian format)" or "")
    end
    lines[#lines + 1] = "  tablet now  " .. (status.device_connected and "connected" or "not connected")
    lines[#lines + 1] = "  overlay     " .. Hub.overlayStatus()
    print(table.concat(lines, "\n"))
end

-- Asks the hub for its status once a second until it answers, then prints
-- where everything is. Each try reads the local token again, since the hub
-- writes it on its first start. Gives up after opts.maxTries tries (default
-- 30) with the last problem and a hint to the log, and at once when the hub
-- refuses the token.
function Hub.announce(opts)
    local httpPort = portOf(config and config.http, "8787")
    local tcpPort = portOf(config and config.tcp, "8788")
    local maxTries = opts and opts.maxTries or 30
    local api = HubApi.new("http://127.0.0.1:" .. httpPort, Hub.token)
    local tries = 0
    if announceTimer then announceTimer:stop() end
    local timer
    local function check()
        tries = tries + 1
        api:get("/api/status", function(code, body)
            if not timer:running() then return end
            if code == 200 then
                timer:stop()
                printReady(httpPort, tcpPort, body)
                return
            end
            if code == 401 then
                timer:stop()
                Util.log("the hub refused the local token in " .. Hub.token:path()
                    .. "; is it running with another data folder?")
                return
            end
            if tries < maxTries then return end
            timer:stop()
            Util.log("hub did not answer on port " .. httpPort .. " after " .. tries .. " seconds ("
                .. HubApi.failure(code, body) .. "); see " .. (config and config.log or "the hub log"))
        end)
    end
    timer = hs.timer.doEvery(1, check)
    announceTimer = timer
    check()
end

return Hub
