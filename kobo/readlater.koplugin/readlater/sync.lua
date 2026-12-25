--[[
The sync. In this order it

  1. sends the links the owner saved, so that one Obsidian already made an
     article of comes down in this same sync
  2. reads the Inbox
  3. compares every article on the device with Obsidian: its highlights and
     notes, its position, the note on it and its move, what the owner did here and
     what changed there both kept. What all of them have to send goes in one
     request
  4. sends the highlights in the owner's own books
  5. downloads the articles that are not on the device
  6. removes the files of the articles that left the Inbox, once everything
     in them is in Obsidian

ctx says what to work with:
  server     a Server (server.lua)
  store      the articles (library.lua)
  books      what was sent from the owner's own books, nil to leave them alone
  ui         the ReaderUI or FileManager on the screen
  sending    true to send what waits and nothing else: no Inbox, no download, no
             file removed
  only       with sending: the articles to look at, a set of ids
  progress(text)  optional: a line for the screen, only for what takes long
  cancelled()     optional: true to stop here

A request that Cobble refuses concerns one thing: it is noted and the sync goes
on. Any other failure stops it: error({ sync_stop = failure }), caught in
Sync.run. The next sync picks up, because every step is safe to repeat.
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local Epub = require("readlater.epub")
local Highlights = require("readlater.highlights")
local Kodoc = require("readlater.kodoc")
local Library = require("readlater.library")
local Server = require("readlater.server")

local Sync = {}

-- Why a highlight from Obsidian is not in the book, for the report and the menu.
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
        -- Articles by id: what Obsidian has, what was moved from here just now,
        -- and those with everything in Obsidian.
        inbox = {}, moved = {}, confirmed = {},
        report = {
            ok = true,
            sent = { links = 0, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 },
            taken = { articles = 0, highlights = 0, notes = 0, positions = 0 },
            placed = 0, unplaced = 0, pending = 0, links = 0, books = 0, removed = 0,
            problems = {},
        },
    }
end

local function count(list, what)
    list[what] = list[what] + 1
end

-- text on one line, not too long.
local function quote(text)
    text = Highlights.trim(text):gsub("%s+", " ")
    local cut = Highlights.cut(text, 60)
    return cut == text and text or cut .. "..."
end

-- A line of the report's "to look at", about an article or not (nil).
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

-- Runs one article's part of a step. A fault in it concerns this article only:
-- it is noted, the article is not confirmed (so its file stays), and the sync
-- goes on.
local function guarded(run, record, fn)
    local ok, err = xpcall(fn, function(e)
        return type(e) == "table" and e or debug.traceback(tostring(e), 2)
    end)
    if type(err) == "table" and err.sync_stop then
        error(err, 0)
    elseif not ok then
        logger.warn("readlater: sync:", err)
        run.confirmed[record.id] = nil
        problem(run, record, "A fault in the plugin (" .. tostring(err):match("^[^\n]*") .. ")")
    end
end

-- Sending. A step is one thing to do: { message = what to send, if anything,
-- what = its name in a problem line, done = what to do once it arrived }.

-- Returns true, or nil and why Cobble refused.
local function post(run, messages)
    check_cancel(run)
    local ok, failure = run.ctx.server:post(messages)
    if not ok and failure.kind ~= "rejected" then
        stop(failure)
    end
    return ok, not ok and failure.error or nil
end

-- Sends the messages of all steps in one request. When it is refused, or there
-- is only one, false: then each goes with its own step.
local function post_together(run, steps)
    local messages = {}
    for _, step in ipairs(steps) do
        messages[#messages + 1] = step.message
    end
    return #messages > 1 and post(run, messages)
end

-- Does one step. Returns whether it was not refused.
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

-- Step 1. A refused link is taken off the list too: it would be refused again.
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

-- Step 3: the comparison.

-- Places the pending highlights of a record in the open book. Returns how many,
-- and what to say about the others.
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

-- A position from Obsidian: go there now when the book is open, else when it is
-- opened. Returns whether that changed the page shown.
local function take_position(ui, record, position)
    if not Kodoc.is_open(ui, record.file) then
        record.remote_progress = position
        return false
    end
    record.progress, record.remote_progress = position, nil
    return Kodoc.jump(ui, position)
end

-- The steps for the highlights of an article; doc is the article in the Inbox,
-- nil when it is not there or not known.
local function add_highlight_steps(run, steps, record, doc, state)
    local ui, report, known = run.ctx.ui, run.report, record.highlights
    local there = Highlights.match(known, doc and doc.highlights or {})
    -- How Obsidian writes the sentence is how it finds the highlight.
    for _, h in ipairs(there) do
        if known[h.id] then
            known[h.id].context = h.context
        end
    end
    local function entry_of(a, state_now)
        return { text = a.text, context = a.context, note = a.note, state = state_now }
    end
    -- What each action does once its message, if it has one, arrived.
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
    local KINDS = { create = "highlight", send_note = "highlight", merge_note = "highlight", delete_there = "unhighlight" }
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

--[[
The step for the position. Each side has moved when it is on another page than
the one both last agreed on, or is finished (1) when that is not. When only one
moved that one wins, also backwards; when both did, the most recent one. The end
of the last page is not finished, so a finished article that is opened again
stays finished.
]]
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
    -- One that waits for the book to be opened is not news.
    elseif take and (state.open or record.remote_progress ~= there) then
        steps[#steps + 1] = { done = function()
            take_position(run.ctx.ui, record, there)
            count(run.report.taken, "positions")
        end }
    end
end

-- The step for the note on the article, merged when both sides changed it.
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

-- The step for where the article goes in Obsidian; a finished one is archived.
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

-- What there is to do for each article on the device, as { record, steps }, and
-- all the steps in one list.
local function compare(run)
    local ctx, articles, all = run.ctx, {}, {}
    for id, record in run.store:each() do
        local doc = run.inbox[id]
        if record.file and not lfs.attributes(record.file, "mode") then
            -- Deleted by hand: not downloaded again while it is in the Inbox.
            if not ctx.sending then
                record.file, record.removed = nil, true
            end
        elseif record.file and (not ctx.only or ctx.only[id]) then
            guarded(run, record, function()
                local steps = {}
                local state = Kodoc.read(ctx.ui, record.file)
                if doc then
                    record.moved = nil -- or it was put back in the Inbox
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

-- Step 3. When the request with everything is refused, each thing is sent alone,
-- and an article is not moved when something else in it was refused.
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

--[[
Step 4: the highlights and notes in the owner's own books, every book KOReader
knows of that is not an article. They only go one way. ctx.books has a record for
each file name, because that is how Obsidian finds the book's note again:

  id     the file name
  sent   { [key] = { note, context } }: what Obsidian has. key names a highlight
         by when it was made and its text. context stays as it was first sent:
         with another one it would be a second entry in Obsidian
  files  { [path] = when its sidecar was written }: a closed book whose sidecar
         is still from then has nothing new and is not read

A highlight that is gone from the device stays in Obsidian.
]]

-- Whether a file is an article: also those of the kobo-readwise plugin, and in
-- "Read later" what an earlier version of this one got.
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

-- What is new in the books, as steps, and how to note down what was looked at.
local function compare_books(run)
    local ui, books = run.ctx.ui, run.ctx.books
    local steps, looked_at = {}, {}
    local function record_of(name)
        if not books:get(name) then
            books:put({ id = name, sent = {}, files = {} })
        end
        return books:get(name)
    end
    local function compare_book(path, name, record)
        if Kodoc.is_open(ui, path) then
            Kodoc.note_contexts(ui)
        end
        local state = Kodoc.read(ui, path)
        for _, h in ipairs(state.highlights) do
            local key = Server.hash(tostring(h.datetime) .. "\0" .. h.text)
            local old = record and record.sent[key]
            local note = h.note or ""
            if not old or Highlights.trim(old.note) ~= Highlights.trim(note) then
                local context = old and (old.context or "") or h.context or ""
                steps[#steps + 1] = {
                    message = Server.message("book_highlight", "", {
                        title = state.title or name:gsub("%.[^.]*$", ""), author = state.author or "", file = name,
                        text = h.text, context = context, note = note, was = old and old.note or "",
                    }),
                    done = function() record_of(name).sent[key] = { note = note, context = context } end,
                }
            end
        end
    end
    for _, path in ipairs(Kodoc.history()) do
        local name = path:match("[^/]*$")
        local record = books:get(name)
        local written = not Kodoc.is_open(ui, path) and Kodoc.sidecar_time(path)
        if written ~= nil and not (written and record and record.files[path] == written) and not is_article(path) then
            guarded(run, { id = path, title = name }, function()
                compare_book(path, name, record)
                looked_at[path] = written or nil
            end)
        end
    end
    return steps, function()
        for path, written in pairs(looked_at) do
            record_of(path:match("[^/]*$")).files[path] = written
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
            problem(run, nil, "Obsidian refused highlights in your books (" .. quote(err) .. ")")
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

-- Step 5: downloads.

-- text as a part of a file name on a FAT file system, at most so many bytes.
local function name_part(text, bytes)
    text = (text or ""):gsub('[%c/\\:%*%?"<>|]', " "):gsub("%s+", " "):gsub("^[. ]+", "")
    return (Highlights.cut(text, bytes):gsub("[. ]+$", ""))
end

-- folder/<title> From <author>.epub for a new article, with " (2)" when there is
-- one already. A file keeps its name for good: other plugins may know a book by
-- its path.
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

-- Step 6: only reached when the whole Inbox was read and nothing stopped.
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
    if ctx.books then
        send_books(run)
    end
    if not ctx.sending then
        download(run)
        remove_left(run)
    end
end

-- Runs a sync and returns its report (new_run). One that stopped has `stopped`,
-- a failure as of Server:ask, or of kind cancelled or save.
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

-- Whether the owner did something that Obsidian does not have yet. ctx as for
-- sending.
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
    return ctx.books ~= nil and #compare_books(run) > 0
end

-- The book of this record was opened: goes to a position that waited for that and
-- places the highlights that did. No network. Returns whether it went to another
-- page.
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
