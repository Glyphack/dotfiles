local log = hs.logger.new("sound", "info")

local LadioCast = {}
LadioCast.__index = LadioCast

local LADIOCAST = "com.kawauso.LadioCast"
-- time between clicks, so each menu has opened before an item is picked
local STEP_DELAY = 0.2
local OPEN_TIMEOUT = 10
local NO_DEVICE = "No Device"
local BUSES = { "main", "aux 1", "aux 2", "aux 3" }
local INPUTS = 4
-- The controls sit two levels below the window. While the screen sleeps the
-- window's element tree can loop back on itself, so the search stops here.
local CONTROLS_MAX_DEPTH = 3

-- The window's popups and buttons, keyed by their accessibility description,
-- such as "input 1 device" or "main output device". nil until the window is up.
local function findControls()
	local app = hs.application.get(LADIOCAST)
	if not app then
		return nil
	end
	local ax = hs.axuielement.applicationElement(app)
	ax:setTimeout(1)
	local window = (ax:attributeValue("AXWindows") or {})[1]
	if not window then
		return nil
	end
	local controls = {}
	local function collect(element, depth)
		local name = element:attributeValue("AXDescription")
		if name then
			controls[name] = element
		end
		if depth == CONTROLS_MAX_DEPTH then
			return
		end
		for _, child in ipairs(element:attributeValue("AXChildren") or {}) do
			collect(child, depth + 1)
		end
	end
	collect(window, 0)
	if not controls["main output device"] then
		return nil
	end
	return controls
end

-- Two steps that pick title in the popup called name: one opens its menu, the
-- next presses the item.
local function choose(name, title)
	local function open(controls)
		local popup = controls[name]
		if not popup then
			log.w("LadioCast has no " .. name)
			return
		end
		if popup:attributeValue("AXValue") == title then
			return
		end
		popup:performAction("AXPress")
	end
	local function pick(controls)
		local popup = controls[name]
		if not popup or popup:attributeValue("AXValue") == title then
			return
		end
		local menu = (popup:attributeValue("AXChildren") or {})[1]
		if not menu then
			log.w("LadioCast did not open the menu of " .. name)
			return
		end
		for _, item in ipairs(menu:attributeValue("AXChildren") or {}) do
			if item:attributeValue("AXTitle") == title then
				item:performAction("AXPress")
				return
			end
		end
		menu:performAction("AXCancel")
		log.w("LadioCast does not list " .. title .. " in " .. name)
	end
	return { open, pick }
end

local function check(name, on)
	return function(controls)
		local button = controls[name]
		if not button then
			log.w("LadioCast has no " .. name)
			return
		end
		if (button:attributeValue("AXValue") == 1) == on then
			return
		end
		button:performAction("AXPress")
	end
end

function LadioCast.new()
	return setmetatable({ started = false, timer = nil }, LadioCast)
end

-- Opens LadioCast if needed and sets it to play through on speaker. Input 1
-- takes through and goes only to the Main bus, the other inputs take nothing,
-- and Main plays on speaker. Settings that are already right are left alone.
function LadioCast:connect(through, speaker)
	if not hs.application.get(LADIOCAST) then
		hs.application.open(LADIOCAST, 0, false)
	end
	self.started = true

	local steps = {}
	local function add(more)
		table.move(more, 1, #more, #steps + 1, steps)
	end
	add(choose("input 1 device", through))
	for _, bus in ipairs(BUSES) do
		add({ check("input 1 " .. bus .. " bus", bus == "main") })
	end
	for input = 2, INPUTS do
		add(choose("input " .. input .. " device", NO_DEVICE))
	end
	add(choose("main output device", speaker))
	self:run(steps)
end

-- Runs steps one at a time, STEP_DELAY apart, once the window is up, then
-- hides LadioCast.
function LadioCast:run(steps)
	if self.timer then
		self.timer:stop()
	end
	local deadline = hs.timer.secondsSinceEpoch() + OPEN_TIMEOUT
	local controls = nil
	local nextStep = 1
	self.timer = hs.timer.doEvery(STEP_DELAY, function()
		if not controls then
			controls = findControls()
			if not controls and hs.timer.secondsSinceEpoch() > deadline then
				log.w("LadioCast did not open its window")
				self.timer:stop()
			end
			return
		end
		steps[nextStep](controls)
		nextStep = nextStep + 1
		if nextStep <= #steps then
			return
		end
		self.timer:stop()
		local app = hs.application.get(LADIOCAST)
		if app then
			app:hide()
		end
	end)
end

function LadioCast:stop()
	if self.timer then
		self.timer:stop()
	end
	if not self.started then
		return
	end
	local app = hs.application.get(LADIOCAST)
	if app then
		app:kill()
	end
	self.started = false
end

local Sound = {}
Sound.__index = Sound

local SETTLE_DELAY = 1

local function firstConnected(names, find)
	for _, name in ipairs(names) do
		local device = find(name)
		if device then
			return device
		end
	end
	return nil
end

-- devices is { input = { ... }, output = { ... } }, each a list of device
-- names as shown in the Sound settings, best first. Either list can be left
-- out.
function Sound.new(devices)
	return setmetatable({
		inputs = devices.input or {},
		outputs = devices.output or {},
		routes = {},
		mixer = LadioCast.new(),
		settleTimer = nil,
	}, Sound)
end

-- Gives the volume keys control over a speaker that has no volume control of
-- its own. route is { speaker = "...", through = "..." }. through is a virtual
-- output device that does have a volume control, such as "BlackHole 2ch".
-- While the speaker is the output in use, the Mac plays to through and
-- LadioCast, set up by Hammerspoon, passes the sound on to the speaker.
-- LadioCast is quit when another output takes over.
function Sound:route(route)
	self.routes[route.speaker] = route
end

function Sound:start()
	hs.audiodevice.watcher.setCallback(function(event)
		if event ~= "dev#" then
			return
		end
		self:applySoon()
	end)
	hs.audiodevice.watcher.start()
	self:applySoon()
	return self
end

-- Waits for devices to settle, since connecting one fires several events.
function Sound:applySoon()
	if self.settleTimer then
		self.settleTimer:stop()
	end
	self.settleTimer = hs.timer.doAfter(SETTLE_DELAY, function()
		self:apply()
	end)
end

function Sound:apply()
	local input = firstConnected(self.inputs, hs.audiodevice.findInputByName)
	if input then
		input:setDefaultInputDevice()
	end
	local output = firstConnected(self.outputs, hs.audiodevice.findOutputByName)
	if not output then
		return
	end
	local route = self.routes[output:name()]
	local through = route and hs.audiodevice.findOutputByName(route.through)
	if not through then
		if route then
			log.w(route.through .. " is not installed, playing to " .. output:name() .. " directly")
		end
		self.mixer:stop()
		output:setDefaultOutputDevice()
		return
	end
	through:setDefaultOutputDevice()
	self.mixer:connect(route.through, output:name())
end

return Sound
