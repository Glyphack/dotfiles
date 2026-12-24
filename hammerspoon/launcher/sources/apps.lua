-- Lists the apps that were installed when Hammerspoon started.

-- Prints the path of every app in these folders and in the folders directly inside
-- them, such as Utilities. The folder with Finder otherwise holds only background
-- helpers, so Finder is named itself.
local FIND_APPS = "find /Applications ~/Applications /System/Applications /System/Library/CoreServices/Applications"
	.. " /System/Library/CoreServices/Finder.app -maxdepth 2 -name '[^.]*.app' -prune"

local log = hs.logger.new("launcher.apps", "info")

local AppSource = {}
AppSource.__index = AppSource

function AppSource.new()
	return setmetatable({
		-- choices of all apps, nil until the first load
		choices = nil,
	}, AppSource)
end

local function choiceFor(path)
	-- Some apps are links to where macOS keeps them, and the icon of a link has an arrow.
	local realPath = hs.fs.pathToAbsolute(path) or path
	return {
		id = "app:" .. path,
		kind = "app",
		label = "App",
		text = path:match("([^/]+)%.app$"),
		detail = "",
		matchDetail = "",
		image = hs.image.iconForFile(realPath),
		appPath = realPath,
		launchPath = path,
	}
end

local function findApps()
	local choices = {}
	for path in hs.execute(FIND_APPS):gmatch("[^\n]+") do
		table.insert(choices, choiceFor(path))
	end
	table.sort(choices, function(a, b)
		return a.text:lower() < b.text:lower()
	end)
	return choices
end

function AppSource:load(done)
	self.choices = self.choices or findApps()
	done(self.choices)
end

function AppSource:pick(choice)
	if not hs.application.launchOrFocus(choice.launchPath) then
		log.w("could not open " .. choice.launchPath)
	end
end

return AppSource
