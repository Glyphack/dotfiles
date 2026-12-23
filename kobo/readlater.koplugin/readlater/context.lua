--[[
The sentence around a highlight, pure: what it is, and whether two of them
are the same place. In Obsidian a highlight has no id. It is known by its
passage and this sentence, so a word that occurs many times is still one
place.

The rule for the sentence, the same on both sides:
- It is looked for in the paragraph (line breaks end it), with white space
  collapsed.
- A sentence ends at . ! ? or an ellipsis, with the quotes and brackets that
  close after it, when white space and no lowercase letter follow; also at
  the full width marks of Chinese and Japanese.
- It is empty when the passage is a whole sentence or more, or goes over a
  sentence's end: then the passage is enough.

Two sides can still differ a little: another idea of where a sentence
ends ("Dr. Smith"), other quotes, a footnote mark. So sentences are
compared by their letters and digits only, and one inside the other counts
as the same (alike). Two different sentences are never taken for one
because they share words.
]]

local Placement = require("readlater.placement")

local Context = {}

-- What can close after the mark that ends a sentence: " ' ) ] and the UTF-8
-- quotes ’ ” ».
local CLOSING = { '"', "'", ")", "]", "\226\128\153", "\226\128\157", "\194\187" }
-- Marks that end a sentence; the second value: also without white space.
local MARKS = {
    { ".", false }, { "!", false }, { "?", false }, { "\226\128\166", false }, -- …
    { "\227\128\130", true }, { "\239\188\129", true }, { "\239\188\159", true }, -- 。！？
}

local function starts_with(s, part, at)
    return s:sub(at, at + #part - 1) == part
end

-- The end of the sentence mark at `i` with what closes after it, when a
-- sentence ends there, else nil.
local function sentence_end(s, i)
    for _, mark in ipairs(MARKS) do
        if starts_with(s, mark[1], i) then
            local e = i + #mark[1] - 1
            local more = true
            while more do
                more = false
                for _, list in ipairs({ MARKS, CLOSING }) do
                    for _, m in ipairs(list) do
                        local text = type(m) == "table" and m[1] or m
                        if starts_with(s, text, e + 1) then
                            e = e + #text
                            more = true
                        end
                    end
                end
            end
            if e >= #s or mark[2] or s:match("^ [^%l]", e + 1) then
                return e
            end
            return nil
        end
    end
end

--[[
Only the letters and digits of `s`, lowercase: white space, ASCII
punctuation, the general punctuation of Unicode (U+2000 to U+206F: quotes,
dashes, the ellipsis) and footnote numbers in square brackets are left out.
]]
function Context.letters(s)
    if type(s) ~= "string" then
        return ""
    end
    s = Placement.normalize(s):gsub("%[%d+%]", ""):gsub("\226[\128\129][\128-\191]", "")
    return (s:gsub("[%s%p]", ""):lower())
end

--[[
The sentence around `passage`, given the text of its paragraphs before and
after it (more is no harm), or "" when the passage is enough by itself.
]]
function Context.sentence(before, passage, after)
    if passage:find("\n", 1, true) then
        return ""
    end
    before = Placement.normalize((before:match("[^\n]*$")) .. "|"):sub(1, -2)
    after = Placement.normalize("|" .. (after:match("^[^\n]*"))):sub(2)
    passage = Placement.normalize("|" .. passage .. "|"):sub(2, -2)
    local s = before .. passage .. after
    local first, last = #before + 1, #before + #passage
    while last > first and s:sub(last, last) == " " do
        last = last - 1
    end
    local from, to = 1, #s
    local i = 1
    while i <= #s do
        local e = sentence_end(s, i)
        if e and e < first then
            from = e + 1
        elseif e and e < last then
            return ""
        elseif e then
            to = e
            break
        end
        i = (e or i) + 1
    end
    local sentence = Placement.normalize(s:sub(from, to))
    if Context.letters(sentence) == Context.letters(passage) then
        return ""
    end
    return sentence
end

-- Whether two contexts of one passage can be the same place. One that is
-- not known, or empty, says nothing against it.
function Context.alike(a, b)
    a, b = Context.letters(a), Context.letters(b)
    return a == "" or b == "" or a:find(b, 1, true) ~= nil or b:find(a, 1, true) ~= nil
end

local function common_end(a, b)
    local n = 0
    while n < #a and n < #b and a:byte(#a - n) == b:byte(#b - n) do
        n = n + 1
    end
    return n
end

local function common_start(a, b)
    local n = 0
    while n < #a and n < #b and a:byte(n + 1) == b:byte(n + 1) do
        n = n + 1
    end
    return n
end

--[[
How well a place in the book fits a context, 0 to 1: how much of the text
right before and right after the passage there (before, after: some words)
is the text around the passage in the context. after may be nil: then only
what comes before counts, for a hit on the beginning of a long passage. 1
when there is nothing to compare: the passage begins the sentence.
]]
function Context.fit(context, passage, before, after)
    context, passage = Context.letters(context), Context.letters(passage)
    before = Context.letters(before)
    after = after and Context.letters(after)
    local best, from = 0, 1
    while passage ~= "" do
        local a, b = context:find(passage, from, true)
        if not a then
            break
        end
        local left, right = context:sub(1, a - 1), after and context:sub(b + 1) or ""
        -- Text that should be there and is not counts against the place.
        local most = (left == "" and 0 or math.max(1, math.min(#left, #before)))
            + (right == "" and 0 or math.max(1, math.min(#right, #after)))
        local fits = common_end(left, before) + common_start(right, after or "")
        best = math.max(best, most > 0 and fits / most or 1)
        from = a + 1
    end
    return best
end

return Context
