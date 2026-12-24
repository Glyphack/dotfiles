-- The window with the clipboard history. The page in it draws the list and
-- handles the keys, and this side answers with the items.
--
-- The page gets short titles only. The text of the selected item is sent when it
-- is needed, and pictures are read from disk by the page itself.

local MAX_TITLE = 160
local MAX_PREVIEW = 20000
-- Bytes of a text that are looked at to make its title.
local TITLE_SOURCE_BYTES = 2000
-- Seconds the other app gets to take the keyboard back before the paste.
local PASTE_DELAY = 0.08
-- How often is checked whether the other app is in front, and for how long.
local PASTE_INTERVAL = 0.02
local PASTE_TIMEOUT = 1
-- Place of the V key, for keyboard layouts that have no letter v.
local V_KEY_CODE = 9

local Base = require("ui")
local Tasks = require("tasks")

-- Returns the start of text on one line.
local function titleOf(text)
	local start = text:match("%S.*"):sub(1, TITLE_SOURCE_BYTES)
	return (Base.cut(start:gsub("%s+", " "), MAX_TITLE))
end

local function fileTitleOf(files)
	local name = files[1]:match("([^/]+)/*$") or files[1]
	return #files == 1 and name or name .. " and " .. (#files - 1) .. " more"
end

---@param item clipboard.Item
local function rowOf(item)
	local row = { id = item.id, kind = item.kind, time = item.time, app = item.app }
	if item.kind == "picture" then
		row.title = "Picture " .. item.width .. " × " .. item.height
	elseif item.kind == "files" then
		row.title = fileTitleOf(item.files)
	else
		row.title = titleOf(item.text)
		row.isLink = item.text:find("^%s*https?://%S+%s*$") ~= nil
	end
	return row
end

local Panel = setmetatable({ name = "clipboard", size = hs.geometry.size(820, 500) }, Base)
Panel.__index = Panel

---@param parts { history: table, pictures: table, recorder: table, ocrScript: string }
function Panel.new(parts)
	local self = setmetatable(Base.new(), Panel)
	self.history = parts.history
	self.pictures = parts.pictures
	self.recorder = parts.recorder
	self.ocrScript = parts.ocrScript
	-- true while the script reads a picture
	self.reading = false
	-- rows by item, so they are made once
	self.rows = setmetatable({}, { __mode = "k" })
	self.history:onChange(function()
		if self.visible then
			self:draw()
		end
	end)
	return self
end

function Panel:rowFor(item)
	local row = self.rows[item]
	if not row or row.time ~= item.time then
		row = rowOf(item)
		self.rows[item] = row
	end
	return row
end

-- Returns what the page needs to draw the current query.
function Panel:state()
	local rows = {}
	for index, item in ipairs(self.history:search(self.query.text)) do
		rows[index] = self:rowFor(item)
	end
	return { rows = rows, seq = self.query.seq, folder = self.pictures.folder }
end

---@param ids string[]
function Panel:sendPreview(ids)
	local text = self.history:joinedText(ids)
	local shown, isCut = Base.cut(text, MAX_PREVIEW)
	self:sendToPage("preview", { ids = ids, text = shown, isCut = isCut, length = utf8.len(text) or #text })
end

function Panel:showStatus(text)
	self:sendToPage("showStatus", { text = text })
end

-- Copies one item as it is, and the texts of several items as one text.
---@param ids string[]
function Panel:copy(ids)
	if #ids > 1 then
		hs.pasteboard.setContents(self.history:joinedText(ids))
		return
	end
	self.recorder:copy(self.history:find(ids[1]))
end

-- Pastes the clipboard into the app from before the panel, once that app has the
-- keyboard again. When another app is in front by then, nothing is pasted.
function Panel:pasteWhenBack()
	self:stopTimer("paste")
	local tries = PASTE_TIMEOUT // PASTE_INTERVAL
	self.timers.paste = hs.timer.doEvery(PASTE_INTERVAL, function()
		tries = tries - 1
		if self.origin:isInFront() and not self.webview:isVisible() then
			self:pasteSoon()
			return
		end
		if tries <= 0 then
			self:stopTimer("paste")
		end
	end)
end

function Panel:pasteSoon()
	self:startTimer("paste", PASTE_DELAY, function()
		if self.origin:isInFront() then
			hs.eventtap.keyStroke({ "cmd" }, hs.keycodes.map.v or V_KEY_CODE, 0)
		end
	end)
end

-- Copies the text in a picture. The panel stays open and shows the text.
function Panel:readPicture(id)
	local item = self.history:find(id)
	if not item or self.reading then
		return
	end
	self.recorder:write(item)
	self:showStatus("Reading the text…")
	self.reading = true
	Tasks.run({ path = self.ocrScript }, function(result)
		self.reading = false
		self.recorder:check()
		self:reportOcr(not result.ok and (result.message:match("[^\n]+") or "The picture could not be read"))
	end)
end

-- problem is what went wrong, or false when the text is on the clipboard.
function Panel:reportOcr(problem)
	local message = problem or "Text copied"
	if not self.visible then
		hs.alert.show(message)
		return
	end
	if not problem then
		-- Without a search the new text is the first row, and that one is selected.
		self:resetPage()
	end
	self:showStatus(message)
end

Panel.handlers = {
	preview = function(self, message)
		self:sendPreview(message.ids)
	end,
	paste = function(self, message)
		self:hide()
		self:copy(message.ids)
		self:pasteWhenBack()
	end,
	delete = function(self, message)
		self.history:remove(message.ids)
	end,
	ocr = function(self, message)
		self:readPicture(message.ids[1])
	end,
}

function Panel:prepare()
	self:stopTimer("paste")
	self.recorder:check()
	self.history:dropOld()
end

return Panel
