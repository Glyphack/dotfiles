-- Lists the bookmarks of Clay's bookmark chooser.

local BookmarkSource = {}
BookmarkSource.__index = BookmarkSource

---@param chooser table Clay's bookmark chooser
function BookmarkSource.new(chooser)
	return setmetatable({ chooser = chooser }, BookmarkSource)
end

-- Returns the folder of a bookmark, with the site after it when the address has one.
local function detailOf(bookmark)
	local site = bookmark.url:match("^%a[%w+.-]*://([^/?#]+)")
	return site and bookmark.subText .. " · " .. site:gsub("^www%.", "") or bookmark.subText
end

local function choiceFor(bookmark, index)
	local detail = detailOf(bookmark)
	return {
		id = "bookmark:" .. index,
		kind = "bookmark",
		label = "Bookmark",
		text = bookmark.text ~= "" and bookmark.text or bookmark.url,
		detail = detail,
		matchDetail = detail,
		image = bookmark.image,
		pageIcon = bookmark.pageIcon,
		url = bookmark.url,
		target = bookmark,
	}
end

function BookmarkSource:load(done)
	local choices = {}
	for index, bookmark in ipairs(self.chooser:load()) do
		choices[index] = choiceFor(bookmark, index)
	end
	done(choices)
end

function BookmarkSource:pick(choice)
	self.chooser:open(choice.target)
end

return BookmarkSource
