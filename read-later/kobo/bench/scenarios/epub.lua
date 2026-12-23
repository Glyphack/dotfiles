--[[
Epub.build in the real KOReader: an EPUB from each fixture article, built
with the real builder and zip writer, its pictures fetched with the plugin's
own HTTPS client, then opened in KOReader. Checks: opens without a dialog,
every block of the article's text is in the book's text (nothing swallowed
after an unclosed <img> or <br>), named entities show as their characters,
pictures are drawn (screenshots), the table of contents has the headings,
title and author are the article's.

  bench/run.sh bench/scenarios/epub.lua
]]
-- bench: worker=real timeout=240
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_epubs.lua")(B)
local Placement = require("readlater.placement")

local books = L.build_all()

-- The article's text, one entry per block, read from its HTML.
local NAMED = { nbsp = "\194\160", amp = "&", lt = "<", gt = ">", rsquo = "\226\128\153", hellip = "\226\128\166" }
local function blocks_of(html)
    html = html:gsub("%s+", " "):gsub("<(/?)(%w+)[^>]*>", function(_, tag)
        local inline = { a = true, em = true, i = true, b = true, code = true, strong = true }
        return inline[tag] and "" or "\n"
    end)
    local out = {}
    for line in html:gmatch("[^\n]+") do
        line = line:gsub("&#(%d+);", function(n)
            return ({ ["160"] = "\194\160", ["173"] = "\194\173", ["8209"] = "\226\128\145" })[n]
        end):gsub("&(%a+);", NAMED)
        line = Placement.normalize(line)
        if line ~= "" then out[#out + 1] = line end
    end
    return out
end

-- The text of the whole book (its body node; KOReader puts nothing
-- between blocks here).
local function book_text(doc)
    return doc:getTextFromXPointer("/body/DocFragment[1]/body") or ""
end

-- Goes to the page holding `pattern` and takes a screenshot.
local function shot_at(ui, pattern, name)
    local hits = ui.document:findAllText(pattern, false, 0, 1, false, 0xFF)
    ui.document:clearSelection()
    B.check(hits and hits[1], "found " .. pattern)
    local page = ui.document:getPageFromXPointer(hits[1].start)
    ui:handleEvent(require("ui/event"):new("GotoPage", page))
    B.sleep(0.2)
    B.screenshot(name)
    return page
end

-- Pages with pictures, and characters named entities must give.
local PICTURES = {
    ["small-tools"] = { "Three programs, one pipeline.", "What to leave out" },
    ["cafe-lyon"] = { "The waiter called it" },
    ["old-canal"] = { "Mile\194\160" .. "3, looking east.", "Mile\194\160" .. "6, looking east." },
}
local ENTITIES = {
    ["small-tools"] = { "std::vector<T>", "a && b" },
    ["cafe-lyon"] = { "Mme\194\160" .. "Beno\195\174t", "Wi\226\128\145" .. "Fi" },
    ["old-canal"] = { "8\194\160mi & the path turned\226\128\166", "St Mary\226\128\153s rang ten" },
}

for id in pairs(L.ARTICLES) do
    local b = books[id]
    local fact = { images = b.result.images, skipped = b.result.skipped, fetched = #b.fetched }
    B.log(id, "built", fact)
    B.check(b.result.images > 0, id .. ": it has pictures")
    B.eq(b.result.skipped, 0, id .. ": all of them")

    local ui = B.open(b.path)
    local doc = ui.document
    fact.window_stack = B.window_stack()
    fact.pages = doc:getPageCount()
    B.eq(#B.window_stack(), 1, id .. ": nothing above the reader after opening")

    -- Title and author as KOReader shows them.
    fact.title = ui.doc_props.display_title
    fact.authors = ui.doc_props.authors
    B.eq(ui.doc_props.title, b.doc.title, id .. ": title")
    B.eq(ui.doc_props.authors, b.doc.author, id .. ": author")

    -- Table of contents.
    ui.toc:fillToc()
    local toc = {}
    for _, e in ipairs(ui.toc.toc or {}) do
        toc[#toc + 1] = { title = e.title, page = e.page, depth = e.depth }
    end
    fact.toc = toc

    local whole = book_text(doc)
    local norm_book = Placement.normalize(whole)
    local missing, blocks = {}, blocks_of(b.doc.html)
    for _, block in ipairs(blocks) do
        if not norm_book:find(block, 1, true) then
            missing[#missing + 1] = L.vis(block:sub(1, 120))
        end
    end
    fact.blocks = #blocks
    fact.blocks_missing = missing
    for _, e in ipairs(ENTITIES[id]) do
        B.check(whole:find(e, 1, true), id .. ": the book's text has " .. L.vis(e))
    end
    fact.picture_pages = {}
    for i, pattern in ipairs(PICTURES[id]) do
        fact.picture_pages[i] = shot_at(ui, pattern, id .. "-picture-" .. i)
    end
    B.fact(id, fact)

    B.eq(#missing, 0, id .. ": blocks of the text missing from the book: " .. table.concat(missing, " / "))
    local labels = {}
    for _, e in ipairs(toc) do labels[#labels + 1] = e.title end
    local heading_count = 0
    for _ in b.doc.html:gmatch("<h[123][ >]") do heading_count = heading_count + 1 end
    B.eq(#toc, heading_count, id .. ": one entry per heading (the title once): " .. table.concat(labels, " | "))
end
