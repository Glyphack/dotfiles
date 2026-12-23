local T = require("helper")
local H = require("readlater.highlights")

local function plan(known, here, there, extra)
    local args = { known = known, here = here, there = there }
    for k, v in pairs(extra or {}) do args[k] = v end
    return H.plan(args)
end

local function ops(actions)
    local out = {}
    for i, a in ipairs(actions) do out[i] = a.op .. ":" .. tostring(a.id or a.key) end
    return table.concat(out, " ")
end

local function placed(text, note)
    return { text = text, note = note, state = "placed" }
end

T.case("is_highlight: text and a drawer", function()
    T.truthy(H.is_highlight({ text = "a", drawer = "lighten" }))
    T.falsy(H.is_highlight({ text = "in Chapter 1" }), "a page bookmark has no drawer")
    T.falsy(H.is_highlight({ drawer = "lighten" }))
    T.falsy(H.is_highlight({ text = "", drawer = "lighten" }))
    T.falsy(H.is_highlight(nil))
end)

T.case("merge_notes keeps both and says which is which", function()
    T.eq(H.merge_notes("mine", "theirs"), "On the Kobo:\nmine\n\nIn Obsidian:\ntheirs")
    T.eq(H.merge_notes(" same ", "same"), "same")
    T.eq(H.merge_notes("", "theirs"), "theirs")
    T.eq(H.merge_notes("mine", nil), "mine")
    T.eq(H.merge_notes(nil, nil), "")
end)

T.case("nothing at all", function()
    T.same(plan(nil, {}, nil), {})
    T.same(plan({}, nil, nil), {})
    T.same(plan({}, {}, {}), {})
end)

T.case("a new device highlight is created", function()
    local a = plan({}, { { key = "k1", text = "Hello world", note = "n" } }, nil)
    T.same(a, { { op = "create", key = "k1", keys = { "k1" }, text = "Hello world", context = "", note = "n" } })
end)

T.case("the same passage highlighted twice on the device: one create", function()
    local a = plan({}, {
        { key = "k1", text = "Hello  world", note = "first" },
        { key = "k2", text = "Hello world", note = "second" },
        { key = "k3", text = "Other", note = nil },
    }, nil)
    T.eq(#a, 2)
    T.same(a[1], { op = "create", key = "k1", keys = { "k1", "k2" }, text = "Hello  world", context = "", note = "first\n\nsecond" })
    T.same(a[2], { op = "create", key = "k3", keys = { "k3" }, text = "Other", context = "", note = "" })
end)

T.case("in sync: nothing to do", function()
    local known = { r1 = placed("Hello", "n") }
    T.same(plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "n " } }, {}), {})
    T.same(plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "n" } },
        { { id = "r1", text = "Hello", note = "n" } }), {}, "fetched but unchanged")
end)

T.case("nil and empty notes are the same", function()
    local known = { r1 = placed("Hello", nil) }
    T.same(plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "  " } },
        { { id = "r1", text = "Hello", note = "" } }), {})
end)

T.case("only the device changed the note: send", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "new" } }, nil)
    T.same(a, { { op = "send_note", id = "r1", keys = {}, note = "new" } })
    a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "new" } },
        { { id = "r1", text = "Hello", note = "old" } })
    T.same(a, { { op = "send_note", id = "r1", keys = {}, note = "new" } })
end)

T.case("the device cleared the note: send the empty note", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = nil } }, nil)
    T.same(a, { { op = "send_note", id = "r1", keys = {}, note = "" } })
end)

T.case("only Obsidian changed the note: take", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "old" } },
        { { id = "r1", text = "Hello", note = "theirs" } })
    T.same(a, { { op = "take_note", id = "r1", keys = { "k1" }, note = "theirs" } })
end)

T.case("both changed differently: merge to both sides", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "mine" } },
        { { id = "r1", text = "Hello", note = "theirs" } })
    T.same(a, { { op = "merge_note", id = "r1", keys = { "k1" },
        note = "On the Kobo:\nmine\n\nIn Obsidian:\ntheirs" } })
end)

T.case("both changed to the same text: only the record", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "same" } },
        { { id = "r1", text = "Hello", note = " same" } })
    T.same(a, { { op = "take_note", id = "r1", keys = {}, note = " same" } })
end)

T.case("one side cleared, the other edited: the edit wins", function()
    local known = { r1 = placed("Hello", "old") }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "" } },
        { { id = "r1", text = "Hello", note = "edited" } })
    T.same(a, { { op = "take_note", id = "r1", keys = { "k1" }, note = "edited" } })
    a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "edited" } },
        { { id = "r1", text = "Hello", note = nil } })
    T.same(a, { { op = "send_note", id = "r1", keys = {}, note = "edited" } })
end)

T.case("deleted on the device: delete in Obsidian, never import", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil) }
    local here = { { key = "k2", readlater_id = "r2", text = "Other" } }
    T.same(plan(known, here, nil), { { op = "delete_there", id = "r1" } })
    T.same(plan(known, here, { { id = "r1", text = "Hello", note = "n" } }), { { op = "delete_there", id = "r1" } },
        "fetched again before Obsidian confirmed: still a delete, not an import")
end)

T.case("deleted on the device but the note changed in Obsidian: it comes back", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil) }
    local here = { { key = "k2", readlater_id = "r2", text = "Other" } }
    T.same(plan(known, here, { { id = "r1", text = "Hello", note = "newer" } }),
        { { op = "import", id = "r1", text = "Hello", note = "newer" } })
end)

T.case("unreadable device side: never a delete, never a create", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil) }
    T.same(plan(known, nil, nil), {})
    T.same(plan(known, nil, { { id = "r2", text = "Other", note = nil } }), {})
end)

T.case("unreadable device side and a note changed in Obsidian: hold", function()
    local known = { r1 = placed("Hello", "n") }
    T.same(plan(known, nil, { { id = "r1", text = "Hello", note = "theirs" } }),
        { { op = "hold", id = "r1" } })
end)

T.case("every linked highlight missing from a sidecar with the mark: all deleted", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil), r3 = { text = "P", state = "pending" } }
    T.eq(ops(plan(known, {}, nil)), "delete_there:r1 delete_there:r2")
    T.eq(ops(plan(known, {}, nil, { lost = false })), "delete_there:r1 delete_there:r2")
end)

T.case("lost sidecar (no linked mark): placed highlights are placed again, never deleted", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil), r3 = { text = "P", state = "pending" } }
    local a = plan(known, {}, { { id = "r2", text = "Other text", note = "fresh" } }, { lost = true })
    T.same(a, {
        { op = "import", id = "r1", text = "Hello", note = "n" },
        { op = "import", id = "r2", text = "Other text", note = "fresh" },
    }, "from the record, or from Obsidian when that is known")
end)

T.case("lost sidecar: highlights the device has are compared as usual", function()
    local known = { r1 = placed("Hello", "n"), r2 = placed("Other", nil) }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "mine" } }, nil, { lost = true })
    T.same(a, {
        { op = "send_note", id = "r1", keys = {}, note = "mine" },
        { op = "import", id = "r2", text = "Other" },
    })
    T.same(plan(known, nil, nil, { lost = true }), {}, "an unreadable side still does nothing")
end)

T.case("import what Obsidian has and the device does not", function()
    local a = plan({}, {}, { { id = "r9", text = "New one", note = "x" } })
    T.same(a, { { op = "import", id = "r9", text = "New one", note = "x" } })
    T.same(plan({}, nil, { { id = "r9", text = "New one" } }),
        { { op = "import", id = "r9", text = "New one" } }, "also for a book never opened")
end)

T.case("pending: not imported again; a note change in Obsidian updates the record only", function()
    local known = { r1 = { text = "Hello", note = "old", state = "pending" } }
    T.same(plan(known, {}, { { id = "r1", text = "Hello", note = "old" } }), {})
    T.same(plan(known, {}, { { id = "r1", text = "Hello", note = "new" } }),
        { { op = "take_note", id = "r1", keys = {}, note = "new" } })
    T.same(plan(known, nil, { { id = "r1", text = "Hello", note = "new" } }),
        { { op = "take_note", id = "r1", keys = {}, note = "new" } })
    T.same(plan(known, {}, nil), {}, "absent from the device is normal for pending")
end)

T.case("unplaced: same as pending", function()
    local known = { r1 = { text = "Hello", note = nil, state = "unplaced", reason = "not_found" } }
    T.same(plan(known, {}, { { id = "r1", text = "Hello", note = "new" } }),
        { { op = "take_note", id = "r1", keys = {}, note = "new" } })
    T.same(plan(known, {}, nil), {})
end)

T.case("pending but already on the device (crash before save): link, compare from empty", function()
    local known = { r1 = { text = "Hello", note = "theirs", state = "pending" } }
    local a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "mine" } }, nil)
    T.same(a, {
        { op = "link", id = "r1", keys = {}, text = "Hello", context = "", note = "" },
        { op = "merge_note", id = "r1", keys = { "k1" }, note = "On the Kobo:\nmine\n\nIn Obsidian:\ntheirs" },
    })
    a = plan(known, { { key = "k1", readlater_id = "r1", text = "Hello", note = "theirs" } }, nil)
    T.same(a, {
        { op = "link", id = "r1", keys = {}, text = "Hello", context = "", note = "" },
        { op = "take_note", id = "r1", keys = {}, note = "theirs" },
    })
end)

T.case("an unlinked device highlight of a pending passage is linked, not created", function()
    local known = { r1 = { text = "Hello  world", note = "theirs", state = "unplaced" } }
    local a = plan(known, { { key = "k1", text = "Hello world", note = nil } }, nil)
    T.same(a, {
        { op = "link", id = "r1", keys = { "k1" }, text = "Hello  world", context = "", note = "" },
        { op = "take_note", id = "r1", keys = { "k1" }, note = "theirs" },
    })
end)

T.case("an unlinked device highlight of a fetched unknown passage is linked, not imported", function()
    local a = plan({}, { { key = "k1", text = "Hello", note = "mine" } },
        { { id = "r1", text = "Hello", note = nil } })
    T.same(a, {
        { op = "link", id = "r1", keys = { "k1" }, text = "Hello", context = "", note = "" },
        { op = "send_note", id = "r1", keys = {}, note = "mine" },
    })
end)

T.case("a duplicate of a placed passage joins its group", function()
    local known = { r1 = placed("Hello", "n") }
    local a = plan(known, {
        { key = "k1", readlater_id = "r1", text = "Hello", note = "n" },
        { key = "k2", text = "Hello", note = "other" },
    }, nil)
    T.same(a, {
        { op = "link", id = "r1", keys = { "k2" }, text = "Hello", context = "", note = "n" },
        { op = "send_note", id = "r1", keys = { "k1", "k2" }, note = "n\n\nother" },
    })
end)

T.case("a group: deleting one copy deletes nothing", function()
    local known = { r1 = placed("Hello", "n") }
    T.same(plan(known, { { key = "k2", readlater_id = "r1", text = "Hello", note = "n" } }, {}), {})
end)

T.case("a group: clearing the note of one copy loses nothing", function()
    local known = { r1 = placed("Hello", "n") }
    local a = plan(known, {
        { key = "k1", readlater_id = "r1", text = "Hello", note = "n" },
        { key = "k2", readlater_id = "r1", text = "Hello", note = nil },
    }, nil)
    T.same(a, {})
end)

T.case("a group: a note change in Obsidian reaches every copy", function()
    local known = { r1 = placed("Hello", "n") }
    local a = plan(known, {
        { key = "k1", readlater_id = "r1", text = "Hello", note = "n" },
        { key = "k2", readlater_id = "r1", text = "Hello", note = "n" },
    }, { { id = "r1", text = "Hello", note = "theirs" } })
    T.same(a, { { op = "take_note", id = "r1", keys = { "k1", "k2" }, note = "theirs" } })
end)

T.case("a group after a send is stable", function()
    local known = { r1 = placed("Hello", "n\n\nother") }
    T.same(plan(known, {
        { key = "k1", readlater_id = "r1", text = "Hello", note = "n\n\nother" },
        { key = "k2", readlater_id = "r1", text = "Hello", note = "n\n\nother" },
    }, {}), {})
end)

T.case("after a two copy create the group is stable", function()
    local here = {
        { key = "k1", text = "Hello", note = "first" },
        { key = "k2", text = "Hello", note = "second" },
    }
    local c = plan({}, here, nil)[1]
    T.eq(c.note, "first\n\nsecond")
    local entry = placed(c.text, c.note)
    here[1].readlater_id, here[2].readlater_id = "r1", "r1"
    T.same(plan({ r1 = entry }, here, nil), {})
end)

T.case("linked on the device, record lost, Obsidian not asked: link, and send the note", function()
    local a = plan({}, { { key = "k1", readlater_id = "r1", text = "Hello", note = "mine" } }, nil)
    T.same(a, { { op = "link", id = "r1", keys = {}, text = "Hello", context = "", note = "" },
        { op = "send_note", id = "r1", keys = {}, note = "mine" } })
end)

T.case("linked on the device, record lost, fetched: link and compare from empty", function()
    local a = plan({}, { { key = "k1", readlater_id = "r1", text = "Hello", note = "mine" } },
        { { id = "r1", text = "Hello", note = "mine" } })
    T.same(a, {
        { op = "link", id = "r1", keys = {}, text = "Hello", context = "", note = "" },
        { op = "take_note", id = "r1", keys = {}, note = "mine" },
    })
end)

T.case("actions come in a fixed order", function()
    local known = {
        a = placed("A", "x"), b = placed("B", nil), d = placed("D", nil),
    }
    local here = {
        { key = "ka", readlater_id = "a", text = "A", note = "y" },
        { key = "kd", readlater_id = "d", text = "D" },
        { key = "kn", text = "New" },
    }
    local there = { { id = "z", text = "Z" }, { id = "b", text = "B" } }
    T.eq(ops(plan(known, here, there)), "create:kn send_note:a delete_there:b import:z")
end)

-- A highlight is its passage and its sentence.
local function in_sentence(context, note)
    return { text = "boat", context = context, note = note, state = "placed" }
end

T.case("context: the same word in two sentences is two highlights, in one sentence one", function()
    local a = plan({}, {
        { key = "k1", text = "boat", context = "The first boat." },
        { key = "k2", text = "boat", context = "The second boat." },
        { key = "k3", text = "boat", context = "The  second boat" },
    })
    T.eq(ops(a), "create:k1 create:k2")
    T.same(a[2].keys, { "k2", "k3" })
    T.eq(a[1].context, "The first boat.")
    T.eq(a[2].context, "The second boat.")
end)

T.case("context: a device highlight is linked to the one with its sentence, or one that can be it", function()
    local known = { r1 = in_sentence("The first boat."), r2 = in_sentence("The second boat.") }
    local a = plan(known, { { key = "k", text = "boat", context = "The *second* boat" } })
    T.eq(a[1].op .. a[1].id, "linkr2")
    -- Highlighted before its sentence was known: some one of them, no copy.
    a = plan(known, { { key = "k", text = "boat" } })
    T.eq(a[1].op .. a[1].id, "linkr1")
    a = plan(known, { { key = "k", text = "boat", context = "Another boat altogether." } })
    T.eq(ops(a):match("%S+"), "create:k")
    a = plan({ r1 = in_sentence("The first boat.", "x") }, { { key = "k", readlater_id = "r1", text = "boat", note = "y" } },
        { { id = "r1", text = "boat", context = "The first boat.", note = "z" } })
    T.eq(a[1].note, "On the Kobo:\ny\n\nIn Obsidian:\nz")
end)

T.case("match: a sentence written another way is still the highlight the record knows", function()
    local known = { r1 = in_sentence("The first boat."), r2 = in_sentence("The second boat.") }
    local out = H.match(known, {
        { id = "x1", text = "boat", context = "The **first** boat" },
        { id = "r2", text = "boat", context = "The second boat.", note = "n" },
        { id = "x3", text = "boat", context = "The third boat." },
        { id = "x4", text = "boat", context = "the second boat" },
        { id = "x5", text = "boat", context = "The second boat", note = "of its own" },
    })
    local ids = {}
    for i, h in ipairs(out) do ids[i] = h.id end
    T.eq(table.concat(ids, " "), "r2 r1 x3 x5", "x4 is r2 again and says nothing, x5 has a note")
    T.same(H.match({}, {}), {})
    T.eq(#H.match({}, { { id = "x", text = "a" } }), 1)
end)
