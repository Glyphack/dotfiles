---@class clay.Autostart
local autostart = {}

local log = hs.logger.new("clay.autostart", "info")

local HIDE_DELAY = 2
local PROCESS_KEY = "clay.autostart.process"

local tasks = {}
local hideTimers = {}

local function isMenuBarApp(bundleID)
	local info = hs.application.infoForBundleID(bundleID)
	if not info then
		return false
	end
	local flag = info.LSUIElement
	return flag == true or flag == 1 or flag == "1"
end

local function open(bundleID, hidden)
	local args = { "-g", "-b", bundleID }
	if hidden then
		table.insert(args, 2, "-j")
	end
	local task = hs.task.new("/usr/bin/open", function(code, _, stderr)
		if code ~= 0 then
			log.ef("could not start %s: %s", bundleID, stderr)
		end
	end, args)
	task:start()
	table.insert(tasks, task)
end

local function running(bundleID)
	return hs.application.applicationsForBundleID(bundleID)[1]
end

local function hide(bundleID)
	local app = running(bundleID)
	if app then
		app:hide()
	end
end

-- True when this is a config reload. The process stays the same then.
local function isReload()
	local process = hs.processInfo.processID
	local before = hs.settings.get(PROCESS_KEY)
	hs.settings.set(PROCESS_KEY, process)
	return before == process
end

local reloaded = isReload()

-- Starts each app in bundleIDs that is not running yet and hides it a moment
-- later. Menu bar apps are started but never hidden. Apps that are not installed
-- are skipped with a warning. Does nothing on a config reload, so an app that
-- was quit since then stays closed.
function autostart.launch(bundleIDs)
	if reloaded then
		return
	end
	local toHide = {}
	for _, bundleID in ipairs(bundleIDs) do
		if not hs.application.pathForBundleID(bundleID) then
			log.wf("%s is not installed, not starting it", bundleID)
		elseif not running(bundleID) then
			local hidden = not isMenuBarApp(bundleID)
			open(bundleID, hidden)
			if hidden then
				table.insert(toHide, bundleID)
			end
		end
	end
	local timer = hs.timer.doAfter(HIDE_DELAY, function()
		for _, bundleID in ipairs(toHide) do
			hide(bundleID)
		end
	end)
	table.insert(hideTimers, timer)
end

return autostart
