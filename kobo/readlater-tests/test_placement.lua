local T = require("helper")
local Placement = require("readlater.placement")

-- An open book with this text. Its positions are byte offsets, and as in
-- KOReader a hit says whether it begins or ends inside a word.
local function fake_book(text)
    local book = { searches = {} }
    function book.find(pattern)
        table.insert(book.searches, pattern)
        local out, from = {}, 1
        while true do
            local a, b = text:find(pattern, from, true)
            if not a then return out end
            out[#out + 1] = { start = a, finish = b + 1, prefix = text:sub(a - 1, a - 1):find("%w") and true or nil,
                suffix = text:sub(b + 1, b + 1):find("%w") and true or nil,
                before = text:sub(math.max(1, a - 60), a - 1), after = text:sub(b + 1, b + 60) }
            from = a + 1
        end
    end
    function book.text(a, b) return text:sub(a, b - 1) end
    function book.before(a, b) return a < b end
    return book
end

T.case("several hits without a context: the first", function()
    local r = Placement.find{ text = "Repeat me", book = fake_book("Repeat me.\nFiller.\nRepeat me.") }
    T.eq(r.pos0, 1)
end)

T.case("several paragraphs: by the start of the first and the end of the last", function()
    local text = "First paragraph of the passage begins here and goes on for a while.\nA middle paragraph.\nThe last paragraph ends right here."
    local book = fake_book("Filler.\n" .. text .. " After it, more text.")
    local r = Placement.find{ text = text:gsub("\n", "\n\n", 1), book = book }
    T.truthy(r.ok, r.error)
    T.eq(r.text, text)
    T.eq(#book.searches, 2)
end)

T.case("not found, with an end to the searches", function()
    local book = fake_book("Filler.")
    local text = ("unfindable words here "):rep(20) .. "\n" .. ("other unfindable words "):rep(20)
    T.eq(Placement.find{ text = text, book = book }.kind, "not_found")
    T.truthy(#book.searches <= Placement.MAX_SEARCHES, #book.searches .. " searches")
end)

T.case("a single word: whole words count before the word inside longer words", function()
    local text = "Every part of the start is smart. The art of waiting. A party for the artist."
    T.eq(Placement.find{ text = "art", book = fake_book(text) }.pos0, text:find("art of w", 1, true))
    T.eq(Placement.find{ text = "ar", book = fake_book(text) }.pos0, text:find("ar", 1, true), "else the first")
end)

local BOATS = {}
for i, name in ipairs({ "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth" }) do
    BOATS[i] = "The " .. name .. " boat has a lantern on its mast."
end
local BOATS_TEXT = table.concat(BOATS, " ")

T.case("a context places a word that is there ten times", function()
    for i, sentence in ipairs(BOATS) do
        local r = Placement.find{ text = "lantern", context = sentence, book = fake_book(BOATS_TEXT) }
        T.truthy(r.ok, r.error)
        local start = BOATS_TEXT:find(sentence, 1, true)
        T.eq(r.pos0, start + sentence:find("lantern", 1, true) - 1, "sentence " .. i)
    end
    -- Written another way: markdown marks, curly quotes, other spaces.
    local r = Placement.find{ text = "lantern", context = "the **seventh** boat   has a _lantern_ on its mast",
        book = fake_book(BOATS_TEXT) }
    T.eq(BOATS_TEXT:sub(r.pos0 - 23, r.pos1 - 1), "The seventh boat has a lantern")
end)

T.case("a context wins over a whole word elsewhere, and one that fits nowhere is no guess", function()
    local text = "The boat came. Many boats left the harbour."
    local r = Placement.find{ text = "boat", context = "Many boats left the harbour.", book = fake_book(text) }
    T.eq(r.pos0, text:find("boats", 1, true))
    r = Placement.find{ text = "boat", context = "Nothing of this is in the book at all.", book = fake_book(text) }
    T.eq(r.kind, "ambiguous")
    -- Only one place has it: then it is that one.
    r = Placement.find{ text = "harbour", context = "Nothing of this is in the book at all.", book = fake_book(text) }
    T.truthy(r.ok)
end)

T.case("an empty context: the passage is a sentence, the first place that has it", function()
    local text = "Cut it. Measure first. Cut it. Then rest."
    local r = Placement.find{ text = "Cut it.", context = "", book = fake_book(text) }
    T.eq(r.pos0, 1)
end)
