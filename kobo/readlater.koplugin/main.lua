--[[
Read later: reads the Inbox of articles in Obsidian on the e-reader and syncs
highlights, notes and reading position both ways.

This file wires the plugin into KOReader and stays small on purpose. The
modules are in readlater/ (KOReader puts the plugin's folder on
package.path), and are loaded inside a guard, so a fault in one never reaches
KOReader.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

-- LuaSocket and LuaSec for the HTTPS client. ssl is nil on a KOReader
-- build without LuaSec; the client says so when asked for a request.
local function network()
    local ssl, err = require("readlater.tls").load_ssl()
    if not ssl then
        logger.warn("readlater: LuaSec cannot be loaded:", err)
    end
    return { socket = require("socket"), ssl = ssl }
end

-- The newest plugin instance, the one whose screens are there: KOReader
-- makes a new one on every switch between the file browser and a book.
local newest
local function current()
    return newest
end

-- What the file browser's instance and the reader's share, made once per
-- KOReader start, when first needed (see menu.lua for the fields).
local shared
local function share()
    if shared then
        return shared
    end
    local DataStorage = require("datastorage")
    local Device = require("device")
    local util = require("util")
    local home = (Device.home_dir or DataStorage:getDataDir()):gsub("/+$", "")
    shared = {
        home = home,
        data = DataStorage:getDataDir() .. "/readlater",
        settings = require("readlater.settings").open(home),
        fs = require("readlater.store").real_fs(),
        net = network(),
        make_dir = function(path) return util.makePath(path) end,
        wifi = require("readlater.dialogs").when_connected,
        online = function()
            local NetworkMgr = require("ui/network/manager")
            return NetworkMgr:isWifiOn() and NetworkMgr:isConnected()
        end,
        current = current,
    }
    return shared
end

-- Puts Read later at the top of the Tools tab, in the file browser and in the
-- reader: just above KOReader's own first entry, so below what plugins that
-- loaded earlier put there.
local function pin_to_tools()
    local util = require("util")
    for __, name in ipairs({ "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }) do
        local tools = require(name).tools
        if not util.arrayContains(tools, "readlater") then
            -- The file once more, because plugins change the loaded order.
            local ok, first = pcall(function()
                return dofile(assert(package.searchpath(name, package.path))).tools[1]
            end)
            table.insert(tools, ok and util.arrayContains(tools, first) or 1, "readlater")
        end
    end
end

local ReadLater = WidgetContainer:extend{
    name = "readlater",
    is_doc_only = false,
}

function ReadLater:init()
    newest = self
    for __, step in ipairs({
        pin_to_tools,
        function() self:onDispatcherRegisterActions() end,
        function() self:add_link_button() end,
        function() require("readlater.sleep").install(current) end,
    }) do
        local ok, err = pcall(step)
        if not ok then
            logger.err("readlater: a part did not start:", err)
        end
    end
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function ReadLater:onCloseWidget()
    if newest == self then
        newest = nil
    end
end

-- Save to Obsidian in the dialog KOReader shows when a link to the web is
-- tapped in a book (readerlink.lua, addToExternalLinkDialog; the Wallabag
-- plugin adds its button the same way).
function ReadLater:add_link_button()
    local link = self.ui and self.ui.link
    if not (link and link.addToExternalLinkDialog) then
        return
    end
    link:addToExternalLinkDialog("27_readlater", function(this, link_url)
        return {
            text = _("Save to Obsidian"),
            show_in_dialog_func = function(url)
                return require("readlater.menu").is_web_link(url)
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
    local ok, result = xpcall(function()
        self.shared = share()
        return action()
    end, debug.traceback)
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
    self:guarded(true, function() require("readlater.menu").sync(self) end)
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
