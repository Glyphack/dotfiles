local clay = ...
package.path = package.path .. ";" .. os.getenv("HOME") .. "/Programming/dotfiles/private/Spoons/?.spoon/init.lua"
package.path = package.path .. ";" .. os.getenv("HOME") .. "/Programming/dotfiles/hammerspoon/?.lua"
SpoonInstall = hs.loadSpoon("SpoonInstall")
local ipc = require("hs.ipc")
local timer = require("hs.timer")
require("hs.task")
local log = hs.logger.new("hammerspoon", "info")

if ipc.cliStatus() ~= true then
	ipc.cliInstall()
end

-- Setup

-- The Mac mini stays at home, so it is the one that controls the lights.
local hardware = hs.execute("/usr/sbin/system_profiler SPHardwareDataType") or ""
local IS_MAC_MINI = hardware:find("Model Name: Mac mini", 1, true) ~= nil

clay:map(clay.HYPER, "u", function()
	clay.focus.launchOrFocusOrRotate({ app = "org.qutebrowser.qutebrowser" })
end, "qutebrowser")
clay:map(clay.HYPER, "o", function()
	clay.focus.launchOrFocusOrRotate({ app = "md.obsidian" })
end, "Obsidian")
clay:map(clay.HYPER, "y", function()
	clay.focus.launchOrFocusOrRotate({ app = "com.hnc.Discord" })
end, "Discord")
clay:map(clay.HYPER, "space", function()
	clay.focus.launchOrFocusOrRotate({ app = "com.raycast.macos" })
end, "Discord")
clay:map(clay.HYPER, "0", function()
	clay.focus.launchOrFocusOrRotate({
		app = "com.brave.Browser",
		url = "https://web.telegram.org/a/",
	})
end, "Telegram")

clay:map(clay.HYPER, "h", function()
  clay.windowChooser:toggle()
end, "Window Switcher")
clay:map(clay.HYPER, "m", nil, "")


-- Screenshots
local screenshot = require("screenshot").new()
local HYPER_SHIFT = { "cmd", "ctrl", "alt", "shift" }
clay:map(clay.HYPER, "3", function()
	screenshot:region()
end, "screenshot region")
clay:map(HYPER_SHIFT, "3", function()
	screenshot:fullScreen()
end, "screenshot full screen")
clay:map(clay.HYPER, "4", function()
	screenshot:window()
end, "screenshot window")
clay:map(clay.HYPER, "5", function()
	screenshot:annotateLast()
end, "annotate last screenshot")

-- Word lookup
local ADD_HIGHLIGHT = os.getenv("HOME") .. "/Programming/dotfiles/bin/add-highlight.sh"
local WORDS_TAG = "w"
-- Running tasks, kept here so they are not garbage collected before they finish.
local wordTasks = {}

clay.define:addLanguage({ code = "nl", name = "Dutch", dictionary = "Nederlands|Prisma", translate = true })
clay.define:addLanguage({ code = "fa", name = "Persian", translate = true })
clay.define:addAction({
	label = "Add to words",
	fn = function(word, done)
		local task
		task = hs.task.new(ADD_HIGHLIGHT, function(exitCode, _, stderr)
			wordTasks[task] = nil
			if exitCode ~= 0 then
				log.w("adding " .. word .. " to words failed: " .. tostring(stderr))
			end
			done(exitCode == 0, exitCode == 0 and "Added" or "Failed")
		end, { word, WORDS_TAG })
		wordTasks[task] = true
		task:start()
	end,
})

pcall(require, "local")

clay:showShortcuts()

-- UTILS

function SendClickableNotification(notification, link)
	local function notificationCallback()
		hs.urlevent.openURL(link)
	end
	local notificationObject = hs.notify.new(notificationCallback, notification)
	notificationObject:send()
end

clay.autostart.launch({
	"com.todoist.mac.Todoist",
	"com.glyphack.whispertron",
	"com.raycast.macos",
	"app.monitorcontrol.MonitorControl",
})

-- SOUND
local sound = require("sound").new({
	output = {
		"Zgmicro AUDIO",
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

-- These speakers have no volume control, so they are played to through
-- BlackHole, which has one, and LadioCast passes the sound on.
sound:route({
	speaker = "Farbod's JBL Flip 6",
	through = "BlackHole 2ch",
})
sound:route({
	speaker = "Zgmicro AUDIO",
	through = "BlackHole 2ch",
})
sound:start()

-- Make the external monitor the primary screen when one is connected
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
			return
		end
	end
end

local screenDebounceTimer = nil
-- Global, so it is not garbage collected while Hammerspoon runs.
ScreenWatcher = hs.screen.watcher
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
local wifiCheckTimer = nil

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

	if IS_MAC_MINI then
		HueEnableAlarms()
	end
end

function OnWake(eventType)
	log.i("event: " .. eventType)
	if eventType == hs.caffeinate.watcher.screensDidUnlock or eventType == hs.caffeinate.watcher.systemDidWake then
		if IS_MAC_MINI then
			HueTurnOn()
		end
		if wifiCheckTimer then
			wifiCheckTimer:stop()
		end
		wifiCheckTimer = timer.doAfter(WIFI_CONNECT_DELAY_SECONDS, checkHomeWifi)
	end
end

-- Global, so it is not garbage collected while Hammerspoon runs.
WakeWatcher = hs.caffeinate.watcher.new(OnWake):start()

-- Pixoo
-- local PIXOO_UPDATE_INTERVAL_SECONDS = 15 * 60

-- PixooGithubTimer = timer.doEvery(PIXOO_UPDATE_INTERVAL_SECONDS, function()
-- 	fishRunCommand("uv run $HOME/Programming/dotfiles/bin/pixoo_github.py")
-- end)

-- local PIXOO_YOUTUBE_UPDATE_INTERVAL_SECONDS = 60
--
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
