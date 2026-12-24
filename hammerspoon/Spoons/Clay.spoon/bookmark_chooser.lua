local json = require("hs.json")
local FuzzyChooser = dofile(hs.spoons.resourcePath("fuzzy_chooser.lua"))
local Favicons = dofile(hs.spoons.resourcePath("favicons.lua"))

local APP_SUPPORT_DIR = os.getenv("HOME") .. "/Library/Application Support"
local ROOT_KEYS = { "bookmark_bar", "other", "synced" }

local log = hs.logger.new("clay.bookmarks", "info")

local function browser(bundleId, profileFolder)
	local profileDir = APP_SUPPORT_DIR .. "/" .. profileFolder
	return {
		bundleId = bundleId,
		path = profileDir .. "/Bookmarks",
		favicons = Favicons.new(profileDir),
	}
end

-- The first of these that has a Bookmarks file is used.
local BROWSERS = {
	browser("com.brave.Browser", "BraveSoftware/Brave-Browser/Default"),
	browser("com.google.Chrome", "Google/Chrome/Default"),
}

local BookmarkChooser = {
	chooser = nil,
	clay = nil,
	-- the bookmarks read last, and the version of the file they are from
	choices = {},
	version = nil,
}

function BookmarkChooser:init(clay)
	self.clay = clay
end

-- Adds a choice for every bookmark in node and the folders in it. source holds
-- the bundle id and the icon of the browser.
local function collectBookmarks(node, folderPath, source, choices)
	for _, child in ipairs(node.children or {}) do
		if child.type == "url" then
			table.insert(choices, {
				text = child.name,
				subText = folderPath,
				image = source.icon,
				url = child.url,
				bundleId = source.bundleId,
			})
		elseif child.type == "folder" then
			local childPath = folderPath == "" and child.name or (folderPath .. " / " .. child.name)
			collectBookmarks(child, childPath, source, choices)
		end
	end
end

-- Returns the browser to list and the version of its file, or nil when no
-- browser has one.
local function currentBrowser()
	for _, candidate in ipairs(BROWSERS) do
		local file = hs.fs.attributes(candidate.path)
		if file then
			return candidate, candidate.path .. ":" .. file.modification .. ":" .. file.size
		end
	end
	return nil
end

-- Returns the bookmarks in the file of a browser, or nil when it cannot be read.
local function readBookmarks(from)
	local file = io.open(from.path, "r")
	if not file then
		return nil
	end
	local contents = file:read("*a")
	file:close()
	local data = json.decode(contents)
	if not data or not data.roots then
		return nil
	end
	local choices = {}
	local source = { bundleId = from.bundleId, icon = hs.image.imageFromAppBundle(from.bundleId) }
	for _, key in ipairs(ROOT_KEYS) do
		local root = data.roots[key]
		if root then
			collectBookmarks(root, root.name or "", source, choices)
		end
	end
	from.favicons:setImages(choices)
	for _, choice in ipairs(choices) do
		choice.pageIcon = choice.image ~= source.icon
	end
	return choices
end

-- Returns the bookmarks. It is the same table until the file changes.
function BookmarkChooser:load()
	local from, version = currentBrowser()
	if not from then
		return {}
	end
	if version == self.version then
		return self.choices
	end
	local choices = readBookmarks(from)
	if not choices then
		log.e("could not read " .. from.path)
		return self.choices
	end
	self.choices, self.version = choices, version
	return choices
end

-- Returns the URL of the bookmark called name, or nil and shows an alert when no bookmark has that name.
function BookmarkChooser:bookmarkToURL(name)
	for _, bookmark in ipairs(self:load()) do
		if bookmark.text == name then
			return bookmark.url
		end
	end
	hs.alert.show("No bookmark named " .. name)
	return nil
end

function BookmarkChooser:open(choice)
	self.clay.focus.launchOrFocusOrRotate({ app = choice.bundleId, url = choice.url })
end

function BookmarkChooser:show()
	self.chooser:show()
end

function BookmarkChooser:toggle()
	self.chooser:toggle()
end

BookmarkChooser.chooser = FuzzyChooser.new("Bookmark", function()
	local choices = BookmarkChooser:load()
	if #choices == 0 then
		hs.alert.show("No bookmarks found")
	end
	return choices
end, function(choice)
	BookmarkChooser:open(choice)
end)

return BookmarkChooser
