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

<<<<<<< Updated upstream
local function openApp(bundle)
	local app = application.get(bundle)

	if not app then
		app = application.open(bundle, 1, false)
	else
		app:hide()
	end

	return app
end

clay.autostart.launch({
	"com.todoist.mac.Todoist",
	"com.glyphack.whispertron",
	"org.flameshot.Flameshot",
	"com.raycast.macos",
	"app.monitorcontrol.MonitorControl",
})

-- SOUND
clay.audio.prefer({
	output = {
		"WH-1000XM5",
		"Farbod's JBL Flip 6",
		"External Headphones",
		"MacBook Pro Speakers",
		"Mac mini Speakers",
	},
	input = {
		"Yeti Stereo Microphone",
		"Anker PowerConf C200",
		"MacBook Pro Microphone",
	},
})

-- Restart flameshot if monitor is connected
local MACBOOK_MONITOR = "Built-in Retina Display"

local function screenCallback(layout)
	if layout == true then
		log.d("Screen did not change")
		return
	end
	local screens = hs.screen.allScreens()
	for _, screen in pairs(screens) do
		if screen:name() ~= MACBOOK_MONITOR then
			if screen:id() ~= hs.screen.primaryScreen():id() then
				log.i("Setting " .. screen:name() .. " as primary")
				screen:setPrimary()
			end

			timer.doAfter(2, function()
				openApp("/Applications/flameshot.app")
			end)

			return
		end
	end
end

local screenDebounceTimer = nil
hs.screen.watcher
	.newWithActiveScreen(function(layout)
		if screenDebounceTimer then
			screenDebounceTimer:stop()
			screenDebounceTimer = nil
		end
		screenDebounceTimer = hs.timer.doAfter(0.6, function()
			screenCallback(layout)
		end)
	end)
	:start()
screenCallback(false)

-- Hue Automation
local HOME_WIFI = "tardis"
local HUE_LIGHTS_ON_START_HOUR = 18
local HUE_LIGHTS_ON_END_HOUR = 23
local HUE_EVENING_BRIGHTNESS = 127
local FISH_SHELL = "/opt/homebrew/bin/fish"

local function fishRunCommand(command)
	local task, taskErr = hs.task.new(FISH_SHELL, function(exitCode, stdout, stderr)
		if exitCode == 0 then
			if stdout ~= nil and stdout ~= "" then
				log.i(command .. " output: " .. stdout)
			end
			return
		end

		log.w(command .. " failed (exit " .. tostring(exitCode) .. "): " .. tostring(stderr))
	end, { "-lc", command })

	if not task then
		log.w("Failed to create task for " .. command .. ": " .. tostring(taskErr))
		return
	end

	if not task:start() then
		log.w("Failed to start task for " .. command)
	end
end

local function fishCommandOutput(command)
	local output, ok = hs.execute(FISH_SHELL .. " -lc '" .. command .. "'")
	if not ok then
		log.w(command .. " failed: " .. tostring(output))
		return nil
	end
	return (output:gsub("%s+$", ""))
end

local function bluetoothOn()
	local _, btOn = hs.execute("/usr/sbin/system_profiler SPBluetoothDataType 2>/dev/null | grep -q 'State: On'")
	if not btOn then
		return false
	end
	return true
end

function HueEnableAlarms()
	if bluetoothOn() == false then
		return
	end

	fishRunCommand("hue_auto_alarm.py")
end

function HueTurnOn()
	local currentHour = os.date("*t").hour
	local shouldTurnOn = currentHour >= HUE_LIGHTS_ON_START_HOUR and currentHour < HUE_LIGHTS_ON_END_HOUR
	log.i(shouldTurnOn)
	if shouldTurnOn == false then
		return
	end

	if bluetoothOn() == false then
		return
	end

	fishRunCommand("huec power on && huec brightness set " .. HUE_EVENING_BRIGHTNESS)
end

local WIFI_CONNECT_DELAY_SECONDS = 3

local function muteSpeaker()
	local speaker = hs.audiodevice.defaultOutputDevice()
	if not speaker then
		log.w("No default output device found to mute")
		return
	end
	speaker:setMuted(true)
end

local function checkHomeWifi()
	if hs.wifi.currentNetwork() ~= HOME_WIFI then
		muteSpeaker()
		return
	end

	HueEnableAlarms()
end

function OnWake(eventType)
	log.i("event: " .. eventType)
	if eventType == hs.caffeinate.watcher.screensDidUnlock or eventType == hs.caffeinate.watcher.systemDidWake then
		HueTurnOn()
		timer.doAfter(WIFI_CONNECT_DELAY_SECONDS, checkHomeWifi)
	end
end

local wakeWatcher = hs.caffeinate.watcher.new(OnWake)
wakeWatcher:start()

-- Pixoo
-- local PIXOO_UPDATE_INTERVAL_SECONDS = 15 * 60

-- PixooGithubTimer = timer.doEvery(PIXOO_UPDATE_INTERVAL_SECONDS, function()
-- 	fishRunCommand("uv run $HOME/Programming/dotfiles/bin/pixoo_github.py")
-- end)

-- local PIXOO_YOUTUBE_UPDATE_INTERVAL_SECONDS = 60

-- PixooYoutubeTimer = timer.doEvery(PIXOO_YOUTUBE_UPDATE_INTERVAL_SECONDS, function()
-- 	fishRunCommand("uv run $HOME/Programming/dotfiles/bin/pixoo_youtube.py")
-- end)

local vault = fishCommandOutput("echo $vault")
if vault == nil or vault == "" then
	log.w("$vault is empty or not set in fish")
else
	hs.loadSpoon("KoboDraw")
	spoon.KoboDraw:run({
		hotkey = { clay.HYPER, "8" },
		hub = { export = vault .. "/excalidraw" },
    obsidian = true,
	})
end

||||||| Stash base
local function openApp(bundle)
	local app = application.get(bundle)

	if not app then
		app = application.open(bundle, 1, false)
	else
		app:hide()
	end

	return app
end

clay.autostart.launch({
	"com.todoist.mac.Todoist",
	"com.glyphack.whispertron",
	"org.flameshot.Flameshot",
	"com.raycast.macos",
	"app.monitorcontrol.MonitorControl",
})

-- SOUND
clay.audio.prefer({
	output = {
		"WH-1000XM5",
		"Farbod's JBL Flip 6",
		"External Headphones",
		"MacBook Pro Speakers",
		"Mac mini Speakers",
	},
	input = {
		"Yeti Stereo Microphone",
		"Anker PowerConf C200",
		"MacBook Pro Microphone",
	},
})

-- Restart flameshot if monitor is connected
local MACBOOK_MONITOR = "Built-in Retina Display"

local function screenCallback(layout)
	if layout == true then
		log.d("Screen did not change")
		return
	end
	local screens = hs.screen.allScreens()
	for _, screen in pairs(screens) do
		if screen:name() ~= MACBOOK_MONITOR then
			if screen:id() ~= hs.screen.primaryScreen():id() then
				log.i("Setting " .. screen:name() .. " as primary")
				screen:setPrimary()
			end

			timer.doAfter(2, function()
				openApp("/Applications/flameshot.app")
			end)

			return
		end
	end
end

local screenDebounceTimer = nil
hs.screen.watcher
	.newWithActiveScreen(function(layout)
		if screenDebounceTimer then
			screenDebounceTimer:stop()
			screenDebounceTimer = nil
		end
		screenDebounceTimer = hs.timer.doAfter(0.6, function()
			screenCallback(layout)
		end)
	end)
	:start()
screenCallback(false)

-- Hue Automation
local HOME_WIFI = "tardis"
local HUE_LIGHTS_ON_START_HOUR = 18
local HUE_LIGHTS_ON_END_HOUR = 23
local HUE_EVENING_BRIGHTNESS = 127
local FISH_SHELL = "/opt/homebrew/bin/fish"

local function fishRunCommand(command)
	local task, taskErr = hs.task.new(FISH_SHELL, function(exitCode, stdout, stderr)
		if exitCode == 0 then
			if stdout ~= nil and stdout ~= "" then
				log.i(command .. " output: " .. stdout)
			end
			return
		end

		log.w(command .. " failed (exit " .. tostring(exitCode) .. "): " .. tostring(stderr))
	end, { "-lc", command })

	if not task then
		log.w("Failed to create task for " .. command .. ": " .. tostring(taskErr))
		return
	end

	if not task:start() then
		log.w("Failed to start task for " .. command)
	end
end

local function bluetoothOn()
	local _, btOn = hs.execute("/usr/sbin/system_profiler SPBluetoothDataType 2>/dev/null | grep -q 'State: On'")
	if not btOn then
		return false
	end
	return true
end

function HueEnableAlarms()
	if bluetoothOn() == false then
		return
	end

	fishRunCommand("hue_auto_alarm.py")
end

function HueTurnOn()
	local currentHour = os.date("*t").hour
	local shouldTurnOn = currentHour >= HUE_LIGHTS_ON_START_HOUR and currentHour < HUE_LIGHTS_ON_END_HOUR
	log.i(shouldTurnOn)
	if shouldTurnOn == false then
		return
	end

	if bluetoothOn() == false then
		return
	end

	fishRunCommand("huec power on && huec brightness set " .. HUE_EVENING_BRIGHTNESS)
end

local WIFI_CONNECT_DELAY_SECONDS = 3

local function muteSpeaker()
	local speaker = hs.audiodevice.defaultOutputDevice()
	if not speaker then
		log.w("No default output device found to mute")
		return
	end
	speaker:setMuted(true)
end

local function checkHomeWifi()
	if hs.wifi.currentNetwork() ~= HOME_WIFI then
		muteSpeaker()
		return
	end

	HueEnableAlarms()
end

function OnWake(eventType)
	log.i("event: " .. eventType)
	if eventType == hs.caffeinate.watcher.screensDidUnlock or eventType == hs.caffeinate.watcher.systemDidWake then
		HueTurnOn()
		timer.doAfter(WIFI_CONNECT_DELAY_SECONDS, checkHomeWifi)
	end
end

local wakeWatcher = hs.caffeinate.watcher.new(OnWake)
wakeWatcher:start()

-- Pixoo
local PIXOO_UPDATE_INTERVAL_SECONDS = 15 * 60

PixooGithubTimer = timer.doEvery(PIXOO_UPDATE_INTERVAL_SECONDS, function()
	fishRunCommand("uv run $HOME/Programming/dotfiles/bin/pixoo_github.py")
end)

-- local PIXOO_YOUTUBE_UPDATE_INTERVAL_SECONDS = 60
--
-- PixooYoutubeTimer = timer.doEvery(PIXOO_YOUTUBE_UPDATE_INTERVAL_SECONDS, function()
-- 	fishRunCommand("uv run $HOME/Programming/dotfiles/bin/pixoo_youtube.py")
-- end)

hs.loadSpoon("KoboDraw")
spoon.KoboDraw:run({
    hotkey = { { "cmd", "ctrl", "alt" }, "5" },
    hub = { export = os.getenv("HOME") .. "/Kobo notes" },
})


=======
>>>>>>> Stashed changes
-- Clay apply DO NOT EDIT
if clay then
	clay:start()
end
-- Clay apply DO NOT EDIT
