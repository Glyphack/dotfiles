--[[
Tools > Read later. `plugin` as in sync_ui.lua.

What the owner changes for the open article (note, Archive, Move to Later) is
kept in its record until it is sent, so all of it works offline. It is sent at
once when Wi-Fi is on, else by the next sync.

Nothing here shows the secret from pairing.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local Library = require("readlater.library")
local Server = require("readlater.server")
local Sync = require("readlater.sync")
local SyncUI = require("readlater.sync_ui")

local Menu = {}

--[[
Asks for text. opts: title, description, hint, text (what the field starts with),
multiline (a note: as tall as the screen allows) and save(text), which returns
true, or nil and why the text is refused; then the dialog stays.
]]
local function ask_text(opts)
    local dialog
    dialog = InputDialog:new{
        title = opts.title,
        description = opts.description,
        input = opts.text or "",
        input_hint = opts.hint,
        allow_newline = opts.multiline,
        add_scroll_buttons = opts.multiline,
        use_available_height = opts.multiline,
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = not opts.multiline,
                callback = function()
                    local ok, why = opts.save(dialog:getInputText())
                    if ok then
                        UIManager:close(dialog)
                    else
                        SyncUI.tell(why)
                    end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Opens the folder with the articles in the file browser. An open book is
-- closed first, as with KOReader's own file browser button.
local function open_library(plugin)
    local folder = Library.settings():get("folder")
    require("util").makePath(folder)
    if plugin.ui.file_chooser then
        plugin.ui.file_chooser:changeToPath(folder)
        return
    end
    plugin.ui:onClose()
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance.file_chooser:changeToPath(folder)
    else
        FileManager:showFiles(folder)
    end
end

-- The open article.

-- Keeps what the owner chose for it and sends it. Returns true, or nil and what
-- to tell.
local function set_edit(plugin, key, value)
    local record, store = SyncUI.open_record(plugin)
    Library.set_edit(record, key, value)
    local ok, why = store:save()
    if not ok then
        return nil, T(_("The change could not be saved: %1"), why)
    end
    SyncUI.send_now(plugin, record.id)
    return true
end

function Menu.edit_note(plugin)
    local record = SyncUI.open_record(plugin)
    ask_text{
        title = _("Note on this article"),
        text = record.edits and record.edits.note or record.note,
        multiline = true,
        save = function(text)
            -- The one Obsidian has needs no sending.
            return set_edit(plugin, "note", text ~= (record.note or "") and text or nil)
        end,
    }
end

-- The entries for the open article, none when the book is not one.
function Menu.document_items(plugin)
    if not SyncUI.open_record(plugin) then
        return {}
    end
    local function location_item(now, later, value)
        local function is_chosen()
            local record = SyncUI.open_record(plugin)
            return record and record.edits and record.edits.location == value
        end
        return {
            text_func = function() return SyncUI.online() and now or later end,
            checked_func = is_chosen,
            callback = function()
                local ok, why = set_edit(plugin, "location", not is_chosen() and value or nil)
                if not ok then
                    SyncUI.tell(why)
                end
            end,
        }
    end
    local later = location_item(_("Move to Later in Obsidian now"), _("Move to Later at the next sync"), "later")
    later.separator = true
    return {
        {
            text = _("Note"),
            keep_menu_open = true,
            callback = function() Menu.edit_note(plugin) end,
        },
        location_item(_("Archive in Obsidian now"), _("Archive at the next sync"), "archive"),
        later,
    }
end

--[[
The owner tapped a link in a book and chose Save to Obsidian: the link waits in
the library until it is sent, so it works without Wi-Fi like everything else.
]]
function Menu.save_link(plugin, url)
    local store, why = Library.open("api.json")
    if store then
        for __, waiting in ipairs(store:links()) do
            if waiting == url then
                SyncUI.notice(_("This link already waits for the next Sync."))
                return
            end
        end
        table.insert(store:links(), url)
        local ok
        ok, why = store:save()
        if ok then
            SyncUI.notice(_("Saved. It goes to Obsidian when your computer is there."))
            SyncUI.send_now(plugin)
            return
        end
        store:remove_link(url)
    end
    SyncUI.tell(T(_("The link was not saved: %1"), why))
end

-- The highlights from Obsidian that were not found in their book, as text, and
-- how many.
local function unplaced_highlights(store)
    local lines, count = {}, 0
    for __, record in store:each() do
        local has_title = false
        for ___, entry in pairs(record.highlights or {}) do
            if entry.state == "unplaced" then
                if not has_title then
                    has_title = true
                    lines[#lines + 1] = (count > 0 and "\n" or "") .. record.title
                end
                count = count + 1
                lines[#lines + 1] = "• " .. T(_("From Obsidian, %1:\n%2"), Sync.unplaced(entry.reason), entry.text)
            end
        end
    end
    return table.concat(lines, "\n"), count
end

--[[
Settings > Pair with your computer (Server.start_pairing). The computer is looked
for on the network; when it does not answer, its address can be typed. Then the
code shows until the owner typed it on the computer, or cancels, or pairing closes
there. When it fits, the computer is kept, next to those paired before.
]]

local HOW = _("On the computer, run:\ncobble pair <the folder of your vault>")

local function pairing_failure(reason)
    if reason == "closed" then
        return _("Pairing is not open on the computer.") .. "\n\n" .. HOW .. "\n\n"
            .. _("Then tap Pair again, within three minutes.")
    elseif reason == "mismatch" then
        return _("The computer that answered does not know the code, so it is not the one you typed it on. Nothing was paired. Somebody else on this network may have answered: try again, and on a network you do not trust, do not.")
    end
    return T(_("The computer could not be reached: %1\n\nIt has to be awake and on the same Wi-Fi, with Cobble running."), reason)
end

local function pair_with(base, touchmenu)
    local session, reason = SyncUI.busy(_("Asking the computer…"), function()
        -- What the computer shows for this device.
        return Server.start_pairing(base, "Kobo " .. Device.model:gsub("^Kobo_?", ""))
    end)
    if not session then
        SyncUI.tell(pairing_failure(reason))
        return
    end
    local is_cancelled = false
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Type this code on the computer:\n\n%1\n\nIt waits there for three minutes."), session.code:gsub("(....)", "%1 ")),
        title_align = "center",
        modal = true,
        dismissable = false,
        buttons = { { { text = _("Cancel"), callback = function()
            is_cancelled = true
            UIManager:close(dialog)
        end } } },
    }
    UIManager:show(dialog)
    local function ask()
        if is_cancelled then
            return
        end
        local computer, why = Server.poll_pairing(session)
        if computer == "waiting" then
            UIManager:scheduleIn(2, ask)
            return
        end
        UIManager:close(dialog)
        if computer then
            Library.settings():replace_computer(computer.pin, computer)
        end
        touchmenu:updateItems()
        SyncUI.tell(computer and _("Paired. The e-reader finds this computer by itself from now on.") or pairing_failure(why))
    end
    UIManager:scheduleIn(0, ask)
end

function Menu.pair(touchmenu)
    SyncUI.with_wifi(function()
        local found, others = SyncUI.busy(_("Looking for your computer…"), function()
            return Server.find(function(answer) return answer.open end)
        end)
        if found then
            pair_with(found.base, touchmenu)
            return
        end
        ask_text{
            title = _("Address of your computer"),
            description = (others and _("Your computer answered, but pairing is not open there.") or _("Your computer did not answer on this network."))
                .. "\n\n" .. HOW .. "\n\n" .. _("Then tap Pair again. When that does not find it, type the address Cobble shows here, like 192.168.1.20:7323."),
            hint = "192.168.1.20:7323",
            save = function(text)
                local base = Server.base_of(text)
                if not base then
                    return nil, _("That is not an address. It looks like 192.168.1.20:7323.")
                end
                UIManager:nextTick(function() pair_with(base, touchmenu) end)
                return true
            end,
        }
    end)
end

function Menu.settings()
    local settings = Library.settings()
    return {
        {
            text = _("Pair with your computer"),
            keep_menu_open = true,
            callback = Menu.pair,
        },
        {
            text_func = function()
                local names = {}
                for i, computer in ipairs(settings:get("computers")) do
                    names[i] = computer.name
                end
                return T(_("Paired with: %1"), names[1] and table.concat(names, ", ") or _("none"))
            end,
            enabled_func = function() return settings:is_paired() end,
            sub_item_table_func = function()
                local items = {}
                for i, computer in ipairs(settings:get("computers")) do
                    items[i] = {
                        text = T(_("Forget %1"), computer.name),
                        keep_menu_open = true,
                        callback = function(touchmenu)
                            settings:replace_computer(computer.pin)
                            touchmenu:backToUpperMenu()
                        end,
                    }
                end
                return items
            end,
        },
        {
            text_func = SyncUI.last_line,
            enabled_func = function() return settings:get("last_sync").text ~= nil end,
            keep_menu_open = true,
            callback = function() SyncUI.show_text(_("Last sync"), settings:get("last_sync").text) end,
        },
    }
end

-- The entries of the menu, built each time it opens.
function Menu.items(plugin)
    -- The library and a sync have their own screens, or leave the book the menu
    -- belongs to: the menu closes first.
    local items = {
        {
            text = _("Library"),
            keep_menu_open = true,
            callback = function(touchmenu)
                touchmenu:closeMenu()
                open_library(plugin)
            end,
        },
        {
            text = _("Sync"),
            keep_menu_open = true,
            callback = function(touchmenu)
                touchmenu:closeMenu()
                SyncUI.run(plugin)
            end,
            separator = true,
        },
    }
    for __, item in ipairs(Menu.document_items(plugin)) do
        items[#items + 1] = item
    end
    -- Nothing of the library when its file cannot be read: a sync says why.
    local store = Library.open("api.json")
    if store then
        local text, count = unplaced_highlights(store)
        items[#items + 1] = {
            text = count == 0 and _("Highlights not placed: none") or T(_("Highlights not placed: %1"), count),
            enabled = count > 0,
            keep_menu_open = true,
            callback = function() SyncUI.show_text(_("Highlights not placed"), text) end,
        }
        local links = store:links()
        if #links > 0 then
            items[#items + 1] = {
                text = T(_("Links to save at the next Sync: %1"), #links),
                keep_menu_open = true,
                callback = function()
                    SyncUI.show_text(_("Links to save at the next Sync"), table.concat(links, "\n\n"))
                end,
            }
        end
    end
    items[#items + 1] = {
        text = _("Settings"),
        sub_item_table_func = Menu.settings,
        separator = true,
    }
    return items
end

return Menu
