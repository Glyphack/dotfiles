local Event = require("ui/event")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")

local RUN = os.getenv("E2E")
local test

local function read(pattern)
    local pipe = io.popen("cat " .. pattern .. " 2>/dev/null")
    local text = pipe:read("*a")
    pipe:close()
    return text
end

local function wait_for(what, find)
    for _ = 1, 100 do
        local found = find()
        if found then
            return found
        end
        UIManager:scheduleIn(0.1, test)
        coroutine.yield()
    end
    error("waited 10 seconds for " .. what)
end

local function shown()
    local stack = UIManager._window_stack
    local top = stack[#stack].widget
    return tostring(top.title or top.text or ""), top
end

local function dismiss(message)
    UIManager:close(wait_for(message, function()
        local text, dialog = shown()
        return text:find(message, 1, true) == 1 and dialog
    end))
end

local function tap(ui, ...)
    local items = {}
    ui.cobble:addToMainMenu(items)
    local item = items.cobble
    for _, name in ipairs({ ... }) do
        local found
        for _, entry in ipairs(item.sub_item_table or item.sub_item_table_func()) do
            if (entry.text or entry.text_func()) == name then
                found = entry
            end
        end
        item = assert(found, "no menu entry " .. name)
    end
    local nothing = function() end
    item.callback({ updateItems = nothing, closeMenu = nothing })
end

local function highlight_and_note(book, passage, file)
    if ReaderUI.instance then
        ReaderUI.instance:switchDocument(book)
    else
        ReaderUI:showReader(book)
    end
    local reader = wait_for("the book", function()
        local open = ReaderUI.instance
        return open and open.document and open.document.file == book and open
    end)
    local place = wait_for("the text of the book", function()
        return (reader.document:findAllText(passage, true, 0, 1, false) or {})[1]
    end)
    reader.highlight.selected_text = { text = passage, pos0 = place.start, pos1 = place["end"] }
    local item = reader.annotation.annotations[reader.highlight:saveHighlight()]
    wait_for("the highlight in the vault", function()
        return read(file):find(passage, 1, true)
    end)

    item.note = "a note from the Kobo"
    reader:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -1, nb_notes_added = 1 }))
    wait_for("the note in the vault", function()
        return read(file):find(item.note, 1, true)
    end)
    return reader
end

local function steps(files)
    tap(files, "Settings", "Pair with your computer")
    local code = wait_for("the code", function()
        return shown():match("%w%w%w%w %w%w%w%w %w%w%w%w %w%w%w%w")
    end)
    wait_for("Cobble to ask for the code", function()
        return read(RUN .. "/cobble.log"):find("asks to pair")
    end)
    local terminal = io.open(RUN .. "/terminal", "w")
    terminal:write(code, "\n")
    terminal:close()
    dismiss("Paired")

    tap(files, "Sync")
    dismiss("Sync finished")
    local found = io.popen("find '" .. RUN .. "' -name '*Lighthouse*.epub'")
    local book = assert(found:read("*l"), "no article on the Kobo")
    found:close()
    highlight_and_note(book, "it was a clear evening", RUN .. "/vault/Reading/Highlights/*.md")

    local own = RUN .. "/books/own.epub"
    require("cobble.epub").build({ id = "", title = "The Frozen River", author = "Bo Lee",
        html = "<p>The river froze early. Nobody crossed it before January.</p>" }, own)
    local clippings = RUN .. "/vault/Clippings/*.md"
    local reader = highlight_and_note(own, "The river froze early", clippings)
    tap(reader, "Note")
    local _, dialog = shown()
    dialog:setInputText("a note on the whole book")
    dialog.buttons[1][2].callback()
    wait_for("the note on the book in the vault", function()
        return read(clippings):find("a note on the whole book", 1, true)
    end)

    local words = RUN .. "/vault/Reading/Words.md"
    reader.highlight.selected_text = nil
    reader:handleEvent(Event:new("WordLookedUp", "crossed", "The Frozen River", true))
    tap(reader, "Sync")
    dismiss("Sync finished")
    assert(read(words):find("> crossed", 1, true), "the word is not in the vault")

    os.execute("rm " .. words .. " " .. clippings)
    tap(reader, "Settings", "Send everything again")
    local _, question = shown()
    question.ok_callback()
    UIManager:close(question)
    tap(reader, "Sync")
    dismiss("Sync finished")
    assert(read(words):find("> crossed", 1, true), "the word did not come back")
    local again = read(clippings)
    assert(again:find("The river froze early", 1, true), "the highlight did not come back")
    assert(again:find("a note on the whole book", 1, true), "the note on the book did not come back")
end

local E2E = require("ui/widget/container/widgetcontainer"):extend{ name = "e2e" }

function E2E:init()
    if test then
        return
    end
    local thread = coroutine.create(function()
        steps(self.ui)
    end)
    test = function()
        local ok, err = coroutine.resume(thread)
        if not ok then
            print("FAILED: " .. debug.traceback(thread, err) .. "\nOn the screen: " .. shown())
        end
        if coroutine.status(thread) == "dead" then
            UIManager:quit(ok and 0 or 1)
        end
    end
    UIManager:scheduleIn(1, test)
end

return E2E
