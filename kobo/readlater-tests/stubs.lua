-- What the plugin needs of KOReader, over the current device and server of a
-- test (stubs.dev, stubs.server) and a data folder on the disk.

local stubs = { dir = os.tmpname() .. ".d" }
os.execute("mkdir -p " .. stubs.dir)

local function current(what)
    return setmetatable({}, { __index = function(_, key) return stubs[what][key] end })
end
local loaded = package.loaded
loaded["datastorage"] = { getSettingsDir = function() return "" end, getDataDir = function() return stubs.dir end }
loaded["device"] = { home_dir = "/books" }
loaded["luasettings"] = { open = function()
    local data = {}
    return { readSetting = function(_, key) return data[key] end, flush = function() end,
        saveSetting = function(_, key, value) data[key] = value end }
end }
loaded["ffi/util"] = { realpath = function(path) return path end, fsyncOpenedFile = function() end, fsyncDirectory = function() end }
loaded["libs/libkoreader-lfs"] = {
    attributes = function(path) return stubs.dev.files[path] and "file" or stubs.dev.dirs[path] and "directory" or nil end,
    mkdir = function(path) os.execute("mkdir -p " .. path) end,
}
loaded["util"] = { makePath = function(path) stubs.dev.dirs[path] = true end }
stubs.warnings = {}
loaded["logger"] = { warn = function(_, text) table.insert(stubs.warnings, text) end }
loaded["ui/time"] = { to_number = function(t) return t end, boottime_or_monotonic = os.clock }
for _, name in ipairs({ "socket", "socket.http", "ltn12", "ssl", "ffi/sha2" }) do loaded[name] = {} end
loaded["readlater.kodoc"] = current("kodoc")
loaded["readlater.epub"] = current("epub")

-- A library of its own for a test.
local count = 0
function stubs.fresh(server, dev)
    count = count + 1
    stubs.dir = stubs.dir:gsub("/%d*$", "") .. "/" .. count
    os.execute("mkdir -p " .. stubs.dir .. "/readlater")
    stubs.server, stubs.dev, stubs.kodoc, stubs.epub = server, dev, dev.kodoc, dev.epub
    return dofile(package.searchpath("readlater.library", package.path))
end

return stubs
