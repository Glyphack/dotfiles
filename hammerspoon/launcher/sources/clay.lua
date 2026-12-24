-- Lists the windows, browser tabs and WezTerm tabs that Clay finds.

-- Returns the site and path of an address, without what follows them.
local function siteAndPath(address)
	return (address:gsub("^%a+://", ""):gsub("^www%.", ""):gsub("[?#].*$", ""))
end

local function windowChoice(window, appName)
	return {
		id = "window:" .. window.windowId,
		kind = "window",
		text = window.text,
		detail = appName,
		matchDetail = "",
		keywords = { appName },
		appPath = window.appPath,
		windowId = window.windowId,
		isCurrent = window.isCurrent,
	}
end

local function browserTabChoice(tab, bundleId)
	return {
		id = string.format("tab:%s:%s:%d", bundleId, tab.windowId, tab.tabIndex),
		kind = "tab",
		text = tab.text ~= "" and tab.text or tab.url,
		detail = tab.url:gsub("^https?://", ""):gsub("^www%.", ""):gsub("/$", ""),
		matchDetail = siteAndPath(tab.url),
		pageIcon = tab.pageIcon,
		url = tab.url,
	}
end

local function wezTermTabChoice(tab, detail)
	return {
		id = "wezterm:" .. tab.paneId,
		kind = "tab",
		text = tab.workspace .. " - " .. tab.title,
		detail = detail,
		matchDetail = detail:gsub(" · %d+ panes$", ""),
		keywords = { tab.title },
	}
end

-- Returns the index of the window the user was in, or nil when there is none.
-- When the focused window is not listed, it is the last focused one that is.
local function currentIndex(windows)
	for index, window in ipairs(windows) do
		if window.isCurrent then
			return index
		end
	end
	return hs.window.focusedWindow() and 1
end

-- The current window goes second, so the first choice is the window used before it.
local function moveCurrentSecond(windows)
	local index = currentIndex(windows)
	if not index then
		return
	end
	local current = table.remove(windows, index)
	current.isCurrent = true
	current.label = "Current window"
	table.insert(windows, math.min(2, #windows + 1), current)
end

local ClaySource = {}
ClaySource.__index = ClaySource

---@param source table one of the sources of Clay's window chooser
function ClaySource.new(source)
	return setmetatable({
		source = source,
		-- ids of windows that are left out
		ignoredIds = {},
	}, ClaySource)
end

function ClaySource:choiceFrom(found)
	-- The line under a title is what the choice is, and then what tells it apart.
	local label, detail = found.subText:match("^(.-) · (.*)$")
	local choice
	if found.paneId then
		choice = wezTermTabChoice(found, detail)
	elseif found.isTab then
		choice = browserTabChoice(found, self.source.bundleId)
	else
		choice = windowChoice(found, detail)
	end
	choice.label = label
	choice.image = found.image
	choice.target = found
	return choice
end

function ClaySource:load(done)
	self.source:load(function(found)
		local choices = {}
		for _, item in ipairs(found) do
			local choice = self:choiceFrom(item)
			if not choice.windowId or not self.ignoredIds[choice.windowId] then
				table.insert(choices, choice)
			end
		end
		if choices[1] and choices[1].kind == "window" then
			moveCurrentSecond(choices)
		end
		done(choices)
	end)
end

function ClaySource:pick(choice)
	self.source:focus(choice.target)
end

return ClaySource
