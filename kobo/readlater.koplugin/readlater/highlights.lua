--[[
Highlights without KOReader and without the network: which highlight is which,
what changed on which side (plan), and where a passage is in a book (find).

In Obsidian a highlight has no id. It is known by its passage and the sentence
around it (`context`), so a word that occurs many times is still one place. The
context is empty when the passage is a whole sentence or more. The two sides
have their own idea of where a sentence ends and write it with other marks, so
contexts are compared by their letters, and one inside the other counts as the
same.
]]

local Highlights = {}

-- Text.

function Highlights.trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end
local trim = Highlights.trim

-- Without soft hyphens and what else has no width, and with one plain space for
-- any white space.
local function collapse(s)
    return ((s or ""):gsub("\194\173", ""):gsub("\226\128[\139-\141]", ""):gsub("\194\160", " "):gsub("%s+", " "))
end

-- A passage as it is compared and searched.
function Highlights.normalize(s)
    return trim(collapse(s))
end
local normalize = Highlights.normalize

-- The first `bytes` bytes of s, never cutting a character.
function Highlights.cut(s, bytes)
    while bytes > 0 and (s:byte(bytes + 1) or 0) >= 0x80 and s:byte(bytes + 1) < 0xC0 do
        bytes = bytes - 1
    end
    return s:sub(1, bytes)
end

-- Only the letters and digits, lowercase: without white space, punctuation
-- (also U+2000 to U+206F: quotes, dashes) and footnote numbers in brackets.
local function letters(s)
    s = normalize(s):gsub("%[%d+%]", ""):gsub("\226[\128\129][\128-\191]", "")
    return (s:gsub("[%s%p]", ""):lower())
end

-- The place after a sentence that ends with the mark at i, or nil: the mark, and
-- the marks, quotes and brackets that close after it, when white space and no
-- lowercase letter follow.
local function after_sentence(s, i)
    local after = s:match("^[.!?]()", i) or s:match("^…()", i)
    local next_one = after
    while next_one do
        after = next_one
        next_one = s:match("^[.!?\"')%]]()", after) or s:match("^\226\128[\153\157\166]()", after) -- ’ ” …
    end
    return after and (after > #s or s:find("^ [^%l]", after)) and after or nil
end

--[[
The sentence around `passage`, given the text of its paragraphs before and
after it (more is no harm), or "" when the passage is enough by itself.
]]
function Highlights.sentence(before, passage, after)
    if passage:find("\n", 1, true) then
        return ""
    end
    before = collapse(before:match("[^\n]*$"))
    passage = collapse(passage)
    local s = before .. passage .. collapse(after:match("^[^\n]*"))
    local first, last = #before + 1, #before + #passage:gsub(" $", "")
    local from, to = 1, #s
    for i in s:gmatch("()[.!?\226]") do
        local next_one = after_sentence(s, i)
        if next_one and next_one <= first then
            from = next_one
        elseif next_one and next_one > last then
            to = next_one - 1
            break
        elseif next_one then
            return "" -- it goes over the end of a sentence
        end
    end
    local sentence = normalize(s:sub(from, to))
    return letters(sentence) ~= letters(passage) and sentence or ""
end

-- Whether two contexts, as letters, can be the same place. An empty one says
-- nothing against it.
local function alike(a, b)
    return a:find(b, 1, true) ~= nil or b:find(a, 1, true) ~= nil
end

-- What changed.

-- A KOReader annotation that is a highlight. Plain bookmarks have no drawer.
function Highlights.is_highlight(item)
    return item.drawer and item.text and item.text ~= ""
end

-- One note keeping both texts, saying which is which.
function Highlights.merge_notes(here, there)
    here, there = trim(here), trim(there)
    if here == there or there == "" then
        return here
    elseif here == "" then
        return there
    end
    return "On the Kobo:\n" .. here .. "\n\nIn Obsidian:\n" .. there
end

-- The note of the device highlights that are one highlight: their different
-- notes joined. An empty one only counts when all are empty, so clearing one of
-- two copies loses nothing.
local function group_note(group)
    local seen, parts = {}, {}
    for _, item in ipairs(group) do
        local note = trim(item.note)
        if note ~= "" and not seen[note] then
            seen[note] = true
            parts[#parts + 1] = item.note
        end
    end
    return table.concat(parts, "\n\n")
end

-- What to do with a note, against the one both sides last agreed on: the op and
-- the note, or nil when nothing changed. An edit wins from clearing it.
local function decide_note(agreed, here, there)
    local a, h, t = trim(agreed), trim(here), trim(there)
    if h == a and t == a then
        return nil
    elseif t == a then
        return "send_note", here
    elseif h == a or h == t or h == "" then
        return "take_note", there
    elseif t == "" then
        return "send_note", here
    end
    return "merge_note", Highlights.merge_notes(here, there)
end

-- The highlights of { [id] = highlight } by their passage, as { id, context }
-- with the letters of the context, in the order of the ids.
local function by_passage(...)
    local out = {}
    for _, list in ipairs({ ... }) do
        for id, h in pairs(list) do
            local text = normalize(h.text)
            out[text] = out[text] or {}
            table.insert(out[text], { id = id, context = letters(h.context) })
        end
    end
    for _, same in pairs(out) do
        table.sort(same, function(a, b) return a.id < b.id end)
    end
    return out
end

--[[
Gives each highlight of `there` the id the record knows it by: when the two
sides see the sentence a little differently, the id made of it is another one.
Leaves out one that is a highlight already matched and has nothing of its own to
say. known and there as for plan. Returns the new list.
]]
function Highlights.match(known, there)
    local taken, out, rest = {}, {}, {}
    for _, h in ipairs(there) do
        if known[h.id] and not taken[h.id] then
            taken[h.id] = h
            out[#out + 1] = h
        else
            rest[#rest + 1] = h
        end
    end
    local places = by_passage(known)
    for _, h in ipairs(rest) do
        local context = letters(h.context)
        local free, same
        for _, entry in ipairs(places[normalize(h.text)] or {}) do
            if alike(entry.context, context) then
                if taken[entry.id] then
                    same = same or taken[entry.id]
                else
                    free = free or entry.id
                end
            end
        end
        if free then
            h.id, taken[free] = free, h
        end
        if free or not same or trim(h.note) ~= "" and trim(h.note) ~= trim(same.note) then
            out[#out + 1] = h
        end
    end
    return out
end

-- The device highlights by the id they carry, or that of the known highlight
-- they are; and those Obsidian does not have, one group for each place.
local function group(here, known, there)
    local groups, to_link, new = {}, {}, {}
    local function add(id, item)
        groups[id] = groups[id] or {}
        table.insert(groups[id], item)
    end
    local places = by_passage(known, there)
    -- The highlight a device highlight is: the one with its sentence, or else
    -- one that can be it.
    local function the_same(text, context)
        local found
        for _, other in ipairs(places[text] or {}) do
            if other.context == context then
                return other.id
            elseif alike(other.context, context) then
                found = found or other.id
            end
        end
        return found
    end
    for _, item in ipairs(here) do
        local text, context = normalize(item.text), letters(item.context)
        local id = item.readlater_id or the_same(text, context)
        if id then
            add(id, item)
            if not item.readlater_id then
                to_link[id] = to_link[id] or {}
                table.insert(to_link[id], item.key)
            end
        elseif text ~= "" then
            local place = text .. "\0" .. context
            if not new[place] then
                new[place] = {}
                new[#new + 1] = new[place]
            end
            table.insert(new[place], item)
        end
    end
    return groups, to_link, new
end

--[[
Compares three views of the highlights of one article and returns the list of
actions that brings them together, in the order to carry them out.

  known  the record's: { [id] = { text, context, note, state } }, note being the
         note both sides last agreed on
  here   what KOReader has: { { key, readlater_id, text, context, note }, ... }
  there  what Obsidian has: { { id, text, context, note }, ... }, empty when that
         is not known. One that is missing there is left alone here
  lost   `here` is not from the settings the links were written into (Reset was
         used): what is missing from it was not deleted by the owner

Every action has text, context and note; id is the record's, keys are the
KOReader highlights to change.
  link          keys get the id, and the record says placed
  create        send it to Obsidian, then link keys
  send_note, merge_note  send the note (was: the one Obsidian has), then set it on
                keys and in the record
  take_note     only set it
  delete_there  the owner deleted it here: send that, then drop the record
  import        only Obsidian has it: place it when the book is open. Also one that
                was deleted here while its note was changed there, and one that is
                lost

The owner can highlight a passage twice: both are the one highlight of Obsidian.
]]
function Highlights.plan(known, here, there, lost)
    local theirs = {}
    for _, h in ipairs(there) do
        theirs[h.id] = h
    end
    local groups, to_link, new = group(here, known, theirs)

    local links, creates, notes, others = {}, {}, {}, {}
    local function action(list, op, id, from, note, more)
        local a = more or {}
        a.op, a.id, a.text, a.context, a.note = op, id, from.text, from.context or "", note
        list[#list + 1] = a
    end
    local function compare_note(id, from, members, agreed, theirs_now)
        local op, note = decide_note(agreed, group_note(members), theirs_now)
        if op then
            local keys = {}
            for _, item in ipairs(members) do
                if trim(item.note) ~= trim(note) then
                    keys[#keys + 1] = item.key
                end
            end
            action(notes, op, id, from, note, { keys = keys, was = theirs_now or "" })
        end
    end

    for _, members in ipairs(new) do
        local keys = {}
        for i, item in ipairs(members) do
            keys[i] = item.key
        end
        action(creates, "create", nil, members[1], group_note(members), { keys = keys })
    end
    local ids = {}
    for _, list in ipairs({ known, groups, theirs }) do
        for id in pairs(list) do
            ids[#ids + 1] = not ids[id] and id or nil
            ids[id] = true
        end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local entry, members, h = known[id], groups[id], theirs[id]
        local changed_there = entry and h and trim(h.note) ~= trim(entry.note)
        local note_there = h and h.note or entry and entry.note
        if members then
            -- Without a record, or one that says it is not placed yet, the
            -- device stopped before it could save: no note was agreed.
            local agreed = entry and entry.state == "placed" and entry.note or ""
            local from = entry or h or members[1]
            if to_link[id] or not entry or entry.state ~= "placed" then
                action(links, "link", id, from, agreed, { keys = to_link[id] or {} })
            end
            compare_note(id, from, members, agreed, note_there)
        elseif not entry then
            action(others, "import", id, h, h.note)
        elseif entry.state ~= "placed" then
            if changed_there then
                action(notes, "take_note", id, entry, h.note, { keys = {} })
            end
        elseif lost or changed_there then
            action(others, "import", id, h or entry, note_there)
        else
            action(others, "delete_there", id, entry, nil, { was = note_there })
        end
    end

    local out = {}
    for _, list in ipairs({ links, creates, notes, others }) do
        for _, a in ipairs(list) do
            out[#out + 1] = a
        end
    end
    return out
end

-- Finding a passage in a book.

-- Bytes of the beginning and of the end of a long passage that are searched,
-- and up to which a paragraph is searched whole.
local ANCHOR = 64
local WHOLE = 160
-- Words on each side of a hit that are compared with the context, and how much
-- of them must fit it when there are several hits.
local WORDS = 12
local FITS = 0.5

local function common_start(a, b)
    local n = 0
    while n < #a and n < #b and a:byte(n + 1) == b:byte(n + 1) do
        n = n + 1
    end
    return n
end

--[[
How well a hit fits the context, 0 to 1: how much of the text right before and
right after it is the text around the passage in the context. after is nil for a
hit on the beginning of a long passage. All are letters.
]]
local function fit(context, passage, before, after)
    local best, from = 0, 1
    while true do
        local a, b = context:find(passage, from, true)
        if not a then
            return best
        end
        local left, right = context:sub(1, a - 1), after and context:sub(b + 1) or ""
        after = after or ""
        -- Text that should be there and is not counts against the place.
        local most = (left == "" and 0 or math.max(1, math.min(#left, #before)))
            + (right == "" and 0 or math.max(1, math.min(#right, #after)))
        local fits = common_start(left:reverse(), before:reverse()) + common_start(right, after)
        best = math.max(best, most > 0 and fits / most or 1)
        from = a + 1
    end
end

-- The hits that fit the context, best first. A single hit has nothing to be told
-- apart from. Without a context every place is equally right.
local function fitting(hits, h, is_whole)
    local context, passage = letters(h.context), letters(h.text)
    if #hits < 2 or context == "" or passage == "" then
        return hits
    end
    local out = {}
    for i, hit in ipairs(hits) do
        hit.at = i
        hit.score = fit(context, passage, letters(hit.before), is_whole and letters(hit.after) or nil)
        if hit.score >= FITS then
            out[#out + 1] = hit
        end
    end
    table.sort(out, function(a, b)
        if a.score ~= b.score then
            return a.score > b.score
        end
        return a.at < b.at
    end)
    return out
end

-- The beginning and the end of a paragraph to search for: whole words, unless
-- that leaves little.
local function head(p)
    local s = Highlights.cut(p, ANCHOR)
    local words = #p > ANCHOR and s:match("^(.*) ") or s
    return #words > ANCHOR / 2 and words or s
end

local function tail(p)
    local s = p:sub(-ANCHOR):match("[%z\1-\127\194-\244].*$")
    local words = #p > ANCHOR and s:match(" (.*)$") or s
    return #words > ANCHOR / 2 and words or s
end

--[[
Finds the passage of a highlight { text, context } from Obsidian in the open book
(Kodoc.book). Returns its two ends and the book's text between them, which is
the passage but for what cannot be seen; or nil and why: "not_found",
"mismatch" (the beginning is there, but the text differs) or "ambiguous" (it is
there more than once and not in that sentence).

KOReader's search does not match across paragraphs, and every search walks the
whole book, which is slow on the device. So a short passage is one search, any
other two: the beginning of its first paragraph and the end of its last.
]]
function Highlights.find(h, book)
    local wanted = normalize(h.text)
    local paragraphs = {}
    for line in h.text:gmatch("[^\n]+") do
        line = normalize(line)
        if line ~= "" then
            paragraphs[#paragraphs + 1] = line
        end
    end
    local first, last = paragraphs[1] or "", paragraphs[#paragraphs] or ""
    local is_whole = #paragraphs == 1 and #first <= WHOLE
    local hits = first ~= "" and book.find(is_whole and first or head(first), WORDS) or {}
    if #hits == 0 then
        return nil, "not_found"
    end
    local starts = fitting(hits, h, is_whole)
    if #starts == 0 then
        return nil, "ambiguous"
    end
    local ends = not is_whole and book.find(tail(last), 0)
    for _, s in ipairs(starts) do
        for _, e in ipairs(ends or { s }) do
            if not book.before(e.finish, s.finish) then
                local text = book.text(s.start, e.finish)
                local got = normalize(text)
                if got == wanted then
                    return s.start, e.finish, text
                elseif #got > #wanted then
                    break
                end
            end
        end
    end
    return nil, "mismatch"
end

return Highlights
