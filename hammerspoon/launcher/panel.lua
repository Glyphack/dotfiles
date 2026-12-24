-- Panel that draws the launcher's list as a web page: open
-- windows, browser and terminal tabs, apps and the user's own items.
--
-- The page only draws. It sends what was typed, and gets back the rows for it.
-- A row with arguments has fields, and their values come with the pick.
-- Every icon is sent to the page once and kept there.

local MAX_MATCHES = 80
-- Most bookmarks drawn before something is typed, so opening stays fast.
local MAX_BROWSED_BOOKMARKS = 50
local MAX_TITLE = 300

-- Icons are shown at half this size, which is sharp on a Retina screen.
local ICON_SIZE = { w = 64, h = 64 }
-- Icons sent together with the rows. The others follow one by one.
local ICONS_WITH_ROWS = 10
local ICON_INTERVAL = 0.01
-- Seconds after a change of the screens until macOS has moved the windows.
local SCREEN_CHANGE_DELAY = 1

local Base = require("ui")

-- Icons gives images a key and remembers which ones the page has.
local Icons = {}
Icons.__index = Icons

function Icons.new()
	return setmetatable({
		-- key by image, forgotten when the image is no longer in the list
		keys = setmetatable({}, { __mode = "k" }),
		count = 0,
		-- images the page does not have yet, first needed first
		queue = {},
	}, Icons)
end

-- Returns the key of image and queues the image when it is new.
function Icons:keyOf(image)
	if not image then
		return nil
	end
	if not self.keys[image] then
		self.count = self.count + 1
		self.keys[image] = "i" .. self.count
		table.insert(self.queue, image)
	end
	return self.keys[image]
end

-- Takes up to limit images from the queue. Returns data URLs by key, or nil
-- when the queue is empty.
function Icons:take(limit)
	if #self.queue == 0 then
		return nil
	end
	local urls = {}
	for _ = 1, math.min(limit, #self.queue) do
		local image = table.remove(self.queue, 1)
		urls[self.keys[image]] = image:copy():setSize(ICON_SIZE):encodeAsURLString(true, "PNG")
	end
	return urls
end

-- Cuts text to limit characters. A missing text is an empty one.
local function tidy(text, limit)
	return (Base.cut(text or "", limit))
end

local Panel = setmetatable({ name = "launcher", size = hs.geometry.size(760, 484) }, Base)
Panel.__index = Panel

---@param list table the list that is drawn
function Panel.new(list)
	local self = setmetatable(Base.new(), Panel)
	self.list = list
	-- Sources often answer together, and are then drawn once.
	list.changed = function()
		if not self.visible then
			return
		end
		self:startTimer("draw", 0, function()
			if self.visible then
				self:draw()
			end
		end)
	end
	self.screenWatcher = hs.screen.watcher.new(function()
		self:moveAside()
		self:startTimer("aside", SCREEN_CHANGE_DELAY, function()
			self:moveAside()
		end)
	end):start()
	return self
end

function Panel:rowOf(choice)
	return {
		id = choice.id,
		kind = choice.kind,
		label = tidy(choice.label, MAX_TITLE),
		title = tidy(choice.text, MAX_TITLE),
		detail = tidy(choice.detail, MAX_TITLE),
		icon = self.icons:keyOf(choice.image),
		emoji = choice.emoji,
		pageIcon = choice.pageIcon == true,
		fields = choice.arguments,
	}
end

-- Returns the choices to draw for the current query, best first.
function Panel:drawnChoices()
	local results = self.list:results(self.query.text)
	if self.query.text ~= "" then
		return { table.unpack(results, 1, MAX_MATCHES) }
	end
	local drawn, bookmarks = {}, 0
	for _, choice in ipairs(results) do
		local isBookmark = choice.kind == "bookmark"
		bookmarks = bookmarks + (isBookmark and 1 or 0)
		if not isBookmark or bookmarks <= MAX_BROWSED_BOOKMARKS then
			table.insert(drawn, choice)
		end
	end
	return drawn
end

-- Returns what the page needs to draw the current query. The icons that are not
-- in it follow later.
function Panel:state()
	local rows = {}
	for index, choice in ipairs(self:drawnChoices()) do
		rows[index] = self:rowOf(choice)
	end
	local icons = self.icons:take(ICONS_WITH_ROWS)
	self:sendIconsLater()
	return {
		rows = rows,
		icons = icons,
		seq = self.query.seq,
	}
end

-- Sends the queued icons one at a time, so typing stays smooth.
function Panel:sendIconsLater()
	if self.timers.icons or #self.icons.queue == 0 then
		return
	end
	self:startTimer("icons", ICON_INTERVAL, function()
		local urls = self.icons:take(1)
		if urls then
			self:sendToPage("addIcons", urls)
			self:sendIconsLater()
		end
	end)
end

Panel.handlers = {
	pick = function(self, message)
		self:pick(message.id, message.values)
	end,
}

function Panel:createPage()
	self.icons = Icons.new()
	Base.createPage(self)
end

-- Loads the page and the list ahead of the first opening.
function Panel:preload()
	self:createPage()
	self.list:refreshWindows()
	self.list:refreshOthers()
end

function Panel:onReady()
	Base.onReady(self)
	if not self.visible then
		self:park()
	end
end

function Panel:onMessage(message)
	if message.type == "painted" then
		self.painted = true
	end
	Base.onMessage(self, message)
end

-- Moves the closed panel past the right edge of all screens, except for one
-- point. A see-through window still catches clicks, so it must not cover
-- anything, and a page whose window is completely off screen is not painted.
function Panel:moveAside()
	if self.visible or not self.webview then
		return
	end
	local corner = { x = -math.huge, y = 0 }
	for _, screen in ipairs(hs.screen.allScreens()) do
		local frame = screen:fullFrame()
		if frame.x + frame.w > corner.x then
			corner = { x = frame.x + frame.w, y = frame.y + frame.h }
		end
	end
	self.webview:topLeft({ x = corner.x - 1, y = corner.y - 1 })
end

-- Keeps the closed panel painted with an empty search, so that opening it only
-- has to move it. It does not take the keyboard.
function Panel:park()
	self.painted = false
	self.webview:alpha(0)
	self:moveAside()
	self.webview:orderAbove()
	self.list:ignoreWindow(self.webview:hswindow())
	self:resetPage()
	self:sendToPage("reportPaint", {})
end

function Panel:putAway()
	Base.putAway(self)
	self:park()
end

function Panel:prepare()
	self.list:refreshWindows()
end

function Panel:opened()
	self.list:refreshOthers()
end

-- values are what was filled in for the arguments of the choice, in order.
function Panel:pick(id, values)
	local entry = self.list:find(id)
	-- The list changed a moment ago. The page draws the new one by itself.
	if not entry then
		return
	end
	self:hide()
	-- The window the user came from is in front already.
	local window = self.origin.window
	local windowId = entry.choice.windowId
	if windowId and window and window:id() == windowId then
		return
	end
	entry.source:pick(entry.choice, values)
end

return Panel
