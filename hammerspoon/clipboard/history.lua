-- The copied items, newest first, and the file they are kept in.
--
-- The file has one item per line as JSON. A new item is added to the end, so
-- copying never writes the whole file again. When an item is in the file more
-- than once, the last line counts.

local MAX_AGE_SECONDS = 2 * 24 * 60 * 60
local MAX_ITEMS = 1000
local CLEAN_INTERVAL_SECONDS = 60 * 60
local FILE_NAME = "history.jsonl"

local log = hs.logger.new("clipboard", "info")

---@class clipboard.Item
---@field id string hash of the content, so the same content is never listed twice
---@field kind "text"|"files"|"picture"
---@field time number when it was last copied, in seconds
---@field app string? name of the app it was copied in
---@field text string? the text, or the paths of the files with one on each line
---@field files string[]? paths
---@field width integer? of a picture, in pixels
---@field height integer?

local History = {}
History.__index = History

function History.new(folder, pictures)
	local self = setmetatable({
		path = folder .. "/" .. FILE_NAME,
		pictures = pictures,
		---@type clipboard.Item[]
		items = {},
		-- text in lower case by item, made when it is first searched
		lowered = setmetatable({}, { __mode = "k" }),
		listener = nil,
	}, History)
	self:load()
	self.cleanTimer = hs.timer.doEvery(CLEAN_INTERVAL_SECONDS, function()
		self:dropOld()
	end)
	return self
end

-- Sets the function that is called after every change. There has to be one
-- before the first change.
function History:onChange(listener)
	self.listener = listener
end

local function isTooOld(item)
	return item.time < hs.timer.secondsSinceEpoch() - MAX_AGE_SECONDS
end

function History:isUsable(item)
	return not isTooOld(item) and (item.kind ~= "picture" or self.pictures:has(item.id))
end

function History:load()
	local file = io.open(self.path, "r")
	if not file then
		self.pictures:keepOnly(self.items)
		return
	end
	local byId, lines = {}, 0
	for line in file:lines() do
		lines = lines + 1
		local ok, item = pcall(hs.json.decode, line)
		if ok and item and self:isUsable(item) then
			byId[item.id] = item
		end
	end
	file:close()
	for _, item in pairs(byId) do
		table.insert(self.items, item)
	end
	table.sort(self.items, function(a, b)
		return a.time > b.time
	end)
	self.pictures:keepOnly(self.items)
	if lines ~= #self.items then
		self:save()
	end
end

-- Writes the whole file. The old one stays in place until the new one is complete.
function History:save()
	local temporary = self.path .. ".new"
	local file, err = io.open(temporary, "w")
	if not file then
		log.ef("history not saved: %s", err)
		return
	end
	for index = #self.items, 1, -1 do
		file:write(hs.json.encode(self.items[index]), "\n")
	end
	file:close()
	os.rename(temporary, self.path)
end

-- Adds item to the end of the file.
function History:append(item)
	local file, err = io.open(self.path, "a")
	if not file then
		log.ef("item not saved: %s", err)
		return
	end
	file:write(hs.json.encode(item), "\n")
	file:close()
end

function History:indexOf(id)
	for index, item in ipairs(self.items) do
		if item.id == id then
			return index
		end
	end
	return nil
end

function History:find(id)
	return self.items[self:indexOf(id)]
end

-- Adds item at the place its time gives it. The same content from before is replaced.
---@param item clipboard.Item
function History:add(item)
	local old = self:indexOf(item.id)
	if old then
		table.remove(self.items, old)
	end
	local index = 1
	while self.items[index] and self.items[index].time > item.time do
		index = index + 1
	end
	table.insert(self.items, index, item)
	self:append(item)
	self.listener()
end

-- Removes the items for which shouldRemove returns true.
function History:removeWhere(shouldRemove)
	local kept, removed = {}, {}
	for _, item in ipairs(self.items) do
		table.insert(shouldRemove(item) and removed or kept, item)
	end
	if #removed == 0 then
		return
	end
	self.items = kept
	self:save()
	for _, item in ipairs(removed) do
		if item.kind == "picture" then
			self.pictures:delete(item.id)
		end
	end
	self.listener()
end

---@param ids string[]
function History:remove(ids)
	self:removeWhere(function(item)
		return hs.fnutils.contains(ids, item.id)
	end)
end

-- Removes the items that are too old, and the oldest ones when there are too many.
function History:dropOld()
	local count = 0
	self:removeWhere(function(item)
		count = count + 1
		return count > MAX_ITEMS or isTooOld(item)
	end)
end

-- Returns text in lower case, also for letters outside English.
local function lower(text)
	if not text:find("[\x80-\xFF]") then
		return text:lower()
	end
	return hs.styledtext.new(text):lower():getString()
end

function History:loweredText(item)
	if not self.lowered[item] then
		local text = item.text or ("picture image " .. item.width .. "x" .. item.height)
		self.lowered[item] = lower(text .. "\n" .. (item.app or ""))
	end
	return self.lowered[item]
end

-- Returns the items that have every word of query in their text or app name.
---@return clipboard.Item[]
function History:search(query)
	local words = {}
	for word in lower(query):gmatch("%S+") do
		table.insert(words, word)
	end
	if #words == 0 then
		return self.items
	end
	return hs.fnutils.ifilter(self.items, function(item)
		local text = self:loweredText(item)
		return hs.fnutils.every(words, function(word)
			return text:find(word, 1, true)
		end)
	end)
end

-- Returns the texts of these items as one text, in the order of ids.
---@param ids string[]
function History:joinedText(ids)
	local texts = {}
	for _, id in ipairs(ids) do
		local item = self:find(id)
		if item and item.text then
			table.insert(texts, item.text)
		end
	end
	return table.concat(texts, " ")
end

return History
