-- Shows and hides the small floating notes app made by floating-notes/build.sh.

local Tasks = require("tasks")
local log = hs.logger.new("floatingNotes", "info")

local APP_NAME = "Notes Obsidian"
local APP_PATH = os.getenv("HOME") .. "/Applications/" .. APP_NAME .. ".app"
local BUNDLE_ID = "com.glyphack.notes.obsidian"
-- Started without its data folder, the app replaces its own process to add it.
-- Hammerspoon then cannot see its windows.
local APP_ARGS = {
	"--user-data-dir=" .. os.getenv("HOME") .. "/Library/Application Support/notes-obsidian",
	"--use-mock-keychain",
}
local SIZE = { w = 480, h = 560 }
local MARGIN = { right = 40, top = 100 }
local WINDOW_POLL_SECONDS = 0.05
local WINDOW_TIMEOUT_SECONDS = 15

local NotesApp = {
	-- timer that runs until the started app has a window
	waiting = nil,
}

function NotesApp:window()
	local app = hs.application.applicationsForBundleID(BUNDLE_ID)[1]
	return app and app:mainWindow() or app and app:allWindows()[1]
end

function NotesApp:settingsKey(screen)
	return "floatingNotes." .. BUNDLE_ID .. "." .. screen:getUUID()
end

function NotesApp:rememberFrame(win)
	local screen = win:screen()
	-- A window that is outside every screen has none.
	if not screen then
		return
	end
	hs.settings.set(self:settingsKey(screen), win:frame().table)
end

function NotesApp:frameOn(screen)
	local area = screen:frame()
	local saved = hs.settings.get(self:settingsKey(screen))
	if saved then
		-- The screen can be smaller than when the window was last on it.
		return hs.geometry(saved):fit(area)
	end
	return hs.geometry.rect(area.x + area.w - SIZE.w - MARGIN.right, area.y + MARGIN.top, SIZE.w, SIZE.h)
end

function NotesApp:show(win, screen)
	win:application():unhide()
	win:setFrame(self:frameOn(screen), 0)
	win:focus()
end

function NotesApp:launch(screen)
	local args = { "-a", APP_PATH, "--args", table.unpack(APP_ARGS) }
	Tasks.run({ path = "/usr/bin/open", args = args }, function(result)
		if not result.ok then
			hs.alert.show("Could not open " .. APP_NAME .. ". If it is missing, run scripts/setup.sh")
		end
	end)

	local deadline = hs.timer.secondsSinceEpoch() + WINDOW_TIMEOUT_SECONDS
	self.waiting = hs.timer.waitUntil(function()
		return self:window() ~= nil or hs.timer.secondsSinceEpoch() > deadline
	end, function()
		self.waiting = nil
		local win = self:window()
		if not win then
			log.e(APP_NAME .. " opened no window")
			return
		end
		self:show(win, screen)
	end, WINDOW_POLL_SECONDS)
end

-- Hides the window when it has the focus, otherwise brings it to the screen
-- that is in use.
function NotesApp:toggle()
	if self.waiting then
		return
	end

	local screen = hs.screen.mainScreen()
	local win = self:window()
	if not win then
		self:launch(screen)
		return
	end

	self:rememberFrame(win)
	if hs.window.focusedWindow() == win then
		win:application():hide()
		return
	end
	self:show(win, screen)
end

return NotesApp
