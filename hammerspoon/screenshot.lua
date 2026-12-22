local Screenshot = {}
Screenshot.__index = Screenshot

local SCREENCAPTURE = "/usr/sbin/screencapture"

function Screenshot.new()
	local dir = hs.fs.temporaryDirectory():gsub("/$", "") .. "/screenshots"
	hs.fs.mkdir(dir)
	return setmetatable({ dir = hs.fs.pathToAbsolute(dir), last = nil, task = nil, watcher = nil }, Screenshot)
end

function Screenshot:region()
	self:capture({ "-i" })
end

-- Captures the window that is clicked.
function Screenshot:window()
	self:capture({ "-i", "-w" })
end

function Screenshot:fullScreen()
	local f = hs.mouse.getCurrentScreen():fullFrame()
	self:capture({ string.format("-R%.0f,%.0f,%.0f,%.0f", f.x, f.y, f.w, f.h) })
end

function Screenshot:capture(args)
	local file = self.dir .. "/" .. os.date("%Y-%m-%d_%H-%M-%S") .. ".png"
	table.insert(args, file)
	self.task = hs.task.new(SCREENCAPTURE, function()
		if not hs.fs.attributes(file) then
			return
		end
		self.last = file
		self:copy(file)
	end, args)
	self.task:start()
end

function Screenshot:copy(file)
	local handle = io.open(file, "rb")
	if not handle then
		return
	end
	local png = handle:read("a")
	handle:close()
	hs.pasteboard.writeDataForUTI(nil, "public.png", png)
	hs.alert.show("Screenshot copied")
end

function Screenshot:annotateLast()
	if not self.last then
		hs.alert.show("No screenshot yet")
		return
	end
	local file = self.last
	local savedAt = hs.fs.attributes(file, "modification")
	if self.watcher then
		self.watcher:stop()
	end
	self.watcher = hs.pathwatcher
		.new(self.dir, function()
			local changedAt = hs.fs.attributes(file, "modification")
			if not changedAt or changedAt == savedAt then
				return
			end
			savedAt = changedAt
			self:copy(file)
		end)
		:start()
	hs.urlevent.openURLWithBundle("file://" .. file, "com.apple.Preview")
end

return Screenshot
