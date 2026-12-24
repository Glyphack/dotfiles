local RELOAD_DELAY_SECONDS = 0.3
local WATCHED_EXTENSIONS = { lua = true, html = true, css = true, js = true }
-- Seconds to wait for an app that does not answer questions about its windows.
-- Everything in Hammerspoon stands still during that time.
local WINDOW_TIMEOUT_SECONDS = 1

hs.window.timeout(WINDOW_TIMEOUT_SECONDS)

local function isConfigFile(path)
	local extension = path:match("%.(%w+)$")
	return extension ~= nil and WATCHED_EXTENSIONS[extension] == true
end

local reloadTimer = hs.timer.delayed.new(RELOAD_DELAY_SECONDS, hs.reload)

-- Reloads Hammerspoon when one of the changed paths is a config file. Used as
-- the callback of a path watcher.
function ReloadOnChange(paths)
	for _, path in ipairs(paths) do
		if isConfigFile(path) then
			reloadTimer:start()
			return
		end
	end
end

-- Global, so it is not garbage collected while Hammerspoon runs.
ConfigWatcher = hs.pathwatcher.new(hs.fs.pathToAbsolute(hs.configdir), ReloadOnChange):start()

require("toast")

-- Clay load DO NOT EDIT
require("hs.ipc")
local clay = nil
if hs.spoons.isInstalled("Clay") then
	hs.loadSpoon("Clay")
	clay = spoon.Clay
else
	print("clay is not installed on this machine, its Hammerspoon shortcuts stay off")
end
-- Clay load DO NOT EDIT

local function reportConfigError(err)
	local trace = debug.traceback(tostring(err), 2)
	print(trace)
	hs.alert.show("Hammerspoon config error, fix it and save again:\n" .. tostring(err), 8)
end

xpcall(function()
	assert(loadfile(hs.configdir .. "/config.lua"))(clay)
end, reportConfigError)

-- Clay apply DO NOT EDIT
if clay then
	clay:start()
end
-- Clay apply DO NOT EDIT
