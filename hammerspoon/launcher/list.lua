-- The one list of windows, tabs, apps, scripts and bookmarks. It asks its sources
-- for their choices, ranks them for a query and opens the picked one.

local AppSource = require("launcher.sources.apps")
local BookmarkSource = require("launcher.sources.bookmarks")
local ClaySource = require("launcher.sources.clay")
local ScriptSource = require("launcher.sources.scripts")
local rank = require("launcher.rank")

-- Order of the kinds among equally good matches. The window the user is in goes
-- after them, because opening it changes nothing. There can be hundreds of
-- bookmarks, so they go last.
local MATCH_ORDER = { window = 1, app = 2, tab = 3, script = 4, bookmark = 6 }
local CURRENT_WINDOW_ORDER = 5

local function orderOf(choice)
	return choice.isCurrent and CURRENT_WINDOW_ORDER or MATCH_ORDER[choice.kind]
end

local List = {}
List.__index = List

---@param options { clay: clay.Api, scripts: string }
function List.new(options)
	local clay = options.clay
	local self = setmetatable({
		windows = nil,
		bookmarks = BookmarkSource.new(clay.bookmarkChooser),
		-- in the order they are listed before anything is typed, bookmarks last
		sources = {},
		-- latest choices of each source, by source
		loaded = {},
		-- the load of each source that answers are accepted from, by source
		latest = {},
		-- called after every change of the list
		changed = function() end,
	}, List)
	for _, source in ipairs(clay.windowChooser.sources) do
		local wrapped = ClaySource.new(source)
		table.insert(self.sources, wrapped)
		if source == clay.windowChooser.windows then
			self.windows = wrapped
		end
	end
	table.insert(self.sources, AppSource.new())
	table.insert(self.sources, ScriptSource.new(options.scripts))
	table.insert(self.sources, self.bookmarks)
	return self
end

-- Leaves a window that shows this list out of it.
function List:ignoreWindow(win)
	self.windows.ignoredIds[win:id()] = true
end

-- Paths of the apps that have a window in the list.
function List:appsWithWindow()
	local paths = {}
	for _, window in ipairs(self.loaded[self.windows] or {}) do
		if window.appPath then
			paths[window.appPath] = true
		end
	end
	return paths
end

local function pageOf(address)
	return (address:gsub("#.*$", ""):gsub("/$", ""))
end

function List:bookmarksByPage()
	local byPage = {}
	for _, bookmark in ipairs(self.loaded[self.bookmarks] or {}) do
		byPage[pageOf(bookmark.url)] = bookmark
	end
	return byPage
end

-- Returns choice. A tab with a bookmarked page is returned as a copy that is also
-- found by what the bookmark is found by. An open tab is then never a worse match
-- than its bookmark.
local function withBookmark(choice, byPage)
	local bookmark = choice.kind == "tab" and choice.url and byPage[pageOf(choice.url)]
	if not bookmark then
		return choice
	end
	local copy = {}
	for key, value in pairs(choice) do
		copy[key] = value
	end
	copy.keywords = { bookmark.text }
	copy.matchDetail = choice.matchDetail .. " " .. bookmark.matchDetail
	return copy
end

-- Returns the whole list in browsing order, with { choice, source } by id. An
-- app that has a window is left out, its windows stand for it.
function List:combined()
	local list = { choices = {}, byId = {} }
	local withWindow = self:appsWithWindow()
	local byPage = self:bookmarksByPage()
	for _, source in ipairs(self.sources) do
		for _, choice in ipairs(self.loaded[source] or {}) do
			if choice.kind ~= "app" or not withWindow[choice.appPath] then
				choice = withBookmark(choice, byPage)
				list.byId[choice.id] = { choice = choice, source = source }
				table.insert(list.choices, choice)
			end
		end
	end
	return list
end

-- Asks a source for its choices. The old ones stay until the new ones arrive,
-- and answers to earlier calls are dropped.
function List:refreshSource(source)
	local load = {}
	self.latest[source] = load
	source:load(function(choices)
		if load ~= self.latest[source] then
			return
		end
		self.loaded[source] = choices
		self.changed()
	end)
end

-- Fast enough to do before the panel opens.
function List:refreshWindows()
	self:refreshSource(self.windows)
end

-- Refreshes everything but the windows. This reads files and starts programs.
function List:refreshOthers()
	for _, source in ipairs(self.sources) do
		if source ~= self.windows then
			self:refreshSource(source)
		end
	end
end

-- Returns the choices for query, best first.
function List:results(query)
	return rank(self:combined().choices, query, orderOf)
end

-- Returns the listed choice with this id and its source as { choice, source }, or
-- nil when it is not in the list.
function List:find(id)
	return self:combined().byId[id]
end

return List
