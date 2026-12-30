-- Every step is safe to repeat, so the next sync picks up what this one did not finish. A
-- file only leaves the device when everything in it is in Obsidian.

local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local Epub = require("cobble.epub")
local Highlights = require("cobble.highlights")
local Kodoc = require("cobble.kodoc")
local Library = require("cobble.library")
local Server = require("cobble.server")

local Sync = {}

local UNPLACED = {
    not_found = "not found in the text",
    ambiguous = "found more than once",
    mismatch = "the text here differs from Obsidian's",
}
function Sync.unplaced(reason)
    return UNPLACED[reason] or tostring(reason)
end

local function new_run(ctx)
    return {
        ctx = ctx, store = ctx.store,
        inbox = {}, moved = {}, confirmed = {},
        report = {
            ok = true,
            sent = { links = 0, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 },
            taken = { articles = 0, highlights = 0, notes = 0, positions = 0 },
            placed = 0, unplaced = 0, pending = 0, links = 0, books = 0, words = 0, removed = 0,
            problems = {},
        },
    }
end

local function count(list, what)
    list[what] = list[what] + 1
end

local function quote(text)
    text = Highlights.trim(text):gsub("%s+", " ")
    local cut = Highlights.cut(text, 60)
    return cut == text and text or cut .. "..."
end

local function problem(run, record, text)
    table.insert(run.report.problems, { title = record and record.title, text = text })
end

local function stop(failure)
    error({ sync_stop = failure }, 0)
end

local function check_cancel(run)
    if run.ctx.cancelled and run.ctx.cancelled() then
        stop({ kind = "cancelled" })
    end
end

local function save(store)
    local ok, err = store:save()
    if not ok then
        stop({ kind = "save", error = err })
    end
end

-- A fault in one article does not stop the others, and its file stays.
local function guarded(run, record, fn)
    local ok, err = xpcall(fn, function(e)
        return type(e) == "table" and e or debug.traceback(tostring(e), 2)
    end)
    if type(err) == "table" and err.sync_stop then
        error(err, 0)
    elseif not ok then
        logger.warn("cobble: sync:", err)
        run.confirmed[record.id] = nil
        problem(run, record, "A fault in the plugin (" .. tostring(err):match("^[^\n]*") .. ")")
    end
end

local function post(run, messages)
    check_cancel(run)
    local ok, failure = run.ctx.server:post(messages)
    if not ok and failure.kind ~= "rejected" then
        stop(failure)
    end
    return ok, not ok and failure.error or nil
end

-- False when Cobble refuses one of them: then each step is sent alone.
local function post_together(run, steps)
    local messages = {}
    for _, step in ipairs(steps) do
        messages[#messages + 1] = step.message
    end
    return #messages > 1 and post(run, messages)
end

local function finish(run, record, step, is_sent)
    if step.message and not is_sent then
        local ok, err = post(run, { step.message })
        if not ok then
            problem(run, record, "Obsidian refused " .. step.what .. " (" .. quote(err) .. ")")
            return false
        end
    end
    step.done()
    return true
end

-- A refused link is taken off the list too: it would be refused again.
local function send_links(run)
    local steps = {}
    for _, url in ipairs(run.store:links()) do
        steps[#steps + 1] = {
            what = "the link " .. url,
            message = Server.message("save_link", "", { url = url }),
            done = function() count(run.report.sent, "links") end,
        }
    end
    if #steps == 0 then
        return
    end
    local is_sent = post_together(run, steps)
    for _, step in ipairs(steps) do
        finish(run, nil, step, is_sent)
        run.store:remove_link(step.message.body.url)
    end
    save(run.store)
end

local function place(ui, record)
    local placed, lines = 0, {}
    for id, entry in pairs(record.highlights) do
        if entry.state == "pending" then
            local pos0, pos1, text = Highlights.find(entry, Kodoc.book(ui))
            if pos0 then
                Kodoc.add(ui, id, entry, pos0, pos1, text)
                entry.state, entry.reason = "placed", nil
                placed = placed + 1
            else
                entry.state, entry.reason = "unplaced", pos1
                lines[#lines + 1] = "A highlight from Obsidian was not placed (" .. Sync.unplaced(pos1) .. "): "
                    .. quote(entry.text)
            end
        end
    end
    return placed, lines
end

local function take_position(ui, record, position)
    if not Kodoc.is_open(ui, record.file) then
        record.remote_progress = position
        return false
    end
    record.progress, record.remote_progress = position, nil
    return Kodoc.jump(ui, position)
end

local function add_highlight_steps(run, steps, record, doc, state)
    local ui, report, known = run.ctx.ui, run.report, record.highlights
    local there = Highlights.match(known, doc and doc.highlights or {})
    -- Obsidian finds a highlight by the sentence as it is written there.
    for _, h in ipairs(there) do
        if known[h.id] then
            known[h.id].context, known[h.id].again = h.context, nil
        end
    end
    local function entry_of(a, state_now)
        return { text = a.text, context = a.context, note = a.note, state = state_now }
    end
    local DONE = {
        link = function(a)
            Kodoc.link(ui, record.file, a.keys, a.id)
            known[a.id] = entry_of(a, "placed")
        end,
        create = function(a)
            local id = Server.highlight_id(record.id, a.text, a.context)
            known[id] = known[id] or entry_of(a, "placed")
            count(report.sent, "highlights")
            Kodoc.link(ui, record.file, a.keys, id)
        end,
        send_again = function(a)
            known[a.id] = entry_of(a, "placed")
            count(report.sent, "highlights")
        end,
        send_note = function(a)
            Kodoc.set_note(ui, record.file, a.keys, a.note)
            known[a.id].note = a.note
            count(report.sent, "notes")
        end,
        take_note = function(a)
            Kodoc.set_note(ui, record.file, a.keys, a.note)
            known[a.id].note = a.note
            count(report.taken, "notes")
        end,
        delete_there = function(a)
            known[a.id] = nil
            count(report.sent, "deleted")
        end,
        import = function(a)
            known[a.id] = entry_of(a, "pending")
            count(report.taken, "highlights")
        end,
    }
    DONE.merge_note = DONE.send_note
    local KINDS = { create = "highlight", send_again = "highlight", send_note = "highlight", merge_note = "highlight",
        delete_there = "unhighlight" }
    local before = #steps
    for _, a in ipairs(Highlights.plan(known, state.highlights, there, not state.linked)) do
        steps[#steps + 1] = {
            what = (a.op == "delete_there" and "to delete a highlight: " or "a highlight or its note: ") .. quote(a.text),
            message = KINDS[a.op] and Server.message(KINDS[a.op], record.id,
                { text = a.text, context = a.context, note = a.note, was = a.was or "" }),
            done = function() DONE[a.op](a) end,
        }
    end
    if state.open then
        local has_changes = #steps > before
        steps[#steps + 1] = { done = function()
            local placed, lines = place(ui, record)
            report.placed = report.placed + placed
            for _, line in ipairs(lines) do
                problem(run, record, line)
            end
            if has_changes or placed > 0 then
                Kodoc.save(ui)
            end
        end }
    end
end

-- When both sides moved, the most recent one wins. The end of the last page is not
-- finished, so a finished article that is opened again stays finished.
local function add_position_step(run, steps, record, doc, state)
    local agreed = record.progress or 0
    local here, there = state.progress or agreed, doc and doc.progress or agreed
    -- A book that was never opened has no pages yet.
    local pages = state.pages or 100
    local function is_other(position, from)
        return Kodoc.page(position, pages) ~= Kodoc.page(from, pages) or position >= 1 and from < 1
    end
    local send, take = is_other(here, agreed), is_other(there, agreed)
    if send and take then
        if not is_other(here, there) and not is_other(there, here) then
            record.progress = there
            return
        end
        send = os.date("!%Y-%m-%dT%H:%M:%SZ", state.last_read) > (doc.progress_at or "")
    end
    if send then
        steps[#steps + 1] = {
            what = "the reading position",
            message = Server.message("progress", record.id, { value = here }, state.last_read),
            done = function()
                record.progress, record.remote_progress = here, nil
                count(run.report.sent, "positions")
            end,
        }
    elseif take and (state.open or record.remote_progress ~= there) then
        steps[#steps + 1] = { done = function()
            take_position(run.ctx.ui, record, there)
            count(run.report.taken, "positions")
        end }
    end
end

local function add_note_step(run, steps, record, doc)
    local agreed = record.note or ""
    local there = doc and doc.note or agreed
    local note = record.edits and record.edits.note
    if not note or Highlights.trim(note) == Highlights.trim(there) then
        record.note = there
        Library.set_edit(record, "note", nil)
        return
    end
    if Highlights.trim(there) ~= Highlights.trim(agreed) then
        note = Highlights.merge_notes(note, there)
    end
    steps[#steps + 1] = {
        what = "the note",
        message = Server.message("article_note", record.id, { text = note, was = there }),
        done = function()
            record.note = note
            Library.set_edit(record, "note", nil)
            count(run.report.sent, "edits")
        end,
    }
end

local function add_move_step(run, steps, record, state)
    local to = state.finished and "archive" or record.edits and record.edits.location
    if to == record.moved then
        Library.set_edit(record, "location", nil)
    elseif to then
        steps[#steps + 1] = {
            what = "the move", is_move = true,
            message = Server.message("move", record.id, { to = to }),
            done = function()
                Library.set_edit(record, "location", nil)
                record.moved, run.moved[record.id] = to, true
                count(run.report.sent, "moved")
            end,
        }
    end
end

local function compare(run)
    local ctx, articles, all = run.ctx, {}, {}
    for id, record in run.store:each() do
        local doc = run.inbox[id]
        if record.file and not lfs.attributes(record.file, "mode") then
            -- Deleted by hand: not downloaded again.
            if not ctx.sending then
                record.file, record.removed = nil, true
            end
        elseif record.file and (not ctx.only or ctx.only[id]) then
            guarded(run, record, function()
                local steps = {}
                local state = Kodoc.read(ctx.ui, record.file)
                if doc then
                    record.moved = nil
                    record.title, record.author = doc.title, doc.author
                end
                add_highlight_steps(run, steps, record, doc, state)
                -- The place in an open book changes with every page.
                if not (ctx.only and state.open) then
                    add_position_step(run, steps, record, doc, state)
                end
                add_note_step(run, steps, record, doc)
                add_move_step(run, steps, record, state)
                articles[#articles + 1] = { record = record, steps = steps }
                for _, step in ipairs(steps) do
                    all[#all + 1] = step
                end
            end)
        end
    end
    return articles, all
end

local function sync_articles(run)
    local articles, all = compare(run)
    local is_sent = post_together(run, all)
    for _, article in ipairs(articles) do
        local record = article.record
        guarded(run, record, function()
            local is_whole = true
            for _, step in ipairs(article.steps) do
                if is_whole or not step.is_move then
                    is_whole = finish(run, record, step, is_sent) and is_whole
                end
            end
            run.confirmed[record.id] = is_whole
        end)
    end
    save(run.store)
end

-- Also those of kobo-readwise and of an earlier version of this plugin.
local function is_article(path)
    local home = Library.home()
    for _, folder in ipairs({ Library.settings():get("folder"), home .. "/Read later", home .. "/Readwise" }) do
        folder = (require("ffi/util").realpath(folder) or folder) .. "/"
        if path:sub(1, #folder) == folder then
            return true
        end
    end
    return false
end

function Sync.book(books, path)
    if is_article(path) then
        return nil
    end
    local name = path:match("[^/]*$")
    if not books:get(name) then
        books:put({ id = name, sent = {}, files = {} })
    end
    return books:get(name)
end

local function compare_books(run)
    local ui, books = run.ctx.ui, run.ctx.books
    local steps, looked_at = {}, {}
    local function compare_book(path, record)
        if Kodoc.is_open(ui, path) then
            Kodoc.note_contexts(ui)
        end
        local state = Kodoc.read(ui, path)
        local function add(kind, body, done)
            body.title, body.author = state.title or record.id:gsub("%.[^.]*$", ""), state.author or ""
            body.file = record.id
            steps[#steps + 1] = { message = Server.message(kind, "", body), done = done }
        end
        local text = record.edits and record.edits.note
        if text then
            add("book_note", { text = text, was = record.note or "" }, function()
                record.note = text
                Library.set_edit(record, "note", nil)
            end)
        end
        for _, h in ipairs(state.highlights) do
            local key = Server.hash(tostring(h.datetime) .. "\0" .. h.text)
            local old = record.sent[key]
            local note = h.note or ""
            if not old or old.again or Highlights.trim(old.note) ~= Highlights.trim(note) then
                -- The one that was sent first: another one would be a second entry in Obsidian.
                local context = old and (old.context or "") or h.context or ""
                add("book_highlight", { text = h.text, context = context, note = note, was = old and old.note or "" },
                    function() record.sent[key] = { note = note, context = context } end)
            end
        end
    end
    -- An article is no book, whatever folder it is in. The history has real paths.
    local articles = {}
    for _, article in run.store:each() do
        if article.file then
            articles[require("ffi/util").realpath(article.file) or article.file] = true
        end
    end
    for _, path in ipairs(Kodoc.history(run.ctx.only)) do
        local written = not Kodoc.is_open(ui, path) and Kodoc.sidecar_time(path)
        local record = written ~= nil and not articles[path] and Sync.book(books, path)
        if record and (record.edits or not written or record.files[path] ~= written) then
            guarded(run, { id = path, title = record.id }, function()
                compare_book(path, record)
                looked_at[path] = written or nil
            end)
        end
    end
    return steps, function()
        for path, written in pairs(looked_at) do
            Sync.book(books, path).files[path] = written
        end
        return next(looked_at) ~= nil
    end
end

local function send_books(run)
    local steps, note_down = compare_books(run)
    if #steps > 0 then
        local messages = {}
        for i, step in ipairs(steps) do
            messages[i] = step.message
        end
        local ok, err = post(run, messages)
        if not ok then
            problem(run, nil, "Obsidian refused highlights or notes in your books (" .. quote(err) .. ")")
            return
        end
        for _, step in ipairs(steps) do
            step.done()
        end
        run.report.books = #steps
    end
    if note_down() or #steps > 0 then
        save(run.ctx.books)
    end
end

-- The words of KOReader's vocabulary builder since the last one that was sent, and the time
-- of the newest. A word that you save once more gets a new time.
local function new_words()
    local path = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    if not lfs.attributes(path, "mode") then
        return {}
    end
    local db = SQ3.open(path)
    local rows = db:exec(string.format([[
        SELECT word, create_time, prev_context, next_context, highlight FROM vocabulary
        WHERE create_time > %d ORDER BY create_time]], Library.settings():get("last_word")))
    db:close()
    local words = {}
    for i, word in ipairs(rows and rows.word or {}) do
        -- In a PDF these come without the space next to the word.
        local before = (rows.prev_context[i] or ""):gsub("[%w,.;:!?]$", "%0 ")
        local after = (rows.next_context[i] or ""):gsub("^%w", " %0")
        words[i] = { text = word, context = Highlights.sentence(before, rows.highlight[i] or word, after) }
    end
    return words, rows and tonumber(rows.create_time[#words])
end

-- What a FAT file system takes.
local function name_part(text, bytes)
    text = (text or ""):gsub('[%c/\\:%*%?"<>|]', " "):gsub("%s+", " "):gsub("^[. ]+", "")
    return (Highlights.cut(text, bytes):gsub("[. ]+$", ""))
end

-- A file keeps its name for good: other plugins may know a book by its path.
local function new_path(folder, doc)
    local name, author = name_part(doc.title, 80), name_part(doc.author, 40)
    local base = folder .. "/" .. (name == "" and "Untitled" or name) .. (author == "" and "" or " From " .. author)
    local path, n = base .. ".epub", 1
    while lfs.attributes(path, "mode") do
        n = n + 1
        path = base .. " (" .. n .. ").epub"
    end
    return path
end

local function download(run)
    local folder = Library.settings():get("folder")
    local docs = {}
    for id, doc in pairs(run.inbox) do
        local record = run.store:get(id)
        if not record or not record.file and not record.removed then
            docs[#docs + 1] = doc
        end
    end
    table.sort(docs, function(a, b) return a.id < b.id end)
    if #docs > 0 then
        util.makePath(folder)
    end
    for i, doc in ipairs(docs) do
        local label = string.format("Downloading %d of %d: %s", i, #docs, quote(doc.title))
        local function progress(text)
            check_cancel(run)
            if run.ctx.progress then
                run.ctx.progress(text)
            end
        end
        progress(label)
        guarded(run, doc, function()
            local path = new_path(folder, doc)
            Epub.build(doc, path, function(picture, pictures)
                progress(string.format("%s, picture %d of %d", label, picture, pictures))
            end)
            local record = {
                id = doc.id, file = path, title = doc.title, author = doc.author, note = doc.note, highlights = {},
                progress = doc.progress, remote_progress = doc.progress > 0 and doc.progress or nil,
            }
            for _, h in ipairs(doc.highlights) do
                record.highlights[h.id] = { text = h.text, context = h.context, note = h.note, state = "pending" }
                count(run.report.taken, "highlights")
            end
            run.store:put(record)
            count(run.report.taken, "articles")
        end)
        save(run.store)
    end
end

local function remove_left(run)
    check_cancel(run)
    for id, record in run.store:each() do
        local has_left = not run.inbox[id] or run.moved[id]
        if has_left and not record.file then
            run.store:forget(id)
        elseif has_left and Kodoc.is_open(run.ctx.ui, record.file) then
            problem(run, record, "Kept on the device, it is open. It leaves after it is closed and you sync again.")
        elseif has_left and not run.confirmed[id] then
            problem(run, record, "Kept on the device until everything in it is in Obsidian")
        elseif has_left then
            guarded(run, record, function()
                Kodoc.remove_file(record.file)
                run.store:forget(id)
                count(run.report, "removed")
            end)
        end
    end
    save(run.store)
end

local function everything(run)
    local ctx = run.ctx
    send_links(run)
    if not ctx.sending then
        check_cancel(run)
        local articles, failure = ctx.server:inbox()
        if not articles then
            stop(failure)
        end
        for _, doc in ipairs(articles) do
            run.inbox[doc.id] = doc
        end
    end
    sync_articles(run)
    send_books(run)
    if not ctx.only then
        guarded(run, { id = "words", title = "Words" }, function()
            local words, newest = new_words()
            if #words == 0 then
                return
            end
            local ok, err = post(run, { Server.message("words", "", { words = words }) })
            if not ok then
                problem(run, nil, "Obsidian refused the new words (" .. quote(err) .. ")")
                return
            end
            Library.settings():set("last_word", newest)
            run.report.words = #words
        end)
    end
    if not ctx.sending then
        download(run)
        remove_left(run)
    end
end

function Sync.run(ctx)
    local run = new_run(ctx)
    local report = run.report
    local ok, err = pcall(everything, run)
    if not ok then
        if type(err) ~= "table" or not err.sync_stop then
            error(err, 0)
        end
        ctx.store:save()
        report.ok, report.stopped = false, err.sync_stop
    end
    report.links = #ctx.store:links()
    for _, record in ctx.store:each() do
        for _, entry in pairs(record.highlights or {}) do
            if entry.state ~= "placed" then
                count(report, entry.state)
            end
        end
    end
    return report
end

function Sync.waiting(ctx)
    if #ctx.store:links() > 0 then
        return true
    end
    local run = new_run(ctx)
    local _, steps = compare(run)
    for _, step in ipairs(steps) do
        if step.message then
            return true
        end
    end
    return #compare_books(run) > 0 or not ctx.only and #new_words() > 0
end

function Sync.opened(store, record, ui)
    local position = record.remote_progress
    local has_moved = position ~= nil and take_position(ui, record, position)
    local placed, lines = place(ui, record)
    if placed > 0 then
        Kodoc.save(ui)
    end
    if position or placed + #lines > 0 then
        store:save()
    end
    return has_moved
end

return Sync
