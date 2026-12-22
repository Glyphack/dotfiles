-- The hub process and the ready announcement. The hub runs as its own
-- detached process, started through the shell with nohup, so it survives a
-- Hammerspoon quit or config reload. A reload starts nothing when a hub
-- from the same binary is already running, unless that hub is older than
-- the binary (an update) or a Restart hub still waits for it to exit. A
-- hub from another path that has the hub's ports is stopped first.

local import = ...
local HubApi = import("api")
local JsonReader = import("json")
local LocalToken = import("token")
local Util = import("util")

local Hub = {}

-- Returns the state of the overlay connection for the ready block.
Hub.overlayStatus = function() return "not started" end

-- The local token in the hub's data folder. start points it at the folder
-- in the hub's info.
Hub.token = LocalToken.new(nil)

-- Called with the new info when Restart hub finds that it changed, for one
-- after kobodraw-hub config http.
Hub.infoChanged = function() end

-- config holds the options of the hub this Spoon starts, nil when run was
-- given hub = false; bin is the binary the info comes from either way.
local config = nil
local bin = nil
local info = nil
local announceTimer = nil

local DEFAULTS = {
    bin = nil,
    log = os.getenv("HOME") .. "/Library/Logs/kobo-draw/hub.log",
}

local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function dirname(path)
    return path:match("^(.*)/[^/]*$") or "."
end

local function portOf(address)
    return tostring(address or ""):match(":(%d+)$")
end

-- The hub binary that mise run install puts in ~/.local/bin.
local function defaultBinary()
    return os.getenv("HOME") .. "/.local/bin/kobodraw-hub"
end

-- Matches only a process whose command line is the binary path, alone or
-- followed by options, so neither the shell running the check nor a
-- subcommand like kobodraw-hub pair is counted, or stopped. pgrep and
-- pkill read the pattern as an extended regular expression, so the
-- characters that mean something there, like the ( ) of "Dropbox
-- (Personal)", are escaped.
local function processPattern(bin)
    return "^" .. bin:gsub("[%]%[%(%)%.%*%+%?{}|%^%$\\]", "\\%0") .. "( -|$)"
end

function Hub.running(bin)
    bin = bin or defaultBinary()
    local _, ok = hs.execute("pgrep -f " .. shellQuote(processPattern(bin)) .. " >/dev/null")
    return ok == true
end

-- Matches a kobodraw-hub from any path, alone or followed by options, as
-- processPattern does for one binary.
local ANY_HUB = "(^|/)kobodraw-hub( -|$)"

-- The running processes whose command line matches pattern: process id to
-- command line.
local function processes(pattern)
    local out = {}
    for pid, command in (hs.execute("pgrep -lf " .. shellQuote(pattern)) or ""):gmatch("(%d+) ([^\n]*)") do
        out[pid] = command
    end
    return out
end

-- The hubs from another path than cfg.bin that listen on the ports of cfg,
-- like one from an old install location, which keep the hub of cfg from
-- starting: process id to command line. Only a kobodraw-hub counts, so no
-- other program on the ports is ever stopped.
local function strayHubs(cfg)
    local hubs, mine, out = nil, nil, {}
    local ports = { portOf(info.http), tostring(info.tcp_port) }
    for _, port in ipairs(ports) do
        for pid in (hs.execute("lsof -nP -t -iTCP:" .. port .. " -sTCP:LISTEN") or ""):gmatch("%d+") do
            hubs = hubs or processes(ANY_HUB)
            mine = mine or processes(processPattern(cfg.bin))
            if hubs[pid] and not mine[pid] then out[pid] = hubs[pid] end
        end
    end
    return out
end

-- Whether a hub that the hub of cfg waits for still runs: one from its
-- binary, or one of strays, the process ids of hubs from other paths that
-- were told to stop. A hub stops listening before it saves, so its ports
-- do not say whether it still runs.
local function stillRunning(cfg, strays)
    if Hub.running(cfg.bin) then return true end
    local hubs = next(strays) and processes(ANY_HUB) or {}
    for _, pid in ipairs(strays) do
        if hubs[pid] then return true end
    end
    return false
end

local function optionFlags(cfg)
    local keys = {}
    for key, value in pairs(cfg) do
        if key ~= "bin" and key ~= "log" and value ~= nil then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local flags = {}
    for _, key in ipairs(keys) do
        local name = "-" .. key:gsub("_", "-")
        local value = cfg[key]
        if type(value) == "boolean" then
            flags[#flags + 1] = value and name or (name .. "=false")
        else
            flags[#flags + 1] = name .. " " .. shellQuote(value)
        end
    end
    return flags
end

local function infoCommand(cfg)
    local parts = { shellQuote(cfg.bin), "info -json" }
    Util.append(parts, optionFlags(cfg))
    return table.concat(parts, " ")
end

-- The shell command that starts the hub detached with the options in cfg.
local function startCommand(cfg)
    local parts = { "nohup", shellQuote(cfg.bin) }
    Util.append(parts, optionFlags(cfg))
    parts[#parts + 1] = ">> " .. shellQuote(cfg.log) .. " 2>&1 </dev/null &"
    return table.concat(parts, " ")
end

-- How long kobodraw-hub info may take, in seconds, before it is stopped,
-- so a broken binary never blocks Hammerspoon.
local INFO_SECONDS = 5

-- The hub's resolved settings from kobodraw-hub info -json, or nil and
-- what to do about it. A binary that is missing, or too old to know info
-- (it would start a hub in the foreground instead), is found by its help
-- first and never runs info.
local function readInfo(cfg)
    local help = hs.execute(shellQuote(cfg.bin) .. " help info 2>&1") or ""
    if not help:find("info -json", 1, true) then
        Util.log("cannot read hub info: " .. cfg.bin .. " is missing or too old: " .. help)
        return nil, cfg.bin .. " is missing or too old; run the kobo-draw installer again to update the hub"
    end
    local command = "/usr/bin/perl -e 'alarm shift; exec @ARGV' " .. INFO_SECONDS .. " " .. infoCommand(cfg) .. " 2>&1"
    local body, ok = hs.execute(command)
    local answer = ok and JsonReader.decode(body or "") or nil
    if type(answer) == "table" and type(answer.data) == "string" and type(answer.token_file) == "string"
        and type(answer.http) == "string" and type(answer.ws) == "string" and type(answer.tcp_port) == "number" then
        return answer
    end
    Util.log("cannot read hub info from " .. command .. ": " .. tostring(body or "no output"))
    local first = tostring(body or ""):match("[^\n]*%S[^\n]*") or "no answer"
    return nil, "the hub options are not right: " .. first .. "; see kobodraw-hub help config"
end

-- Reads the info for cfg and points the token at its data folder. Returns
-- the info, or nil and what to do about it.
local function resolve(cfg)
    local resolved, err = readInfo(cfg)
    if not resolved then return nil, err end
    info = resolved
    Hub.token:setDir(dirname(info.token_file))
    return info
end

function Hub.info()
    return info
end

-- Opens the resolved reports folder through the hub command, which prepares
-- the folder with the same permissions used when the hub writes reports.
function Hub.openReports()
    if not info or type(info.reports) ~= "string" or info.reports == "" then
        return false, "the reports folder is not available"
    end
    local command = table.concat({ shellQuote(bin), "reports -open -data", shellQuote(info.data),
        "-reports", shellQuote(info.reports) }, " ")
    local output, ok = hs.execute(command)
    if not ok then return false, output or "could not open reports folder" end
    return true
end

-- How often a restart looks whether the old hub has exited, in seconds:
-- often at first, then once a second once it said in the console that the
-- old hub still saves (a hub saves and exports pending notes before it
-- exits, which can take a while in a cloud folder). It gives up after
-- STOP_GIVE_UP seconds, when the old hub must be stuck.
local STOP_POLL = 0.25
local STOP_SLOW = 15
local STOP_GIVE_UP = 600

-- A restart that waits for the old hub is kept in hs.settings under this
-- key, with the time it began (at) and the hubs from other paths it
-- stopped (strays), so the Spoon reloaded meanwhile still starts the hub
-- once the old one has exited.
local RESTART_KEY = "kobodraw.restart"

-- Counts the waits for an old hub; a wait ends when a later one begins.
local waits = 0

-- How long the alert that says why the hub did not start stays, in seconds.
local FAILURE_ALERT_SECONDS = 10

-- The hub this Spoon started last, until it answers: its binary, its log
-- and the size the log had before, so a hub that exits at once can say
-- why (announce).
local launched = nil

local function launch(cfg)
    hs.execute("mkdir -p " .. shellQuote(dirname(cfg.log)))
    launched = { bin = cfg.bin, log = cfg.log, from = hs.fs.attributes(cfg.log, "size") or 0 }
    hs.execute(startCommand(cfg))
    Util.log("hub started, log at " .. cfg.log)
end

-- Why the hub this Spoon started has exited: the last line it wrote to its
-- log, without the time. nil while it runs, and while it has written
-- nothing (it may not have started yet).
local function startFailure()
    if not launched or Hub.running(launched.bin) then return nil end
    local file = io.open(launched.log, "r")
    if not file then return nil end
    file:seek("set", launched.from)
    local text = file:read("a") or ""
    file:close()
    local last = nil
    for line in text:gmatch("[^\n]+") do
        if line:match("%S") then last = line end
    end
    return last and (last:gsub("^%d+/%d+/%d+ %d+:%d+:%d+ ", ""))
end

-- Starts the hub with cfg once the old one, and the hubs from other paths
-- in strays, have exited, then prints the ready block.
local function startOnceStopped(cfg, strays)
    waits = waits + 1
    local wait, waited, told = waits, 0, false
    hs.settings.set(RESTART_KEY, { at = os.time(), strays = strays })
    local function check()
        if wait ~= waits then return end
        if not stillRunning(cfg, strays) then
            hs.settings.clear(RESTART_KEY)
            launch(cfg)
            Hub.announce()
            return
        end
        if waited >= STOP_GIVE_UP then
            hs.settings.clear(RESTART_KEY)
            Util.log("the old hub has not exited after " .. STOP_GIVE_UP .. " seconds; quit kobodraw-hub in Activity Monitor, "
                .. "then pick Restart hub again. See " .. cfg.log)
            return
        end
        if waited >= STOP_SLOW and not told then
            told = true
            Util.log("the old hub still saves after " .. STOP_SLOW .. " seconds; the new one starts once it has exited. See " .. cfg.log)
        end
        local step = told and 1 or STOP_POLL
        waited = waited + step
        hs.timer.doAfter(step, check)
    end
    hs.timer.doAfter(STOP_POLL, check)
end

-- Seconds in an elapsed time as ps prints it: [[dd-]hh:]mm:ss.
local function elapsedSeconds(text)
    local days, clock = (text or ""):match("^%s*(%d+)%-([%d:]+)")
    clock = clock or (text or ""):match("^%s*([%d:]+)")
    if not clock then return nil end
    local total = 0
    for part in clock:gmatch("%d+") do total = total * 60 + tonumber(part) end
    return (tonumber(days) or 0) * 86400 + total
end

-- Whether the running hub started before its binary was last written: an
-- update installed while it ran.
local function outdated(bin)
    local modified = hs.fs.attributes(bin, "modification")
    local age = elapsedSeconds(hs.execute("ps -o etime= -p \"$(pgrep -o -f " .. shellQuote(processPattern(bin)) .. ")\""))
    return modified ~= nil and age ~= nil and os.time() - age < modified - 2
end

-- Reads the hub's info (Hub.info), then starts the hub detached. opts are
-- the hub options: bin and log are Spoon options, every other entry is a
-- hub flag. opts false leaves the hub process alone: the info then comes
-- from the default binary and Restart hub does nothing. A running hub
-- older than the binary is restarted, and one that a Restart hub before a
-- config reload still waits for is followed by a new one once it has
-- exited. A hub from another path that has the ports is restarted the same
-- way. Returns whether a new hub was started now and, when the info cannot
-- be read, what to do about it; the hub is then not started.
function Hub.start(opts)
    local cfg = Util.merged(DEFAULTS, opts or {})
    cfg.bin = cfg.bin or defaultBinary()
    bin, config, info = cfg.bin, nil, nil
    local resolved, err = resolve(cfg)
    if not resolved then return false, err end
    if opts == false then return false end
    config = cfg
    local restarting = hs.settings.get(RESTART_KEY)
    if type(restarting) == "number" then restarting = { at = restarting } end -- the Spoon up to 0.12.5
    local strays = restarting and restarting.strays or {}
    if restarting and os.time() - restarting.at < STOP_GIVE_UP and stillRunning(cfg, strays) then
        Util.log("the hub is still stopping after Restart hub; it starts again once it has exited")
        startOnceStopped(cfg, strays)
        return false
    end
    hs.settings.clear(RESTART_KEY)
    if next(strayHubs(cfg)) then
        Hub.restart()
    elseif not Hub.running(cfg.bin) then
        launch(cfg)
        return true
    elseif outdated(cfg.bin) then
        Util.log("the running hub is older than " .. cfg.bin .. "; restarting it")
        Hub.restart()
    else
        Util.log("hub already running")
    end
    return false
end

-- Stops a hub started from this binary. The hub saves and exports pending
-- notes before it exits.
function Hub.stop(bin)
    bin = bin or defaultBinary()
    hs.execute("pkill -f " .. shellQuote(processPattern(bin)))
end

-- Stops the hub, and a hub from another path that has its ports, then
-- starts it again with the options of the last start call once they have
-- exited, however long they take to save, and prints the ready block. A
-- later restart, or a config reload, takes over the wait. Both are told
-- to stop with SIGTERM, which they answer by saving first; none is ever
-- killed. A hub the Spoon did not start (run with hub = false) is left
-- alone.
function Hub.restart()
    local cfg = config
    if not cfg then
        Util.log("Restart hub does nothing: run was given hub = false, so the hub runs some other way")
        return
    end
    local old = info
    if resolve(cfg) and info.ws ~= old.ws then Hub.infoChanged(info) end
    local strays = {}
    for pid, command in pairs(strayHubs(cfg)) do
        Util.log("stopping process " .. pid .. ", a kobodraw-hub from another path than " .. cfg.bin
            .. " that has the hub's ports: " .. command)
        hs.execute("kill -TERM " .. pid)
        strays[#strays + 1] = pid
    end
    Hub.stop(cfg.bin)
    Util.log("hub stopping, it starts again once it has exited")
    startOnceStopped(cfg, strays)
end

------------------------------------------------------------------------------
-- Ready announcement
------------------------------------------------------------------------------

-- Prints the hub's ready text and the Spoon's overlay state.
local function printReady(statusBody)
    local status = JsonReader.decode(statusBody or "") or {}
    local ready = type(status.ready) == "string" and status.ready or ("kobodraw: the hub answers at " .. info.http .. "\n")
    print(ready .. "  overlay     " .. Hub.overlayStatus())
end

-- Asks the hub for its status once a second until it answers, then prints
-- where everything is. Each try reads the local token again, since the hub
-- writes it on its first start. Gives up after opts.maxTries tries (default
-- 30) with the last problem and a hint to the log, at once when the hub
-- refuses the token, and at once when the hub this Spoon started has
-- exited: then an alert and the console say why, from the hub's log (for
-- one, another hub runs with its data folder).
function Hub.announce(opts)
    local httpPort = portOf(info.http)
    local maxTries = opts and opts.maxTries or 30
    local api = HubApi.new("http://127.0.0.1:" .. httpPort, Hub.token)
    local tries = 0
    if announceTimer then announceTimer:stop() end
    local timer
    local function check()
        tries = tries + 1
        local reason = startFailure()
        if reason then
            timer:stop()
            Util.log("the hub did not start: " .. reason .. "; see " .. launched.log)
            hs.alert.show("kobodraw: the hub did not start: " .. reason, FAILURE_ALERT_SECONDS)
            launched = nil
            return
        end
        api:get("/api/status", function(code, body)
            if not timer:running() then return end
            if code == 200 then
                timer:stop()
                launched = nil
                printReady(body)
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
            launched = nil
            Util.log("hub did not answer on port " .. httpPort .. " after " .. tries .. " seconds ("
                .. HubApi.failure(code, body) .. "); see " .. (config and config.log or "the hub log"))
        end)
    end
    timer = hs.timer.doEvery(1, check)
    announceTimer = timer
    check()
end

return Hub
