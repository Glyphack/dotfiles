local Tasks = require("tasks")

local SETTINGS_KEY = "focusTimer.session"
local LAST_KEY = "focusTimer.last"
local MENUBAR_NAME = "focusTimer"
local OPEN = "/usr/bin/open"
local OBSIDIAN = "md.obsidian"
local START_SOUND = "Blow"
local END_SOUND = "Glass"
local MAX_TITLE_LENGTH = 30
local END_MESSAGE_SECONDS = 5
-- A session that ended longer ago than this, such as during sleep, is cleared
-- without a sound.
local LATE_SECONDS = 30

-- One focus session. Times are in seconds since the epoch. start is when the
-- current stretch of focus began, so it moves forward on every resume. pausedAt
-- is only set while the session is paused. vault is nil when the session is not
-- logged in Obsidian.
local Session = {}
Session.__index = Session

-- Returns nil when the link has no usable title, minutes or start.
function Session.fromParams(params)
	local minutes = math.tointeger(tonumber(params.minutes))
	local start = math.tointeger(tonumber(params.start))
	if not params.title or not minutes or minutes <= 0 or not start then
		return nil
	end
	return setmetatable({
		title = params.title,
		vault = params.vault,
		planned = minutes,
		start = start,
		endsAt = start + minutes * 60,
	}, Session)
end

function Session:isPaused()
	return self.pausedAt ~= nil
end

function Session:secondsLeft(now)
	return math.max(0, self.endsAt - (self.pausedAt or now))
end

function Session:isOver(now)
	return self:secondsLeft(now) == 0
end

function Session:pause(now)
	self.pausedAt = now
end

function Session:resume(now)
	self.start = now
	self.endsAt = now + self.endsAt - self.pausedAt
	self.pausedAt = nil
end

function Session:shortTitle()
	local length = utf8.len(self.title)
	if not length or length <= MAX_TITLE_LENGTH then
		return self.title
	end
	return self.title:sub(1, utf8.offset(self.title, MAX_TITLE_LENGTH) - 1) .. "…"
end

function Session:label(now)
	local left = self:secondsLeft(now)
	local label = string.format("%s  %02d:%02d", self:shortTitle(), left // 60, left % 60)
	return self:isPaused() and label .. " paused" or label
end

-- The values Obsidian needs to find this session in the log.
function Session:linkParams(now)
	return {
		vault = self.vault,
		title = self.title,
		planned = self.planned,
		start = self.start,
		["end"] = self.endsAt,
		paused = self.pausedAt,
		at = now,
	}
end

-- Shows the running focus session as a countdown in the menubar. These links
-- control it:
--   hammerspoon://focus-start?title=...&minutes=...&start=...&vault=...
--   hammerspoon://focus-continue resumes the paused session, or starts the last
--   session again when none is paused.
-- With a vault, Obsidian is told about every pause, resume and early stop
-- through obsidian://dots-*-focus links. Without one nothing is logged.
local FocusTimer = {}
FocusTimer.__index = FocusTimer

function FocusTimer.new()
	return setmetatable({}, FocusTimer)
end

function FocusTimer:start()
	hs.urlevent.bind("focus-start", function(_, params)
		self:begin(params)
	end)
	hs.urlevent.bind("focus-continue", function()
		self:continue()
	end)

	local saved = hs.settings.get(SETTINGS_KEY)
	if saved then
		self.session = setmetatable(saved, Session)
		self:show()
	end
	return self
end

function FocusTimer:begin(params)
	local session = Session.fromParams(params)
	if not session then
		hs.alert.show("The focus link has no title, minutes or start")
		return
	end
	self:stop()
	self.session = session
	hs.settings.set(LAST_KEY, params)
	self:enterFocus()
end

function FocusTimer:continue()
	if self.session and self.session:isPaused() then
		self:resume()
		return
	end
	local last = hs.settings.get(LAST_KEY)
	if not last then
		hs.alert.show("No focus session to continue")
		return
	end
	last.start = os.time()
	self:begin(last)
end

function FocusTimer:pause()
	local now = os.time()
	local session = self.session
	if not session or session:isPaused() or session:isOver(now) then
		return
	end
	self:tellObsidian("pause", session:linkParams(now))
	session:pause(now)
	self:save()
	self:show()
end

function FocusTimer:resume()
	local session = self.session
	local now = os.time()
	session:resume(now)
	self:tellObsidian("resume", session:linkParams(now))
	self:enterFocus()
end

function FocusTimer:stop()
	local now = os.time()
	local session = self.session
	if not session then
		return
	end
	if not session:isOver(now) then
		self:tellObsidian("stop", session:linkParams(now))
	end
	self:clear()
end

function FocusTimer:enterFocus()
	self:save()
	self:show()
	self:play(START_SOUND)
end

function FocusTimer:finish(now)
	local session = self.session
	self:clear()
	if now - session.endsAt > LATE_SECONDS then
		return
	end
	self:play(END_SOUND)
	hs.alert.show(session.title .. "\nTime is up", END_MESSAGE_SECONDS)
end

function FocusTimer:save()
	hs.settings.set(SETTINGS_KEY, self.session)
end

function FocusTimer:clear()
	self.session = nil
	hs.settings.clear(SETTINGS_KEY)
	self.ticker:stop()
	self.ticker = nil
	self.menubar:delete()
	self.menubar = nil
end

function FocusTimer:show()
	if not self.menubar then
		self.menubar = hs.menubar.new(true, MENUBAR_NAME)
		self.menubar:setMenu(function()
			return self:menu()
		end)
		self.ticker = hs.timer.doEvery(1, function()
			self:tick()
		end)
	end
	self:tick()
end

function FocusTimer:tick()
	local now = os.time()
	if self.session:isOver(now) then
		self:finish(now)
		return
	end
	self.menubar:setTitle(self.session:label(now))
end

function FocusTimer:menu()
	local session = self.session
	local paused = session:isPaused()
	local time = os.date("%H:%M", paused and session.pausedAt or session.endsAt)
	return {
		{ title = session.title, disabled = true },
		{ title = (paused and "Paused at " or "Ends at ") .. time, disabled = true },
		{ title = "-" },
		paused and {
			title = "Resume",
			fn = function()
				self:resume()
			end,
		} or {
			title = "Pause",
			fn = function()
				self:pause()
			end,
		},
		{
			title = "Stop",
			fn = function()
				self:stop()
			end,
		},
	}
end

function FocusTimer:play(name)
	self.sound = hs.sound.getByName(name)
	self.sound:play()
end

-- Opens Obsidian behind the current app. It hides itself again when it was not
-- the app in front.
function FocusTimer:tellObsidian(action, params)
	if not params.vault then
		return
	end
	local front = hs.application.frontmostApplication()
	if not front or front:bundleID() ~= OBSIDIAN then
		params.background = 1
	end
	local query = {}
	for key, value in pairs(params) do
		table.insert(query, key .. "=" .. hs.http.encodeForQuery(tostring(value)))
	end
	local url = "obsidian://dots-" .. action .. "-focus?" .. table.concat(query, "&")
	Tasks.run({ path = OPEN, args = { "-g", url } }, function(result)
		if not result.ok then
			hs.alert.show("Obsidian did not log the " .. action)
		end
	end)
end

return FocusTimer
