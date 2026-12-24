local clay = ...
package.path = package.path .. ";" .. hs.configdir .. "/Spoons/Clay.spoon/?.lua"
local Tasks = require("tasks")
local log = hs.logger.new("hammerspoon", "info")

-- Setup

local MODEL_KEY = "mac.modelName"

-- Returns the name of this kind of Mac, such as "Mac mini". It is saved, because
-- asking macOS for it is slow.
local function modelName()
	local saved = hs.settings.get(MODEL_KEY)
	if saved then
		return saved
	end
	local hardware = hs.execute("/usr/sbin/system_profiler SPHardwareDataType") or ""
	local name = hardware:match("Model Name: ([^\n]+)")
	if name then
		hs.settings.set(MODEL_KEY, name)
	end
	return name
end

-- The Mac mini stays at home, so it is the one that controls the lights.
local IS_MAC_MINI = modelName() == "Mac mini"

clay:map(clay.HYPER, "u", function()
	clay.focus.launchOrFocusOrRotate({ app = "org.qutebrowser.qutebrowser" })
end, "qutebrowser")
clay:map(clay.HYPER, "o", function()
	clay.focus.launchOrFocusOrRotate({ app = "md.obsidian" })
end, "Obsidian")
clay:map(clay.HYPER, "y", function()
	clay.focus.launchOrFocusOrRotate({ app = "com.hnc.Discord" })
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

local floatingNotes = require("floating_notes")
clay:map(clay.HYPER, "n", function()
	floatingNotes:toggle()
end, "floating notes")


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

clay.define:addLanguage({ code = "nl", name = "Dutch", dictionary = "Nederlands|Prisma", translate = true })
clay.define:addLanguage({ code = "fa", name = "Persian", translate = true })
clay.define:addAction({
	label = "Add to words",
	fn = function(word, done)
		Tasks.run({ path = ADD_HIGHLIGHT, args = { word, WORDS_TAG } }, function(result)
			if not result.ok then
				log.w("adding " .. word .. " to words failed: " .. result.message)
			end
			done(result.ok, result.ok and "Added" or "Failed")
		end)
	end,
})

local SCRIPTS_DIR = os.getenv("HOME") .. "/Programming/dotfiles/bin"

-- One search box for windows, tabs, apps, scripts and bookmarks
local launcher = require("launcher").new({ clay = clay, scripts = SCRIPTS_DIR })

-- Everything copied in the last two days
local clipboard = require("clipboard").new({ ocrScript = SCRIPTS_DIR .. "/ocr.swift" })
clay:map(clay.HYPER, "c", function()
	clipboard:toggle()
end, "clipboard history")

pcall(require, "local")

-- Set after the local config, so it wins over a shortcut on the same keys there.
clay:map(clay.HYPER, "space", function()
	launcher:toggle()
end, "switch or open")

clay:showShortcuts()

clay.autostart.launch({
	"com.todoist.mac.Todoist",
	"com.glyphack.whispertron",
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

-- Focus timer. Global, so it is not garbage collected while Hammerspoon runs.
FocusTimer = require("focus_timer").new():start()

-- Make the external monitor the primary screen when one is connected
local MACBOOK_MONITOR = "Built-in Retina Display"

local function useExternalMonitor()
	for _, screen in ipairs(hs.screen.allScreens()) do
		if screen:name() ~= MACBOOK_MONITOR then
			if screen:id() ~= hs.screen.primaryScreen():id() then
				log.i("Setting " .. screen:name() .. " as primary")
				screen:setPrimary()
			end
			return
		end
	end
end

-- Connecting a monitor fires several events, so this waits for the last one.
local screenTimer = hs.timer.delayed.new(0.6, useExternalMonitor)
-- Global, so it is not garbage collected while Hammerspoon runs.
ScreenWatcher = hs.screen.watcher.new(function()
	screenTimer:start()
end):start()
useExternalMonitor()

-- Hue Automation
local HOME_WIFI = "tardis"
local HUE_LIGHTS_ON_START_HOUR = 18
local HUE_LIGHTS_ON_END_HOUR = 23
local HUE_EVENING_BRIGHTNESS = 127
local FISH_SHELL = "/opt/homebrew/bin/fish"

local function fishRunCommand(command)
	Tasks.run({ path = FISH_SHELL, args = { "-lc", command } }, function(result)
		if not result.ok then
			log.w(command .. " failed: " .. result.message)
		end
	end)
end

local function bluetoothOn()
	local _, on = hs.execute("/usr/sbin/system_profiler SPBluetoothDataType 2>/dev/null | grep -q 'State: On'")
	return on
end

function HueEnableAlarms()
	if bluetoothOn() then
		fishRunCommand("hue_auto_alarm.py")
	end
end

function HueTurnOn()
	local hour = os.date("*t").hour
	if hour < HUE_LIGHTS_ON_START_HOUR or hour >= HUE_LIGHTS_ON_END_HOUR or not bluetoothOn() then
		return
	end
	fishRunCommand("huec power on && huec brightness set " .. HUE_EVENING_BRIGHTNESS)
end

local WIFI_CONNECT_DELAY_SECONDS = 3

local function checkHomeWifi()
	if hs.wifi.currentNetwork() ~= HOME_WIFI then
		hs.audiodevice.defaultOutputDevice():setMuted(true)
		return
	end

	if IS_MAC_MINI then
		HueEnableAlarms()
	end
end

local wifiCheckTimer = hs.timer.delayed.new(WIFI_CONNECT_DELAY_SECONDS, checkHomeWifi)

function OnWake(eventType)
	log.i("event: " .. eventType)
	if eventType == hs.caffeinate.watcher.screensDidUnlock or eventType == hs.caffeinate.watcher.systemDidWake then
		if IS_MAC_MINI then
			HueTurnOn()
		end
		wifiCheckTimer:start()
	end
end

-- Global, so it is not garbage collected while Hammerspoon runs.
WakeWatcher = hs.caffeinate.watcher.new(OnWake):start()

-- fish takes most of a second to start, so it runs in the background.
Tasks.run({ path = FISH_SHELL, args = { "-lc", "echo $vault" } }, function(result)
	-- The local config can start KoboDraw with its own options.
	if spoon.KoboDraw then
		return
	end
	local vault = result.output:gsub("%s+$", "")
	if not result.ok or vault == "" then
		log.w("$vault is empty or not set in fish " .. result.message)
		return
	end
	hs.loadSpoon("KoboDraw")
	spoon.KoboDraw:run({
		hotkey = { clay.HYPER, "8" },
		hub = { export = vault .. "/excalidraw" },
	})
end)
