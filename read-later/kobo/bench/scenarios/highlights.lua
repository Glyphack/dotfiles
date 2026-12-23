-- Highlights of every shape between Obsidian and the book, in the real
-- KOReader. From Obsidian: a single word lands on the right one of its places,
-- though the book has it many times, inside longer words and in the title;
-- passages over tags, paragraphs and block quotes, with code, entities and
-- curly quotes are placed. From the device: characters that cannot be seen,
-- a word on two of its places, each with its own sentence.
-- bench: worker=real timeout=240
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Kodoc = require("readlater.kodoc")
local Placement = require("readlater.placement")

L.setup_api()

local TIDE = "Then the tide went out again, further than I had seen it go, and the whole harbour lay open like a drawer: "
    .. "chains, bottles, a bicycle, the green ribs of a boat that someone had loved."
local WATER = "By noon the water was back at the foot of the stairs, and the smart boats were already loaded."
local ART = "It was there, on the wet sand, that the art of waiting began to look less like a skill and more like a kind of respect."
-- text, context and note as Obsidian sends them; at: words the book has once
-- (or the nth time), where the highlight starts.
local FROM_OBSIDIAN = {
    ["slow-water"] = {
        { text = "tide", context = TIDE, note = "tide → جزر و مد", at = "tide went out again" },
        { text = "water", context = WATER, note = "water → آب", at = "water was back" },
        { text = "art", context = ART, at = "art of waiting" },
        { text = "The harbour master is quoted as saying:\nThe primary thing when you take a boat out is your intention to come back.",
            at = "The harbour master is quoted as saying:", ends = "your intention to come back." },
        { text = "Most of the time a delay is not about anyone being lazy. The river is telling you something about the day, "
            .. "and it is worth listening to it with some patience.\n\n\nFor example,\n\n\nA - The level may not be right yet.",
            note = "Of two\nlines.", at = "Most of the time a delay", ends = "The level may not be right yet." },
    },
    ["small-tools"] = {
        { text = "A small tool does one thing, and it does that thing where you already are.", note = "Core idea",
            at = "A small tool does one thing" },
        { text = "as Doug McIlroy put it, is to write programs that work together", at = "as Doug McIlroy",
            context = "The trick, as Doug McIlroy put it, is to write programs that work together and expect the output of every program to become the input to another." },
        { text = "and then nobody reads the manual.\nSo the defaults matter more than the options.", at = "and then nobody reads",
            ends = "matter more than the options." },
        { text = "Measure before you cut.", context = "When in doubt, cut the feature and wait for someone to ask for it. Measure before you cut. Then cut.",
            at = "Measure before you cut.", nth = 2 },
        { text = "std::vector<T>", at = "std::vector<T>", context = "In C++ a container is declared as std::vector<T>, and in a shell you "
            .. "chain commands with a && b; both read the same once you know them." },
    },
    ["cafe-lyon"] = {
        { text = "which earned me a look that said ‘tourist’ in every language.", at = "which earned me a look",
            context = "I ordered a crème instead, which earned me a look that said ‘tourist’ in every language." },
        { text = "The naïve question is often the right one.", note = "Agreed.", at = "The naïve question" },
    },
}
local rapidjson = require("rapidjson")
local url, all = {}, 0
for name, list in pairs(FROM_OBSIDIAN) do
    local highlights = rapidjson.array{}
    for i, h in ipairs(list) do
        highlights[i] = { text = h.text, context = h.context or "", note = h.note or "" }
        all = all + 1
    end
    url[name] = L.article(name, { title = name, highlights = highlights })
end
local r = L.sync("1-first")
B.eq(L.problems(r), "")
B.eq(r.taken.highlights, all)
B.eq(r.pending, all, "they wait for their books")

for name, list in pairs(FROM_OBSIDIAN) do
    local ui = L.open(url[name])
    local by_text = {}
    for _, item in ipairs(ui.annotation.annotations) do by_text[Placement.normalize(item.text)] = item end
    for id, entry in pairs(L.record(url[name]).highlights) do
        B.eq(entry.state, "placed", name .. ": " .. id .. " " .. tostring(entry.reason))
    end
    for _, h in ipairs(list) do
        local item = B.check(by_text[Placement.normalize(h.text)], "in the book: " .. h.text)
        B.eq(item.pos0, L.hit(ui, h.at, h.nth).start, "it starts at the right place: " .. h.text)
        if h.ends then B.eq(item.pos1, L.hit(ui, h.ends)["end"], "and ends there") end
        B.eq(item.note or "", h.note or "")
    end
    B.eq(#ui.annotation.annotations, #list)
    B.screenshot("placed-" .. name)
    B.close()
end
local ui = L.open(url["slow-water"])
local hits = #ui.document:findAllText("art", false, 0, 50, false, Kodoc.SEARCH_FLAGS)
ui.document:clearSelection()
B.check(hits >= 8, "the words are there many times: " .. hits)

-- From the device.
L.owner_highlight(ui, "ferry", nil, 2).note = "ferry → کشتی"
L.owner_highlight(ui, "ferry", nil, 4)
ui = L.open(url["cafe-lyon"])
local INVISIBLE = {
    "The owner, Mme\194\160Benoît, has run the place for 31\194\160years.", -- no-break spaces
    "tried to put it in a spreadsheet.",                                   -- a soft hyphen in the last word
    "Never ask for the Wi\226\128\145Fi password before ordering.",        -- a non-breaking hyphen
    "“It is not data,” she told him,",
}
for _, pattern in ipairs(INVISIBLE) do L.owner_highlight(ui, pattern) end
B.close()
r = L.sync("2-from-the-device")
B.eq(L.problems(r), "")
B.eq(r.sent.highlights, 2 + #INVISIBLE)
local ferries, sent = {}, {}
for _, m in ipairs(L.messages()) do
    if m.kind == "highlight" then
        if m.body.text == "ferry" then ferries[#ferries + 1] = m.body end
        sent[Placement.normalize(m.body.text)] = true
    end
end
B.eq(#ferries, 2, "two highlights, one for each place")
B.check(ferries[1].context ~= ferries[2].context and ferries[1].context:find("ferry", 1, true), "each with its sentence")
for _, pattern in ipairs(INVISIBLE) do B.check(sent[Placement.normalize(pattern)], "sent: " .. pattern) end

-- Obsidian took them: nothing is doubled on either side.
L.dots()
r = L.sync("3-nothing")
B.eq(L.problems(r), "")
B.eq(r.sent.highlights + r.taken.highlights + #L.messages(), 0)
ui = L.open(url["slow-water"])
B.eq(#ui.annotation.annotations, #FROM_OBSIDIAN["slow-water"] + 2)
