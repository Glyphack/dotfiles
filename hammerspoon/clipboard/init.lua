-- Clipboard history with search, picture previews and joining of several texts.
-- Everything copied is kept for two days. Picking an item copies it again and
-- pastes it into the app that is in front.

local History = require("clipboard.history")
local Panel = require("clipboard.panel")
local Pictures = require("clipboard.pictures")
local Recorder = require("clipboard.recorder")

local FOLDER = os.getenv("HOME") .. "/Library/Application Support/Hammerspoon Clipboard"

local Clipboard = {}

---@class clipboard.Options
---@field ocrScript string path of a script that replaces the picture on the clipboard with its text

-- Starts recording and returns the panel, which has toggle to open and close it.
---@param options clipboard.Options
function Clipboard.new(options)
	local pictures = Pictures.new(FOLDER)
	local history = History.new(FOLDER, pictures)
	local recorder = Recorder.new({ history = history, pictures = pictures })
	recorder:start()
	return Panel.new({
		history = history,
		pictures = pictures,
		recorder = recorder,
		ocrScript = options.ocrScript,
	})
end

return Clipboard
