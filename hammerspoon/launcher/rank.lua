local fzy = require("fzy")

-- How well a query matches a choice, best first.
local EXACT = 1
local TITLE_START = 2
local WORD_START = 3
local INITIALS = 4
local INSIDE = 5
local DETAIL = 6
local FUZZY = 7

-- Score of a word equal to the whole title, above every score of a partial match.
local MAX_SCORE = 1000

-- True when a word of text starts at position.
local function startsWord(text, position)
	local before = text:sub(position - 1, position - 1)
	-- Bytes above 127 are parts of letters outside ASCII.
	if not before:match("[%w\128-\255]") then
		return true
	end
	return before:match("%l") ~= nil and text:sub(position, position):match("%u") ~= nil
end

-- Returns the first letter of every word in text, in lower case.
local function initialsOf(text)
	local initials = {}
	for position, char in text:gmatch("()(%w)") do
		if startsWord(text, position) then
			table.insert(initials, char:lower())
		end
	end
	return table.concat(initials)
end

-- SearchText is the text of a choice a query is matched against.
local SearchText = {}
SearchText.__index = SearchText

-- A choice is found by its text and its optional keywords list, which count as
-- titles, and by its matchDetail.
function SearchText.new(choice)
	local self = setmetatable({ titles = {}, detail = choice.matchDetail:lower() }, SearchText)
	self:addTitle(choice.text)
	for _, keyword in ipairs(choice.keywords or {}) do
		self:addTitle(keyword)
	end
	return self
end

function SearchText:addTitle(text)
	text = text:sub(1, fzy.get_max_length())
	table.insert(self.titles, { text = text, lower = text:lower(), initials = initialsOf(text) })
end

-- Returns how well word is contained in a title, or nil when it is not. The
-- initials of a title have to start with word, and a title of one word has none.
local function tierIn(title, word)
	local byInitials = #title.initials > 1 and title.initials:sub(1, #word) == word and INITIALS or nil
	local position = title.lower:find(word, 1, true)
	if not position then
		return byInitials
	end
	if position == 1 then
		return TITLE_START
	end
	while position do
		if startsWord(title.text, position) then
			return WORD_START
		end
		position = title.lower:find(word, position + 1, true)
	end
	return byInitials or INSIDE
end

local function scoreIn(title, word)
	if title.initials == word then
		return MAX_SCORE
	end
	return math.max(-MAX_SCORE, math.min(MAX_SCORE, fzy.score(word, title.text)))
end

-- Returns the tier and score of the title that contains word best.
function SearchText:containing(word)
	local tier, score = nil, nil
	for _, title in ipairs(self.titles) do
		local titleTier = tierIn(title, word)
		if titleTier and (not tier or titleTier <= tier) then
			local titleScore = scoreIn(title, word)
			if titleTier ~= tier or titleScore > score then
				tier, score = titleTier, titleScore
			end
		end
	end
	return tier, score
end

-- Returns the best score of the titles that have the letters of word in order.
function SearchText:fuzzyScore(word)
	local score = nil
	for _, title in ipairs(self.titles) do
		if fzy.has_match(word, title.lower, true) then
			score = math.max(score or -MAX_SCORE, scoreIn(title, word))
		end
	end
	return score
end

-- Returns the tier and score of word, or nil when it does not match.
function SearchText:match(word)
	local tier, score = self:containing(word)
	if tier then
		return tier, score
	end
	if self.detail:find(word, 1, true) then
		return DETAIL, 0
	end
	score = self:fuzzyScore(word)
	if score then
		return FUZZY, score
	end
	return nil
end

-- Returns the tier of a whole query, or nil when no title starts with it.
function SearchText:tierOfPhrase(phrase)
	local tier = nil
	for _, title in ipairs(self.titles) do
		if title.lower == phrase then
			return EXACT
		end
		if title.lower:sub(1, #phrase) == phrase then
			tier = TITLE_START
		end
	end
	return tier
end

local FuzzyQuery = {}
FuzzyQuery.__index = FuzzyQuery

function FuzzyQuery.new(text)
	local words = {}
	for word in text:lower():gmatch("%S+") do
		table.insert(words, word)
	end
	return setmetatable({ words = words, phrase = table.concat(words, " ") }, FuzzyQuery)
end

-- Every word has to match. The word that matches worst sets the tier.
function FuzzyQuery:match(searchText)
	local match = { tier = TITLE_START, score = 0 }
	for _, word in ipairs(self.words) do
		local tier, score = searchText:match(word)
		if not tier then
			return nil
		end
		match.tier = math.max(match.tier, tier)
		match.score = match.score + score
	end
	match.tier = searchText:tierOfPhrase(self.phrase) or match.tier
	return match
end

local function isBetter(a, b)
	if a.tier ~= b.tier then
		return a.tier < b.tier
	end
	if a.group ~= b.group then
		return a.group < b.group
	end
	if a.score ~= b.score then
		return a.score > b.score
	end
	return a.index < b.index
end

-- Returns the choices that match query, best first. A title equal to
-- the query comes first, then one that starts with it, then one where a word
-- starts with it, then one whose words have it as initials, then one that
-- contains it, then a match in the detail line, then a title that has the
-- letters in order. group returns a number for a choice, and among equally good matches lower groups are listed first.
local function rank(choices, query, group)
	local fuzzyQuery = FuzzyQuery.new(query)
	if #fuzzyQuery.words == 0 then
		return choices
	end
	local matches = {}
	for index, choice in ipairs(choices) do
		local match = fuzzyQuery:match(SearchText.new(choice))
		if match then
			match.index = index
			match.group = group(choice)
			table.insert(matches, match)
		end
	end
	table.sort(matches, isBetter)
	local ranked = {}
	for _, match in ipairs(matches) do
		table.insert(ranked, choices[match.index])
	end
	return ranked
end

return rank
