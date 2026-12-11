local RELOAD_DELAY_SECONDS = 0.3
local WATCHED_EXTENSIONS = { lua = true, html = true }

local function isConfigFile(path)
	local extension = path:match("%.(%w+)$")
	return extension ~= nil and WATCHED_EXTENSIONS[extension] == true
end

-- Globals, so they are not garbage collected while Hammerspoon runs.
ConfigReloadTimer = hs.timer.delayed.new(RELOAD_DELAY_SECONDS, hs.reload)
ConfigWatcher = hs.pathwatcher
	.new(hs.fs.pathToAbsolute(hs.configdir), function(paths)
		for _, path in ipairs(paths) do
			if isConfigFile(path) then
				ConfigReloadTimer:start()
				return
			end
		end
	end)
	:start()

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

local config, loadErr = loadfile(hs.configdir .. "/config.lua")
if config then
	xpcall(config, reportConfigError, clay)
else
	reportConfigError(loadErr)
end

-- Clay apply DO NOT EDIT
if clay then
	clay:start()
end
-- Clay apply DO NOT EDIT
