---@class clay.Audio
local audio = {}

local SETTLE_DELAY = 1

local log = hs.logger.new("clay.audio", "info")

local favorites = { input = {}, output = {} }
-- how to play to a speaker that has no volume control, by speaker name
local routes = {}
-- bundle ID of the mixer app started for the speaker in use, or nil
local runningMixer = nil
local settleTimer = nil

local function firstConnected(names, find)
	for _, name in ipairs(names) do
		local device = find(name)
		if device then
			return device
		end
	end
	return nil
end

local function stopMixer()
	if not runningMixer then
		return
	end
	local app = hs.application.get(runningMixer)
	if app then
		app:kill()
	end
	runningMixer = nil
end

-- Makes output the device the Mac plays to. A speaker with a route is played
-- to through the route's device instead, with the mixer app passing the sound
-- on to the speaker.
local function useOutput(output)
	local route = routes[output:name()]
	local through = route and hs.audiodevice.findOutputByName(route.through)
	if not through then
		if route then
			log.w(route.through .. " is not installed, playing to " .. output:name() .. " directly")
		end
		stopMixer()
		output:setDefaultOutputDevice()
		return
	end
	through:setDefaultOutputDevice()
	if runningMixer ~= route.mixer then
		stopMixer()
		hs.application.open(route.mixer, 0, false)
		runningMixer = route.mixer
	end
end

local function useFavorites()
	local input = firstConnected(favorites.input, hs.audiodevice.findInputByName)
	if input then
		input:setDefaultInputDevice()
	end
	local output = firstConnected(favorites.output, hs.audiodevice.findOutputByName)
	if output then
		useOutput(output)
	end
end

local function useFavoritesSoon()
	if settleTimer then
		settleTimer:stop()
	end
	settleTimer = hs.timer.doAfter(SETTLE_DELAY, useFavorites)
end

local function onDeviceEvent(event)
	if event ~= "dev#" then
		return
	end
	useFavoritesSoon()
end

-- devices is { input = { ... }, output = { ... } }, each a list of device
-- names as shown in the Sound settings, best first. Either list can be left
-- out.
function audio.prefer(devices)
	favorites.input = devices.input or {}
	favorites.output = devices.output or {}
end

-- Gives the volume keys control over a speaker that has no volume control of
-- its own. route is { speaker = "...", through = "...", mixer = "..." }.
-- speaker is the name of the speaker as listed in prefer. through is a
-- virtual output device that does have a volume control, such as
-- "BlackHole 2ch". mixer is the bundle ID of an app that plays the sound of
-- the virtual device on the speaker, such as LadioCast.
-- While the speaker is the output in use, the Mac plays to the virtual device
-- and the mixer runs. The mixer is quit when another output takes over.
-- The mixer has to be set once by hand to take the virtual device as input
-- and the speaker as output.
function audio.route(route)
	routes[route.speaker] = { through = route.through, mixer = route.mixer }
end

function audio.start()
	if #favorites.input == 0 and #favorites.output == 0 then
		return
	end
	hs.audiodevice.watcher.setCallback(onDeviceEvent)
	hs.audiodevice.watcher.start()
	useFavoritesSoon()
end

return audio
