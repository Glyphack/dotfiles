-- Does in KOReader what the owner does: pair, sync, read, highlight, note. It
-- uses the menu of Read later and nothing inside that plugin.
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

-- The text of what is on the screen on top of everything else.
local function shown()
    local stack = UIManager._window_stack
    local top = stack[#stack].widget
    return tostring(top.title or top.text or ""), top
end

-- Waits for a message that starts with this and closes it.
local function dismiss(message)
    UIManager:close(wait_for(message, function()
        local text, dialog = shown()
        return text:find(message, 1, true) == 1 and dialog
    end))
end

local function tap(ui, ...)
    local items = {}
    ui.readlater:addToMainMenu(items)
    local item = items.readlater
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
    ReaderUI:showReader(book)
    local reader = wait_for("the book", function()
        return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance
    end)

    local passage = "it was a clear evening"
    local place = wait_for("the text of the article", function()
        return (reader.document:findAllText(passage, true, 0, 1, false) or {})[1]
    end)
    reader.highlight.selected_text = { text = passage, pos0 = place.start, pos1 = place["end"] }
    local item = reader.annotation.annotations[reader.highlight:saveHighlight()]
    wait_for("the highlight in the vault", function()
        return read(RUN .. "/vault/Reading/Highlights/*.md"):find(passage, 1, true)
    end)

    item.note = "a note from the Kobo"
    reader:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -1, nb_notes_added = 1 }))
    wait_for("the note in the vault", function()
        return read(RUN .. "/vault/Reading/Highlights/*.md"):find(item.note, 1, true)
    end)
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
