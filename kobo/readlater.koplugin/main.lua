--[[
Read later: reads the Inbox of articles in Obsidian on the e-reader and syncs
highlights, notes and reading position both ways.

This file wires the plugin into KOReader and stays small on purpose. The
modules are in readlater/ (KOReader puts the plugin's folder on
package.path), and are loaded inside a guard, so a fault in one never reaches
KOReader.
]]

local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

-- Puts Read later at the top of the Tools tab, in the file browser and in the
-- reader: just above KOReader's own first entry, so below what plugins that
-- loaded earlier put there.
local function pin_to_tools()
    local util = require("util")
    for __, name in ipairs({ "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }) do
        local tools = require(name).tools
        if not util.arrayContains(tools, "readlater") then
            -- The file once more, because plugins change the loaded order.
            local first = dofile(package.searchpath(name, package.path)).tools[1]
            table.insert(tools, util.arrayContains(tools, first) or 1, "readlater")
        end
    end
end

local ReadLater = WidgetContainer:extend{
    name = "readlater",
    is_doc_only = false,
}

--[[
Sends what waits when the device goes to sleep with Wi-Fi on.

KOReader sleeps through UIManager.event_handlers.Suspend, which turns Wi-Fi off.
This puts a handler in front of that one, once. Other plugins do the same before
or after this one, so the replaced handler is never put back. It is called once
for every sleep, after a fault too: the device always sleeps.

The screen stands still meanwhile, and a press of the power button is read only
afterwards, by a device that sleeps already and would wake up. So KOReader's loop
gets one short turn before the device sleeps. Not with the cover closed:
KOReader ignores the button then, and an opened cover must wake it up.
]]
local has_sleep_handler = false
local function send_before_sleep()
    local replaced = UIManager.event_handlers.Suspend
    if has_sleep_handler or not replaced then
        return
    end
    has_sleep_handler = true
    local waiting = false
    UIManager.event_handlers.Suspend = function()
        if waiting then
            return
        end
        local plugin, sent = ReadLater.newest, false
        -- Not when it sleeps already (a charger was plugged in).
        if plugin and not Device.screen_saver_mode then
            sent = plugin:guarded(false, function() return require("readlater.sync_ui").before_sleep(plugin) end)
        end
        if not sent or Device.is_cover_closed then
            replaced()
            return
        end
        waiting = true
        UIManager:scheduleIn(0.3, function()
            waiting = false
            replaced()
        end)
    end
end

function ReadLater:init()
    -- The instance whose screens are there: KOReader makes a new one on every
    -- switch between the file browser and a book.
    ReadLater.newest = self
    pin_to_tools()
    send_before_sleep()
    self:onDispatcherRegisterActions()
    self:add_link_button()
    self.ui.menu:registerToMainMenu(self)
end

function ReadLater:onCloseWidget()
    if ReadLater.newest == self then
        ReadLater.newest = nil
    end
end

-- Save to Obsidian in the dialog KOReader shows when a link to the web is
-- tapped in a book (readerlink.lua, addToExternalLinkDialog; the Wallabag
-- plugin adds its button the same way).
function ReadLater:add_link_button()
    local link = self.ui.link
    if not link then
        return
    end
    link:addToExternalLinkDialog("27_readlater", function(this, link_url)
        return {
            text = _("Save to Obsidian"),
            show_in_dialog_func = function(url)
                return url:match("^[hH][tT][tT][pP][sS]?://[^%s]+$") ~= nil
            end,
            callback = function()
                UIManager:close(this.external_link_dialog)
                self:guarded(true, function() require("readlater.menu").save_link(self, link_url) end)
            end,
        }
    end)
end

-- Sync as an action for gestures and shortcuts.
function ReadLater:onDispatcherRegisterActions()
    require("dispatcher"):registerAction("readlater_sync", {
        category = "none",
        event = "ReadLaterSync",
        title = _("Read later: sync"),
        general = true,
    })
end

-- Runs something of the plugin and returns what it returns. A fault in it is
-- logged and, when `say` is set, shown; it never reaches KOReader.
function ReadLater:guarded(say, action)
    local ok, result = xpcall(action, debug.traceback)
    if ok then
        return result
    end
    logger.err("readlater:", result)
    if say then
        UIManager:show(InfoMessage:new{
            text = T(_("The Read later plugin hit a fault.\n\n%1"), tostring(result):match("^[^\n]*")),
        })
    end
end

function ReadLater:onReadLaterSync()
    self:guarded(true, function() require("readlater.sync_ui").run(self) end)
    return true
end

-- A book was opened: a moment later, so the page shows first, a position
-- from Obsidian is jumped to and waiting highlights are placed.
function ReadLater:onReaderReady()
    UIManager:scheduleIn(0.5, function()
        -- Only while that book is still the one open.
        if self.ui and self.ui.document then
            self:guarded(false, function() require("readlater.sync_ui").opened(self) end)
        end
    end)
end

-- What the owner changes in a book is sent soon after when Wi-Fi is on.
function ReadLater:onAnnotationsModified()
    self:guarded(false, function() require("readlater.sync_ui").send_soon(self, true) end)
end

-- The document is still there now, and its sidecar is written.
function ReadLater:onCloseDocument()
    self:guarded(false, function() require("readlater.sync_ui").closed(self) end)
end

function ReadLater:onPageUpdate()
    self:guarded(false, function() require("readlater.sync_ui").send_soon(self, false) end)
end

function ReadLater:addToMainMenu(menu_items)
    menu_items.readlater = {
        text = _("Read later"),
        sorting_hint = "tools",
        -- Built each time it opens.
        sub_item_table_func = function()
            return self:guarded(true, function() return require("readlater.menu").items(self) end) or {}
        end,
    }
end

return ReadLater
