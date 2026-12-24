-- One search box for open windows, tabs, apps, scripts and bookmarks. Picking a
-- row switches to it, opens it or runs it.

local List = require("launcher.list")
local Panel = require("launcher.panel")

local Launcher = {}

-- Returns the panel, which has toggle to open and close it. scripts is a folder,
-- and the files in it that have a Raycast header are listed.
---@param options { clay: clay.Api, scripts: string }
function Launcher.new(options)
	return Panel.new(List.new(options))
end

return Launcher
