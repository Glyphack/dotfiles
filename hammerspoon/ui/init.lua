-- Base for a panel that is drawn by a web page and floats over the other apps.
--
-- A panel is a table with this one as its metatable. It has these fields:
--   name      its folder, which has the page in panel.html, and the global
--             object in the page that has the functions called from here
--   size      width and height on a screen that is large enough
--   handlers  functions by type of message from the page, called with the panel
--             and the message
-- and these methods:
--   prepare() gets the content ready, just before the panel opens
--   state()   returns what the page needs to draw the current query
--   opened()  optional, does the slow work once the panel can be seen
--
-- The page has the functions open, update, clear and reportPaint. It sends
-- "ready" once they can be called and "painted" as the answer to reportPaint.
--
-- The page is loaded once and kept, so opening only sends the content. The panel
-- takes the keyboard without making Hammerspoon the active app, so the app the
-- user was in stays in front and no other Hammerspoon window, such as the
-- console, is raised.

local SCREEN_MARGIN = 40
-- Share of the screen above the panel.
local TOP_SHARE = 0.2
local MESSAGE_PORT = "panel"
-- Seconds after the start at which the page is loaded, so the first opening is fast.
local PRELOAD_DELAY = 2
-- Seconds to wait for the page before the panel goes on without its answer.
local PAGE_TIMEOUT = 0.25
-- Seconds the other app has to become active before the panel is hidden anyway.
local HIDE_TIMEOUT = 0.3

local onShutdown = require("on_shutdown")
local log = hs.logger.new("ui", "info")

-- Origin is the window and app that were active before the panel opened. The app
-- normally stays active, and then the keyboard returns to it by itself.
local Origin = {}
Origin.__index = Origin

function Origin.current()
	return setmetatable({
		window = hs.window.focusedWindow(),
		app = hs.application.frontmostApplication(),
	}, Origin)
end

function Origin:isInFront()
	local front = hs.application.frontmostApplication()
	return front ~= nil and self.app ~= nil and front:pid() == self.app:pid()
end

function Origin:focus()
	if self.window and (self.window:role() or "") ~= "" then
		self.window:focus()
		return
	end
	if self.app and self.app:isRunning() then
		self.app:activate()
	end
end

local Panel = {}
Panel.__index = Panel

-- Cuts text to limit characters. Also returns whether something was cut off.
-- Bytes that are not valid text are replaced, so the result can be sent as JSON.
---@param text string
---@param limit integer
---@return string, boolean
function Panel.cut(text, limit)
	if not utf8.len(text) then
		text = hs.utf8.fixUTF8(text)
	end
	local stop = utf8.offset(text, limit + 1)
	if not stop or stop > #text then
		return text, false
	end
	return text:sub(1, stop - 1), true
end

function Panel.new()
	local self = setmetatable({
		webview = nil,
		-- true once the page can be called
		ready = false,
		visible = false,
		-- true once the open panel is at its place on screen
		placed = false,
		-- true when the page is painted already, so it can be seen at once
		painted = false,
		-- true once the open panel is painted and can be seen
		shown = false,
		-- true while the panel has the keyboard
		focused = false,
		-- true while a page that stopped working is replaced by a new one
		replaced = false,
		-- text the rows are for, and the number the page gave it
		query = { text = "", seq = 0 },
		-- what to go back to when the panel is closed
		origin = nil,
		-- running timers by name, stopped when the page is deleted
		timers = {},
	}, Panel)
	self:startTimer("preload", PRELOAD_DELAY, function()
		if not self.webview then
			self:preload()
		end
	end)
	onShutdown(function()
		self:deletePage()
	end)
	return self
end

-- Calls fn once after delay seconds. A running timer with this name is replaced.
function Panel:startTimer(name, delay, fn)
	self:stopTimer(name)
	self.timers[name] = hs.timer.doAfter(delay, function()
		self.timers[name] = nil
		fn()
	end)
end

function Panel:stopTimer(name)
	if self.timers[name] then
		self.timers[name]:stop()
		self.timers[name] = nil
	end
end

-- Calls a function of the page. done is optional and gets true when it worked.
function Panel:sendToPage(fn, payload, done)
	local webview = self.webview
	if not webview or not self.ready then
		return
	end
	local script = self.name .. "." .. fn .. "(" .. hs.json.encode(payload) .. ")"
	webview:evaluateJavaScript(script, function(_, err)
		local ok = not err or err.code == 0
		if not ok then
			log.ef("error in the %s page, in %s: %s", self.name, fn, err.localizedDescription or err.code)
		end
		if done and webview == self.webview then
			done(ok)
		end
	end)
end

function Panel:draw()
	if self.ready then
		self:sendToPage("update", self:state())
	end
end

local HANDLERS = {
	query = function(self, message)
		self.query = { text = tostring(message.text or ""), seq = tonumber(message.seq) or 0 }
		self:draw()
	end,
	painted = function(self)
		self:onPainted()
	end,
	close = function(self)
		self:hide()
	end,
}

function Panel:onMessage(message)
	if message.type == "ready" then
		self:onReady()
		return
	end
	-- The page can still send something that was typed while the panel closed.
	local handler = HANDLERS[message.type] or self.handlers[message.type]
	if handler and self.visible then
		handler(self, message)
	end
end

function Panel:onReady()
	self.ready = true
	if self.visible then
		self:open()
	end
end

function Panel:onFocusChange(focused)
	if focused then
		self.focused = true
		return
	end
	self:finishHiding()
	if self.focused and self.visible then
		self:hide()
	end
end

function Panel:createPage()
	self.ready = false
	local controller = hs.webview.usercontent.new(MESSAGE_PORT):setCallback(function(message)
		self:onMessage(message.body)
	end)
	self.webview = hs.webview
		.new(hs.geometry.rect(0, 0, self.size.w, self.size.h), { developerExtrasEnabled = false }, controller)
		:windowStyle(hs.webview.windowMasks.borderless | hs.webview.windowMasks.nonactivating)
		:allowTextEntry(true)
		:transparent(true)
		:shadow(true)
		:level(hs.drawing.windowLevels.modalPanel)
		:behaviorAsLabels({ "canJoinAllSpaces", "fullScreenAuxiliary", "transient" })
		:windowCallback(function(action, _, state)
			if action == "focusChange" then
				self:onFocusChange(state)
			end
		end)
	self.webview:url("file://" .. hs.configdir .. "/" .. self.name .. "/panel.html")
end

function Panel:deletePage()
	for name in pairs(self.timers) do
		self:stopTimer(name)
	end
	if self.webview then
		self.webview:delete()
		self.webview = nil
	end
	self.ready = false
	self.placed = false
	self.painted = false
end

-- Loads the page ahead of the first opening.
function Panel:preload()
	self:createPage()
end

function Panel:place()
	local screen = hs.screen.mainScreen():frame()
	local width = math.min(self.size.w, screen.w - 2 * SCREEN_MARGIN)
	local height = math.min(self.size.h, screen.h - 2 * SCREEN_MARGIN)
	local top = math.min(screen.h * TOP_SHARE, screen.h - height - SCREEN_MARGIN)
	self.webview:frame(hs.geometry.rect(screen.x + (screen.w - width) / 2, screen.y + top, width, height))
end

-- Puts the panel on screen. Showing it also gives it the keyboard. A page paints
-- only while its window is on screen, so a panel that is not painted yet stays
-- see-through until the page says that the new rows are painted.
function Panel:present()
	if not self.visible or self.placed then
		return
	end
	self.placed = true
	self:place()
	self.webview:alpha(self.painted and 1 or 0)
	self.webview:show()
	self:startTimer("page", PAGE_TIMEOUT, function()
		self:onPainted()
	end)
	self:sendToPage("reportPaint", {})
end

function Panel:onPainted()
	self:stopTimer("page")
	if self.shown then
		return
	end
	self.shown = true
	self.webview:alpha(1)
	self:opened()
end

function Panel:opened() end

-- Clears the search and gives the page the rows for it. done is optional and
-- called after that. A page whose process is gone is replaced instead, and the
-- new one opens the panel when it is ready.
function Panel:resetPage(done)
	self.query = { text = "", seq = self.query.seq + 1 }
	self:sendToPage("open", self:state(), function(ok)
		if not ok and not self.replaced then
			self.replaced = true
			self.focused = false
			self:deletePage()
			self:createPage()
			return
		end
		self.replaced = false
		if done then
			done()
		end
	end)
end

-- Resets the page and shows the panel after that, or right away when the page is
-- painted already.
function Panel:open()
	if self.painted then
		self:resetPage()
		self:present()
		return
	end
	self:startTimer("page", PAGE_TIMEOUT, function()
		self:present()
	end)
	self:resetPage(function()
		self:present()
	end)
end

function Panel:toggle()
	if self.visible then
		self:hide()
		return
	end
	self:finishHiding()
	self.focused = false
	self.origin = Origin.current()
	self:prepare()
	-- Set after the content is ready, so its rows are only drawn by the opening below.
	self.visible = true
	if not self.webview then
		self:createPage()
		return
	end
	if self.ready then
		self:open()
	end
end

-- True when Hammerspoon is the active app, which happens after a click in the panel.
local function hammerspoonIsInFront()
	local app = hs.application.frontmostApplication()
	return app ~= nil and app:bundleID() == hs.processInfo.bundleID
end

-- Takes the panel off the screen. The app from before has the keyboard again.
function Panel:hide()
	self.visible = false
	self.placed = false
	self.shown = false
	self.focused = false
	self:stopTimer("page")
	self:sendToPage("clear", {})
	if not hammerspoonIsInFront() or self.origin:isInFront() then
		self:putAway()
		return
	end
	-- An active app raises its next window when its front one is hidden. So the
	-- panel is only see-through until the other app is active.
	self.webview:alpha(0)
	self:startTimer("hide", HIDE_TIMEOUT, function()
		self:putAway()
	end)
	self.origin:focus()
end

-- Takes the window off the screen, which also takes the keyboard from it.
function Panel:putAway()
	self.webview:hide()
end

-- Hides the panel now when it is still waiting for the other app.
function Panel:finishHiding()
	if self.timers.hide then
		self:stopTimer("hide")
		self:putAway()
	end
end

return Panel
