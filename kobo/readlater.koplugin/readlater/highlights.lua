--[[
Compares, for one article, three views of its highlights and returns
the list of actions that brings them together. Pure: nothing here talks
to the network or to KOReader; the sync engine carries the actions out.

  known  the record's highlights (store.lua): { [id] = { text, context,
         note, state, reason } }, note being the note both sides last
         agreed on
  here   what KOReader has (Kodoc.read): { { key, readlater_id, text,
         context, note }, ... }, or nil when KOReader's side could not be
         read or the book has no sidecar yet. nil never counts as "deleted".
  there  what the server has: { { id, text, context, note }, ... }, or nil
         when that is not known now. A highlight that is missing there is
         left alone on the device.
  lost   true when `here` was read but the sidecar does not carry the
         linked mark (Kodoc.read's linked is false): it is not the sidecar
         the links were written into (KOReader's Reset was used), so a
         placed highlight missing from it was not deleted by the owner.

In Obsidian a highlight is known by its passage and the sentence around it
(`context`, see context.lua), so two highlights are the same only when their
passages are and their contexts can be too.

Notes are compared after trimming, nil and "" being the same. A note is
decided three ways against the agreed one: only one side changed it, that
side wins; both changed it to different texts, both are kept in one
merged note (merge_notes) written to both sides; one side cleared it while
the other edited it, the edit wins. Nothing the owner wrote is dropped.

The same highlight can be linked to several KOReader highlights (the owner
highlighted the same passage twice): they form one group. The group's note
is its one note, or, when its members differ, their notes joined; every
member is given the decided note.

An unlinked KOReader highlight that is one this article knows of is linked
to it instead of being created again; when it fits several, to the one with
the same sentence if there is one.

Actions, in this order (sync carries them out in order):
  { op = "link", id, keys, text, context, note }
      the KOReader highlights in `keys` (maybe none) get readlater_id = id, and
      the record becomes { text, context, note, state = "placed" }. A note
      action for the same id may follow and changes the note again.
  { op = "create", key, keys, text, context, note }
      a passage highlighted on the device, not in Obsidian yet; keys are
      all the device highlights of that passage (key is the first).
      After the answer, link every key to the id and make a record.
  { op = "send_note", id, keys, note }   only the device changed it
  { op = "take_note", id, keys, note }   only Obsidian changed it (or
      both to the same text: then keys is empty and only the record
      changes)
  { op = "merge_note", id, keys, note }  both changed it differently
      For the three note actions: send `note` (send and merge only), set it
      on each KOReader highlight in `keys` (those that do not have it yet),
      then store it as the record's note.
  { op = "delete_there", id }
      it was placed and linked, and the owner deleted it on the device;
      after the server took that, remove the record. Only when `here` is a
      real list and not `lost`.
  { op = "import", id, text, context, note }
      Obsidian has it, the device does not and never had it: store it as
      pending and place it when the book is open. Also when the owner
      deleted it on the device but the note was changed in Obsidian since:
      the newer note is kept and the highlight comes back. And for every
      placed highlight missing from a `lost` sidecar: it is placed again.
  { op = "hold", id }
      Obsidian changed the note but KOReader's side could not be read:
      nothing can be done safely now; tell the owner.

A record whose highlight was deleted on the device stays (state placed)
until the server took the deletion, and while it is there the highlight
is never imported again.
]]

local Context = require("readlater.context")
local Placement = require("readlater.placement")

local Highlights = {}

local function clean(note)
    if type(note) ~= "string" then
        return ""
    end
    return (note:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A KOReader annotation that is a highlight: it has text and a drawer.
-- Plain bookmarks (no drawer) are not.
function Highlights.is_highlight(item)
    return type(item) == "table" and type(item.text) == "string" and item.text ~= ""
        and item.drawer ~= nil and item.drawer ~= false
end

-- One note keeping both texts, saying which is which. When they are the
-- same, or one is empty, there is nothing to merge.
function Highlights.merge_notes(here, there)
    local h, t = clean(here), clean(there)
    if h == t or t == "" then
        return h
    end
    if h == "" then
        return t
    end
    return "On the Kobo:\n" .. h .. "\n\nIn Obsidian:\n" .. t
end

-- The note of a group of device highlights: its members' one note, or
-- their different non-empty notes joined. An empty note only counts when
-- all are empty, so clearing one of two copies loses nothing.
local function group_note(group)
    local seen, parts, first_raw = {}, {}, nil
    for _, item in ipairs(group) do
        local c = clean(item.note)
        if c ~= "" and not seen[c] then
            seen[c] = true
            parts[#parts + 1] = c
            first_raw = first_raw or item.note
        end
    end
    if #parts == 0 then
        return ""
    end
    if #parts == 1 then
        return first_raw
    end
    return table.concat(parts, "\n\n")
end

-- The members of the group whose note is not `note` yet.
local function keys_to_write(group, note)
    local c, out = clean(note), {}
    for _, item in ipairs(group) do
        if clean(item.note) ~= c then
            out[#out + 1] = item.key
        end
    end
    return out
end

-- The three way decision for one highlight's note. Returns the op and
-- the note, or nil when nothing changed.
local function decide_note(base, here, there)
    local b, h, t = clean(base), clean(here), clean(there)
    if h == b and t == b then
        return nil
    elseif t == b then
        return "send_note", here
    elseif h == b or h == t or h == "" then
        return "take_note", there
    elseif t == "" then
        return "send_note", here
    end
    return "merge_note", Highlights.merge_notes(here, there)
end

local function sorted_keys(...)
    local set, out = {}, {}
    for i = 1, select("#", ...) do
        for k in pairs(select(i, ...)) do
            if not set[k] then
                set[k] = true
                out[#out + 1] = k
            end
        end
    end
    table.sort(out)
    return out
end

--[[
A highlight's id is made of the passage and its sentence (server.lua). When
the two sides see the sentence a little differently, that id is not the one
the record has. match gives each highlight of `there` the id the record
knows it by, and leaves out one that is a highlight already matched and has
nothing of its own to say. known, as for plan. Returns the new list.
]]
function Highlights.match(known, there)
    local taken, by_text, out, rest = {}, {}, {}, {}
    for id, entry in pairs(known) do
        local t = Placement.normalize(entry.text)
        by_text[t] = by_text[t] or {}
        table.insert(by_text[t], id)
    end
    for _, h in ipairs(there) do
        if known[h.id] and not taken[h.id] then
            taken[h.id] = h
            out[#out + 1] = h
        else
            rest[#rest + 1] = h
        end
    end
    for _, h in ipairs(rest) do
        local ids = by_text[Placement.normalize(h.text)] or {}
        table.sort(ids)
        local free, same
        for _, id in ipairs(ids) do
            if Context.alike(known[id].context, h.context) then
                if not taken[id] then
                    free = free or id
                else
                    same = same or taken[id]
                end
            end
        end
        if free then
            h.id, taken[free] = free, h
            out[#out + 1] = h
        elseif not (same and (clean(h.note) == "" or clean(h.note) == clean(same.note))) then
            out[#out + 1] = h
        end
    end
    return out
end

--[[
Highlights.plan{ known, here, there, lost } -> list of actions (see the
top). known may be nil (no highlights recorded).
]]
function Highlights.plan(args)
    local known = args.known or {}
    local here = args.here
    local there = {}
    for _, h in ipairs(args.there or {}) do
        there[h.id] = h
    end

    -- Device highlights by the id they carry; unlinked ones apart.
    local groups, unlinked = {}, {}
    for _, item in ipairs(here or {}) do
        if item.readlater_id ~= nil then
            groups[item.readlater_id] = groups[item.readlater_id] or {}
            table.insert(groups[item.readlater_id], item)
        else
            unlinked[#unlinked + 1] = item
        end
    end

    -- The letters of the contexts of the highlights this article knows of,
    -- by passage and id, to link instead of create.
    local by_text = {}
    local function offer(id, h)
        local t = Placement.normalize(h.text)
        if t ~= "" then
            by_text[t] = by_text[t] or {}
            by_text[t][id] = Context.letters(h.context)
        end
    end
    for id, h in pairs(there) do
        offer(id, h)
    end
    for id, entry in pairs(known) do
        offer(id, entry)
    end
    -- The one a device highlight with the passage t is, or nil.
    local function the_same(t, context)
        local found
        for id, other in pairs(by_text[t] or {}) do
            if other == context then
                return id
            elseif Context.alike(other, context) and (found == nil or id < found) then
                found = id
            end
        end
        return found
    end

    local links, creates, notes, deletes, imports, holds = {}, {}, {}, {}, {}, {}

    -- Unlinked device highlights: linked, or created (one create per
    -- distinct place).
    local to_link, create_at = {}, {}
    for _, item in ipairs(unlinked) do
        local t, context = Placement.normalize(item.text), Context.letters(item.context)
        local id = the_same(t, context)
        if id then
            groups[id] = groups[id] or {}
            table.insert(groups[id], item)
            to_link[id] = to_link[id] or {}
            table.insert(to_link[id], item.key)
        elseif t ~= "" then
            local place = t .. "\0" .. context
            local c = create_at[place]
            if not c then
                c = { op = "create", key = item.key, keys = {}, text = item.text, context = item.context or "", members = {} }
                create_at[place] = c
                creates[#creates + 1] = c
            end
            table.insert(c.keys, item.key)
            table.insert(c.members, item)
        end
    end
    for _, c in ipairs(creates) do
        c.note = group_note(c.members)
        c.members = nil
    end

    local function note_action(id, group, base, theirs)
        local op, note = decide_note(base, group_note(group), theirs)
        if op then
            notes[#notes + 1] = { op = op, id = id, keys = keys_to_write(group, note), note = note }
        end
    end
    -- from: the record or the highlight of either side, whichever says what
    -- it is.
    local function link(id, from, note)
        links[#links + 1] = { op = "link", id = id, keys = to_link[id] or {}, text = from.text,
            context = from.context or "", note = note }
    end
    local function import(id, from)
        imports[#imports + 1] = { op = "import", id = id, text = from.text, context = from.context, note = from.note }
    end

    for _, id in ipairs(sorted_keys(known, groups, there)) do
        local K, G, R = known[id], groups[id], there[id]
        if K == nil then
            if G then
                -- Linked on the device but not recorded (a crash between
                -- link and save), or matched by text: no note was agreed, so
                -- compare from empty. When Obsidian's note is not known, the
                -- owner may have changed this one since: it is sent (again).
                link(id, R or G[1], "")
                note_action(id, G, "", R and R.note)
            else
                import(id, R)
            end
        elseif K.state == "placed" then
            if G then
                if to_link[id] then
                    link(id, K, K.note)
                end
                note_action(id, G, K.note, R and R.note or K.note)
            elseif here == nil then
                if R and clean(R.note) ~= clean(K.note) then
                    holds[#holds + 1] = { op = "hold", id = id }
                end
            elseif args.lost then
                -- Not in a sidecar that never held the link: place it again.
                import(id, R or K)
            elseif R and clean(R.note) ~= clean(K.note) then
                -- Deleted on the device, note changed in Obsidian since:
                -- keep the newer note.
                import(id, R)
            else
                deletes[#deletes + 1] = { op = "delete_there", id = id }
            end
        else -- pending, unplaced
            if G then
                -- Placed meanwhile (a crash before the record was saved)
                -- or highlighted by hand: Obsidian's note was never on the
                -- device, so compare from empty.
                link(id, K, "")
                note_action(id, G, "", R and R.note or K.note)
            elseif R and clean(R.note) ~= clean(K.note) then
                notes[#notes + 1] = { op = "take_note", id = id, keys = {}, note = R.note }
            end
        end
    end

    local out = {}
    for _, list in ipairs({ links, creates, notes, deletes, imports, holds }) do
        for _, a in ipairs(list) do
            out[#out + 1] = a
        end
    end
    return out
end

return Highlights
