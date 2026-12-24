--[[
Tools > Read later.

`plugin` is the plugin instance: plugin.ui is KOReader's file browser or
reader, plugin.shared holds what the file browser's instance and the
reader's share:
  settings  readlater.settings
  home      the top folder of the device's storage
  data      the plugin's data folder, with its stores
  fs        mode, read, remove (Store.real_fs)
  make_dir  function(path): true, or nil and why
  wifi      function(text, fn, failed): runs fn once Wi-Fi is connected
            (Dialogs.when_connected)
  online    function(): true while Wi-Fi is on and connected
  current   function(): the newest plugin instance, or nil

What the owner changes for the open article (note, Archive, Move to Later)
is kept in its record as `edits`, so all of it works offline. It is sent at
once when Wi-Fi is on, else by the next sync.

The access token is a secret: no text made here holds it.
]]

local T = require("ffi/util").template
local _ = require("gettext")

local Dialogs = require("readlater.dialogs")
local Settings = require("readlater.settings")
local SyncUI = require("readlater.sync_ui")

local Menu = {}

-- The text file the owner can put the address and the token in over USB, at
-- the top of the drive.
local TOKEN_FILE = "read-later-token.txt"

-- A menu entry that closes the menu before it acts: the action shows
-- its own screens, or leaves the book the menu belongs to.
local function closing(action)
    return function(touchmenu)
        touchmenu:closeMenu()
        action()
    end
end

-- Takes the address and the access token from the token file when there is one,
-- and says what happened. Silent when there is no file.
function Menu.take_token_file(plugin)
    local shared = plugin.shared
    local path = shared.home .. "/" .. TOKEN_FILE
    if shared.fs.mode(path) ~= "file" then
        return
    end
    local taken, note = shared.settings:take_token_file(path, shared.fs)
    if not taken then
        Dialogs.tell(T(_("%1 was not used: %2.\n\nIt should hold the address of the API on the first line and the access token on the second."), path, note))
    elseif note then
        Dialogs.tell(T(_("The address and the access token were read from %1 and stored, but that file could not be deleted. Delete it yourself, so the token does not stay readable there."), path))
    else
        Dialogs.tell(T(_("The address and the access token were read from %1 and stored. The file was deleted."), TOKEN_FILE))
    end
end

-- Asks for the access token typed on the device.
function Menu.edit_token(plugin, touchmenu)
    local settings = plugin.shared.settings
    Dialogs.ask_text{
        title = _("Access token of the API"),
        description = T(_("The one the API was set up with.\n\nEasier from a computer: save a text file named %1 at the top of the e-reader's drive, with the address of the API on the first line and the token on the second. The plugin reads the file when this menu opens, and deletes it."), TOKEN_FILE),
        hint = settings:get("token") ~= "" and _("a token is set; type a new one to replace it") or _("access token"),
        save = function(text)
            if not settings:set("token", text) then
                return nil, _("That is not an access token: it is one word without spaces.")
            end
            touchmenu:updateItems()
            return true
        end,
    }
end

-- Asks for the address of the server.
function Menu.edit_address(plugin, touchmenu)
    local settings = plugin.shared.settings
    Dialogs.ask_text{
        title = _("Address of the server"),
        description = _("Where the API is, as it was shown when it was set up. Only https."),
        text = settings:get("api_base"),
        hint = "https://",
        save = function(text)
            if not settings:set("api_base", Settings.address(text)) then
                return nil, _("That is not an address the plugin can use. It looks like https://name.example.com, without anything after it.")
            end
            touchmenu:updateItems()
            return true
        end,
    }
end

-- Asks the server whether the stored token is good, and says so.
function Menu.check_token(plugin)
    plugin.shared.wifi(_("Waiting for Wi-Fi to check the access token…"), function()
        local done = Dialogs.busy(_("Asking the server…"))
        local r = SyncUI.server(plugin, {}):inbox()
        done()
        if r.ok then
            Dialogs.tell(_("The API accepted the access token."))
        else
            Dialogs.tell(SyncUI.failure_text(r))
        end
    end, {
        no_wifi = _("Wi-Fi did not connect, so the access token could not be checked. Check Wi-Fi and try again."),
        busy = _("Wi-Fi is still connecting from an earlier request. Try again in a moment."),
    })
end

-- Library and Sync.

-- Opens the folder with the articles in the file browser. An open book is
-- closed first, as with KOReader's own file browser button.
function Menu.open_library(plugin)
    local folder = plugin.shared.settings:get("folder")
    local made, why = plugin.shared.make_dir(folder)
    if not made then
        Dialogs.tell(T(_("The folder %1 could not be made: %2"), folder, tostring(why)))
        return
    end
    local ui = plugin.ui
    if ui.file_chooser then
        ui.file_chooser:changeToPath(folder)
        return
    end
    ui:onClose()
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance.file_chooser:changeToPath(folder)
    else
        FileManager:showFiles(folder)
    end
end

-- Sync, from the menu or a gesture. A token file is looked for first.
function Menu.sync(plugin)
    Menu.take_token_file(plugin)
    SyncUI.run(plugin)
end

-- The open article.

--[[
Keeps what the owner changed for an article until it is sent. key is "note" or
"location" ("archive", "later"); nil, or the value Obsidian already has, takes
the edit back. Says so when the library cannot be written, and returns whether
it was.
]]
function Menu.set_edit(plugin, store, record, key, value)
    if key == "note" and (value or "") == (record.note or "") then
        value = nil
    end
    local edits = record.edits or {}
    edits[key] = value
    record.edits = next(edits) and edits or nil
    store:put(record)
    local saved, why = store:save()
    if saved then
        SyncUI.send_now(plugin, record.id)
    else
        Dialogs.tell(T(_("The change could not be saved: %1"), tostring(why)))
    end
    return saved
end

-- The note on the open article, to read and change.
function Menu.edit_note(plugin)
    local record, store = SyncUI.open_record(plugin)
    if not record then
        return
    end
    Dialogs.ask_text{
        title = _("Note on this article"),
        text = record.edits and record.edits.note or record.note,
        multiline = true,
        save = function(text)
            return Menu.set_edit(plugin, store, record, "note", text)
        end,
    }
end

-- The entries for the open article, none when the book is not one of the
-- library's.
function Menu.document_items(plugin)
    if not SyncUI.open_record(plugin) then
        return {}
    end
    local function location_item(now, later, value)
        local function chosen()
            local record = SyncUI.open_record(plugin)
            return record and record.edits and record.edits.location == value
        end
        return {
            text_func = function() return plugin.shared.online() and now or later end,
            checked_func = chosen,
            callback = function()
                local record, store = SyncUI.open_record(plugin)
                if record then
                    Menu.set_edit(plugin, store, record, "location", not chosen() and value or nil)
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

-- Highlights that need a look.

--[[
The highlights that are not where they should be, as text, and how many:
those from Obsidian that were not found in a book, and those made on the
device that the server did not take.
]]
function Menu.stray_highlights(store)
    local Sync = require("readlater.sync")
    local lines, count = {}, 0
    for __, record in store:each() do
        local own = {}
        for ___, entry in pairs(record.highlights or {}) do
            if entry.state == "unplaced" then
                own[#own + 1] = T(_("From Obsidian, %1:\n%2"), Sync.unplaced(entry.reason), tostring(entry.text))
            end
        end
        for ___, refused in pairs(record.rejected or {}) do
            own[#own + 1] = T(_("Made here, Obsidian did not take it (%1):\n%2"), tostring(refused.reason),
                tostring(refused.text))
        end
        if #own > 0 then
            table.sort(own)
            count = count + #own
            lines[#lines + 1] = tostring(record.title or record.id)
            for ___, line in ipairs(own) do
                lines[#lines + 1] = "• " .. line
            end
            lines[#lines + 1] = ""
        end
    end
    return table.concat(lines, "\n"), count
end

-- Settings.

function Menu.settings(plugin)
    local settings = plugin.shared.settings
    return {
        {
            text_func = function()
                return settings:get("token") ~= "" and _("Access token: set") or _("Access token: not set")
            end,
            keep_menu_open = true,
            callback = function(touchmenu) Menu.edit_token(plugin, touchmenu) end,
        },
        {
            text = _("Check the access token"),
            keep_menu_open = true,
            enabled_func = function() return settings:has_token() end,
            callback = function() Menu.check_token(plugin) end,
        },
        {
            text = _("Sync when the device goes to sleep"),
            checked_func = function() return settings:get("sleep_sync") end,
            callback = function() settings:set("sleep_sync", not settings:get("sleep_sync")) end,
        },
        {
            text_func = function() return SyncUI.last_line(settings) end,
            enabled_func = function() return settings:get("last_sync").text ~= nil end,
            keep_menu_open = true,
            callback = function()
                Dialogs.show_text(_("Last sync"), settings:get("last_sync").text)
            end,
        },
        {
            text_func = function()
                return T(_("Address of the server: %1"), settings:get("api_base") or _("not set"))
            end,
            keep_menu_open = true,
            callback = function(touchmenu) Menu.edit_address(plugin, touchmenu) end,
        },
    }
end

--[[
The owner tapped a link in a book and chose Save to Obsidian: the link
waits in the library and the next Sync sends it (Sync's send_links), so it
works without Wi-Fi like everything else. Says what happened.
]]
function Menu.save_link(plugin, url)
    local store, err = SyncUI.store(plugin)
    if not store then
        Dialogs.tell(T(_("The link was not saved: %1"), err))
        return
    end
    if not store:add_link(url) then
        Dialogs.notice(_("This link already waits for the next Sync."))
        return
    end
    local saved, save_err = store:save()
    if not saved then
        store:remove_link(url)
        Dialogs.tell(T(_("The link was not saved: %1"), save_err))
        return
    end
    Dialogs.notice(_("Saved. It goes to Obsidian at the next Sync."))
end

-- The entries of the menu, built each time it opens. That is
-- also when a token file is looked for.
function Menu.items(plugin)
    Menu.take_token_file(plugin)
    local items = {
        {
            text = _("Library"),
            keep_menu_open = true,
            callback = closing(function() Menu.open_library(plugin) end),
        },
        {
            text = _("Sync"),
            keep_menu_open = true,
            callback = closing(function() Menu.sync(plugin) end),
            separator = true,
        },
    }
    for __, item in ipairs(Menu.document_items(plugin)) do
        items[#items + 1] = item
    end
    local function strays()
        local store = SyncUI.store(plugin)
        if not store then
            return "", 0
        end
        return Menu.stray_highlights(store)
    end
    items[#items + 1] = {
        text_func = function()
            local __, count = strays()
            return count == 0 and _("Highlights not placed: none") or T(_("Highlights not placed: %1"), count)
        end,
        enabled_func = function()
            local __, count = strays()
            return count > 0
        end,
        keep_menu_open = true,
        callback = function()
            Dialogs.show_text(_("Highlights not placed"), (strays()))
        end,
    }
    -- Only there while links wait.
    local store = SyncUI.store(plugin)
    if store and #store:links() > 0 then
        items[#items + 1] = {
            text = T(_("Links to save at the next Sync: %1"), #store:links()),
            keep_menu_open = true,
            callback = function()
                Dialogs.show_text(_("Links to save at the next Sync"), table.concat(store:links(), "\n\n"))
            end,
        }
    end
    items[#items + 1] = {
        text = _("Settings"),
        sub_item_table_func = function() return Menu.settings(plugin) end,
        separator = true,
    }
    return items
end

return Menu
