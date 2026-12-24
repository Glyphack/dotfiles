-- The files of copied pictures: the full picture as PNG and a small one for the list.

local Tasks = require("tasks")

local THUMBNAIL_PIXELS = "96"
local SHELL = "/bin/sh"
-- Arguments: the copied data, the PNG to make and the thumbnail to make. The
-- data has the PNG's own path when it is a PNG already.
local CONVERT = [[
set -e
if [ "$1" != "$2" ]; then
	/usr/bin/sips -s format png "$1" --out "$2"
	rm "$1"
fi
# A picture that is too thin to make smaller is its own thumbnail.
/usr/bin/sips -Z "$4" "$2" --out "$3" || cp "$2" "$3"
]]

local log = hs.logger.new("clipboard", "info")

local Pictures = {}
Pictures.__index = Pictures

function Pictures.new(folder)
	local self = setmetatable({
		folder = folder .. "/pictures",
		-- true by id for the pictures that are being saved
		saving = {},
	}, Pictures)
	if not hs.fs.attributes(self.folder) then
		hs.execute(string.format("/bin/mkdir -p %q && /bin/chmod 700 %q", self.folder, folder))
	end
	return self
end

function Pictures:pathOf(id)
	return self.folder .. "/" .. id .. ".png"
end

function Pictures:thumbnailOf(id)
	return self.folder .. "/" .. id .. ".small.png"
end

function Pictures:rawOf(id)
	return self.folder .. "/" .. id .. ".raw"
end

function Pictures:has(id)
	return hs.fs.attributes(self:pathOf(id), "size") ~= nil
end

function Pictures:delete(id)
	os.remove(self:pathOf(id))
	os.remove(self:thumbnailOf(id))
	os.remove(self:rawOf(id))
end

-- Deletes the files of all pictures that are not in items.
---@param items clipboard.Item[]
function Pictures:keepOnly(items)
	local kept = {}
	for _, item in ipairs(items) do
		kept[item.id] = item.kind == "picture"
	end
	local unused = {}
	for name in hs.fs.dir(self.folder) do
		local id = name:match("^(%x+)%.")
		if id and not kept[id] then
			table.insert(unused, id)
		end
	end
	for _, id in ipairs(unused) do
		self:delete(id)
	end
end

function Pictures:read(id)
	local file = assert(io.open(self:pathOf(id), "rb"))
	local data = file:read("a")
	file:close()
	return data
end

-- Reads the size in pixels from the start of the PNG.
function Pictures:sizeOf(id)
	local file = assert(io.open(self:pathOf(id), "rb"))
	local header = file:read(24)
	file:close()
	local width, height = string.unpack(">I4I4", header, 17)
	return { width = width, height = height }
end

-- Saves a copied picture in the background. done gets its size, and is not
-- called when the picture could not be saved.
---@param picture { id: string, data: string, isPng: boolean }
function Pictures:save(picture, done)
	local id = picture.id
	if self.saving[id] then
		return
	end
	local source = picture.isPng and self:pathOf(id) or self:rawOf(id)
	local file, err = io.open(source, "wb")
	if not file then
		log.ef("picture not saved: %s", err)
		return
	end
	file:write(picture.data)
	file:close()
	self.saving[id] = true
	Tasks.run({
		path = SHELL,
		args = { "-c", CONVERT, "sh", source, self:pathOf(id), self:thumbnailOf(id), THUMBNAIL_PIXELS },
	}, function(result)
		self.saving[id] = nil
		if not result.ok then
			log.ef("picture not saved: %s", result.message)
			self:delete(id)
			return
		end
		done(self:sizeOf(id))
	end)
end

return Pictures
