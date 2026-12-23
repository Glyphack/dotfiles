--[[
The scenario runner and the helpers a scenario gets (the table B).

A scenario is a Lua file. It is run inside a coroutine, so helpers that
wait (B.open, B.wait, B.sleep, B.close) let KOReader's UI loop run
meanwhile. The file may use the B passed as `...`, or return a function
that takes B:

    local B = ...
    B.open(B.docs .. "/book.epub")
    B.eq(B.ui().document:getPageCount() > 1, true, "has pages")
    B.fact("pages", B.ui().document:getPageCount())

Result (written as JSON to BENCH_RESULT): ok, exit_code, error, log,
facts, screenshots, seconds. Exit codes: 0 passed, 1 B.fail or a failed
check, 2 Lua error in the scenario, 3 scenario timeout (BENCH_TIMEOUT).
]]
local UIManager = require("ui/uimanager")
local logger = require("logger")

local Bench = {}

local function getenv(name, default)
    local v = os.getenv(name)
    if v == nil or v == "" then return default end
    return v
end

-- JSON ---------------------------------------------------------------

-- Keeps valid UTF-8 sequences; each byte that is not part of one becomes U+FFFD.
local function valid_utf8(s)
    local out, i, n = {}, 1, #s
    while i <= n do
        local c = s:byte(i)
        local len = c < 0x80 and 1 or (c >= 0xC2 and c <= 0xDF) and 2 or (c >= 0xE0 and c <= 0xEF) and 3
            or (c >= 0xF0 and c <= 0xF4) and 4 or 0
        local ok = len > 0 and i + len - 1 <= n
        for k = 1, len - 1 do
            local cc = ok and s:byte(i + k)
            if not cc or cc < 0x80 or cc > 0xBF then ok = false end
        end
        if ok then
            out[#out + 1] = s:sub(i, i + len - 1)
            i = i + len
        else
            out[#out + 1] = "\239\191\189"
            i = i + 1
        end
    end
    return table.concat(out)
end

local function json_string(s)
    s = valid_utf8(s)
    s = s:gsub('[%c"\\]', function(c)
        local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
        return map[c] or string.format("\\u%04x", c:byte())
    end)
    return '"' .. s .. '"'
end

-- Encodes any Lua value; what JSON cannot hold becomes a string. Tables
-- with only keys 1..n are arrays, other tables objects with sorted keys.
local function to_json(v, indent, seen)
    indent = indent or ""
    seen = seen or {}
    local t = type(v)
    if t == "nil" then return "null"
    elseif t == "boolean" then return tostring(v)
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return json_string(tostring(v)) end
        if v == math.floor(v) and math.abs(v) < 2^53 then return string.format("%d", v) end
        return string.format("%.17g", v)
    elseif t == "string" then return json_string(v)
    elseif t ~= "table" then return json_string("<" .. tostring(v) .. ">")
    end
    if seen[v] then return json_string("<cycle>") end
    seen[v] = true
    local n, count = #v, 0
    for _ in pairs(v) do count = count + 1 end
    local inner = indent .. "  "
    local parts = {}
    if count == n and (n > 0 or next(v) == nil) then
        if n == 0 then seen[v] = nil return "[]" end
        for i = 1, n do parts[i] = inner .. to_json(v[i], inner, seen) end
        seen[v] = nil
        return "[\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        parts[#parts + 1] = inner .. json_string(tostring(k)) .. ": " .. to_json(v[k], inner, seen)
    end
    seen[v] = nil
    return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
end
Bench.to_json = to_json

-- Runner ---------------------------------------------------------------

local FAIL = {}  -- metatable of B.fail errors

local result = {
    ok = false, exit_code = nil, error = nil,
    log = {}, facts = {}, screenshots = {},
}
local started_at
local finished = false
local co

local function write_result()
    local path = getenv("BENCH_RESULT", getenv("BENCH_OUT", "/tmp") .. "/result.json")
    local tmp = path .. ".tmp"
    local f = assert(io.open(tmp, "w"))
    f:write(to_json(result), "\n")
    f:close()
    os.rename(tmp, path)
end

local function finish(exit_code, err)
    if finished then return end
    finished = true
    result.ok = exit_code == 0
    result.exit_code = exit_code
    result.error = err
    result.seconds = os.time() - started_at
    -- Close an open book the way KOReader does, so its sidecar is written
    -- and plugins see CloseDocument, then quit.
    local ok_close, close_err = pcall(function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance and getenv("BENCH_KEEP_OPEN") ~= "1" then
            ReaderUI.instance:onClose()
        end
    end)
    if not ok_close then
        table.insert(result.log, "closing the book at the end failed: " .. tostring(close_err))
    end
    local ok_w, werr = pcall(write_result)
    if not ok_w then io.stderr:write("bench: cannot write result: ", tostring(werr), "\n") end
    io.stderr:write(string.format("bench: scenario %s (exit %d)%s\n", result.ok and "passed" or "FAILED",
        exit_code, err and (": " .. err) or ""))
    UIManager:quit(exit_code)
end

local function step(...)
    if finished then return end
    local ok, err = coroutine.resume(co, ...)
    if not ok then
        if type(err) == "table" and getmetatable(err) == FAIL then
            finish(1, err.message)
        else
            finish(2, debug.traceback(co, tostring(err)))
        end
    elseif coroutine.status(co) == "dead" then
        finish(0)
    end
end

-- Helpers ----------------------------------------------------------------

local B = {}
Bench.B = B

B.bench = getenv("BENCH_DIR", ".")
B.out = getenv("BENCH_OUT", "/tmp")             -- this run's output folder (screenshots, files)
B.docs = getenv("BENCH_DOCS", B.out)            -- KOReader's home folder for books
B.fixtures = B.bench .. "/fixtures"
B.cafile = getenv("BENCH_CA_FILE")              -- CA that signed the server's certificate
-- The server of the API (-- bench: worker=real; nil without it), its control
-- endpoints, and the token made up for this run.
B.worker = getenv("BENCH_WORKER_URL")
B.worker_control_url = getenv("BENCH_WORKER_CONTROL_URL")
B.worker_token = getenv("BENCH_WORKER_TOKEN")
B.plugin_dir = getenv("BENCH_PLUGIN_DIR")       -- the readlater.koplugin under test
B.state = nil                                   -- benchdriver's shared state (set at start)
B.result = result

function B.log(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        parts[#parts + 1] = type(v) == "table" and to_json(v) or tostring(v)
    end
    local line = table.concat(parts, " ")
    table.insert(result.log, line)
    logger.info("BENCH:", line)
end

-- Records a named fact for the result's "facts" object.
function B.fact(key, value)
    result.facts[key] = value
end

function B.fail(message)
    error(setmetatable({ message = tostring(message) }, FAIL), 0)
end

function B.check(cond, message)
    if not cond then B.fail("check failed: " .. tostring(message)) end
    return cond
end

function B.eq(actual, expected, message)
    if actual ~= expected then
        B.fail(string.format("%s: expected %s, got %s", tostring(message),
            to_json(expected), to_json(actual)))
    end
end

-- Lets KOReader run for `seconds`, then continues the scenario.
function B.sleep(seconds)
    local me = coroutine.running()
    assert(me == co, "B.sleep must be called from the scenario itself")
    UIManager:scheduleIn(seconds or 0, function() step() end)
    coroutine.yield()
end

-- Waits until cond() returns a true value (checked every 0.1 s) and
-- returns it; fails after timeout seconds (default 20).
function B.wait(cond, timeout, what)
    local deadline = os.time() + (timeout or 20)
    while true do
        local v = cond()
        if v then return v end
        if os.time() > deadline then
            B.fail("timed out waiting for " .. tostring(what or "a condition"))
        end
        B.sleep(0.1)
    end
end

-- Runs fn after `seconds` from KOReader's loop (not in the scenario).
function B.later(seconds, fn)
    UIManager:scheduleIn(seconds, fn)
end

function B.ui() return require("apps/reader/readerui").instance end
function B.fm() return require("apps/filemanager/filemanager").instance end

-- A plugin instance by name (its _meta name), from the reader when a book
-- is open, else from the file manager.
function B.plugin(name)
    local ui = B.ui() or B.fm()
    return ui and ui[name]
end

-- Closes KOReader's own information pop-ups (first start notices such as
-- "Book info cache database updated."). Returns how many.
function B.dismiss_popups()
    local InfoMessage = require("ui/widget/infomessage")
    local n = 0
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and getmetatable(w) == InfoMessage then
            UIManager:close(w)
            n = n + 1
        end
    end
    return n
end

-- What is on screen, bottom to top: a short description of each widget
-- on UIManager's window stack (its name, title or the start of its text).
function B.window_stack()
    local out = {}
    for _, w in ipairs(UIManager._window_stack) do
        local wd = w.widget or {}
        local text = type(wd.text) == "string" and wd.text:sub(1, 120) or nil
        table.insert(out, wd.name or wd.title or text or tostring(wd))
    end
    return out
end

-- Closes every widget above the reader / file manager (dialogs, pop-ups).
-- Returns the descriptions of what it closed.
function B.close_dialogs()
    local closed = {}
    -- The reader and the file manager themselves stay (the file manager's
    -- widget has no name of its own to go by).
    local reader, fm = B.ui(), B.fm()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and w ~= reader and w ~= fm then
            local text = type(w.text) == "string" and w.text:sub(1, 120) or nil
            table.insert(closed, w.name or w.title or text or tostring(w))
            UIManager:close(w)
        end
    end
    return closed
end

-- Opens a document like a tap in the file manager, waits until it is
-- rendered and ReaderReady ran, and returns the ReaderUI.
function B.open(path, timeout)
    local ReaderUI = require("apps/reader/readerui")
    local opened
    local function cb(reader) opened = reader end
    if ReaderUI.instance then
        ReaderUI.instance:switchDocument(path, true, cb)
    else
        ReaderUI:showReader(path, nil, true, nil, cb)
    end
    B.wait(function() return opened and ReaderUI.instance == opened and opened.document end,
        timeout or 30, "opening " .. path)
    B.sleep(0.3) -- let the first page paint
    B.dismiss_popups()
    B.sleep(0.1)
    return opened
end

-- Closes the open book as the reader menu's Close does (sidecar written),
-- and waits for the file manager.
function B.close()
    local ReaderUI = require("apps/reader/readerui")
    local FileManager = require("apps/filemanager/filemanager")
    local ui = ReaderUI.instance
    if not ui then return end
    local file = ui.document and ui.document.file
    ui:onClose()
    ui:showFileManager(file)
    B.wait(function() return ReaderUI.instance == nil and FileManager.instance end, 20, "the file manager")
    B.sleep(0.2)
end

-- The sidecar of a book (DocSettings object, read fresh from disk).
function B.sidecar(path)
    return require("docsettings"):open(path)
end

-- The sidecar's data table, read fresh from disk.
function B.sidecar_data(path)
    return B.sidecar(path).data
end

function B.sidecar_file(path)
    return require("docsettings"):findSidecarFile(path)
end

-- Saves a PNG of the screen as it is now into the output folder; returns its path.
function B.screenshot(name)
    UIManager:forceRePaint()
    local path = B.out .. "/" .. name:gsub("%.png$", "") .. ".png"
    require("device").screen:shot(path)
    table.insert(result.screenshots, path)
    return path
end

function B.read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

function B.write_file(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
    return path
end

-- A request over plain HTTP. body is a table sent as JSON. Returns the status
-- and the decoded JSON (or raw text).
function B.request(method, url, body)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local rapidjson = require("rapidjson")
    local payload = body and rapidjson.encode(body) or nil
    local chunks = {}
    local _, code = http.request{
        url = url,
        method = method,
        headers = payload and { ["Content-Type"] = "application/json", ["Content-Length"] = #payload } or nil,
        source = payload and ltn12.source.string(payload) or nil,
        sink = ltn12.sink.table(chunks),
    }
    local text = table.concat(chunks)
    local ok, decoded = pcall(rapidjson.decode, text)
    return code, ok and decoded or text
end

function Bench.start(path, state)
    started_at = os.time()
    B.state = state
    result.scenario = path
    local timeout = tonumber(getenv("BENCH_TIMEOUT", "300"))
    UIManager:scheduleIn(timeout, function()
        finish(3, string.format("scenario timeout after %d s", timeout))
    end)
    local chunk, err = loadfile(path)
    if not chunk then
        finish(2, "cannot load scenario: " .. tostring(err))
        return
    end
    co = coroutine.create(function()
        B.dismiss_popups()
        local ret = chunk(B)
        if type(ret) == "function" then ret(B) end
    end)
    step()
end

return Bench
