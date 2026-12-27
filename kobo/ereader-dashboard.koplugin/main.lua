--[[--
Shows the weather in Amsterdam and a Dutch verb of the day on the sleep screen.

When the device goes to sleep, the plugin first gets the weather from
Buienradar, turning on Wi-Fi for it when needed, and draws a new picture where
the sleep screen reads it. Then the device sleeps and shows the new picture. It
tries at most once an hour. When Wi-Fi or Buienradar can't be reached, the
device sleeps with the picture it already has.

@module koplugin.EreaderDashboard
--]]--

local DataStorage = require("datastorage")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Dashboard = require("dashboard_picture")
local PluginUpdate = require("dashboard_update")

local MENU_ID = "ereader_dashboard"
local IMAGE_PATH = DataStorage:getDataDir() .. "/ereader-dashboard.png"
local SETTINGS_PATH = DataStorage:getSettingsDir() .. "/ereader-dashboard.lua"
-- After an attempt, wait this long before the next one. This keeps the picture
-- fresh without slowing down every sleep, also when away from the home network.
local UPDATE_EVERY_SECONDS = 60 * 60
-- How long to wait for Wi-Fi to connect before sleeping without a new picture.
local CONNECT_TIMEOUT_SECONDS = 20

--- Puts the menu item first in the Tools menu. Without this, KOReader adds it
--- after "More tools", which is often on the second page.
local function putFirstInTools(order)
    for _, id in ipairs(order.tools) do
        if id == MENU_ID then
            return
        end
    end
    table.insert(order.tools, 1, MENU_ID)
end

local function portraitScreenSize()
    local width, height = Device.screen:getWidth(), Device.screen:getHeight()
    if width > height then
        return height, width
    end
    return width, height
end

--- One update that runs while the device is going to sleep.
--- It always ends by calling sleep exactly once, whatever happens on the way.
local SleepUpdate = {}
SleepUpdate.__index = SleepUpdate

function SleepUpdate.new(plugin, sleep)
    local update = setmetatable({
        plugin = plugin,
        sleep = sleep,
        done = false,
        turned_on_wifi = false,
        wifi_was_on = NetworkMgr.wifi_was_on,
    }, SleepUpdate)
    update.give_up = function()
        logger.info("EreaderDashboard: Wi-Fi did not connect in time, sleeping without a new picture")
        update:finish()
    end
    return update
end

function SleepUpdate:start()
    self.info = InfoMessage:new{
        text = _("Updating the sleep screen…\nPress the power button to skip."),
    }
    UIManager:show(self.info)
    UIManager:forceRePaint()

    if NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then
        self:run()
        return
    end

    self.turned_on_wifi = true
    local started = NetworkMgr:enableWifi(function()
        self:run()
    end, false)
    if started ~= true then
        logger.info("EreaderDashboard: could not turn on Wi-Fi, sleeping without a new picture")
        self:finish()
        return
    end
    if not self.done then
        UIManager:scheduleIn(CONNECT_TIMEOUT_SECONDS, self.give_up)
    end
end

function SleepUpdate:run()
    if self.done then
        return
    end
    local ok, err = pcall(self.plugin.update, self.plugin)
    if not ok then
        logger.err("EreaderDashboard: update failed with an error:", err)
    end
    self:finish()
end

--- Puts Wi-Fi back the way it was and lets the device sleep.
function SleepUpdate:finish()
    if self.done then
        return
    end
    self.done = true
    UIManager:unschedule(self.give_up)
    local ok, err = pcall(self.cleanUp, self)
    if not ok then
        logger.err("EreaderDashboard: cleanup failed:", err)
    end
    self.sleep()
end

function SleepUpdate:cleanUp()
    if self.info then
        UIManager:close(self.info)
    end
    if not self.turned_on_wifi then
        return
    end
    NetworkMgr:disableWifi()
    -- Keep KOReader from turning Wi-Fi back on at wake up because of this update.
    NetworkMgr.wifi_was_on = self.wifi_was_on
    G_reader_settings:saveSetting("wifi_was_on", self.wifi_was_on == true)
end

--- Runs an update before KOReader's own sleep handler, which draws the sleep screen.
--- KOReader makes a new plugin instance each time it switches between the file
--- browser and a book, so the hook is installed once and talks to the newest instance.
local SleepHook = {
    original = nil,
    plugin = nil,
    running = nil,
}

function SleepHook:attach(plugin)
    self.plugin = plugin
    if self.original or not UIManager.event_handlers.Suspend then
        return
    end
    self.original = UIManager.event_handlers.Suspend
    UIManager.event_handlers.Suspend = function()
        self:onSuspend()
    end
end

function SleepHook:detach(plugin)
    if self.plugin == plugin then
        self.plugin = nil
    end
end

function SleepHook:onSuspend()
    if self.running then
        -- The power button was pressed again during the update: sleep now.
        self.running:finish()
        return
    end
    if not self:startUpdate() then
        self.original()
    end
end

--- Starts an update when one is due. Returns false when the device should sleep right away.
function SleepHook:startUpdate()
    local plugin = self.plugin
    -- Already asleep: KOReader goes back to sleep without drawing a new sleep screen.
    if not plugin or Device.screen_saver_mode then
        return false
    end
    local ok, due = pcall(function()
        if not plugin:shouldUpdateBeforeSleep() then
            return false
        end
        plugin:markAttempt()
        return true
    end)
    if not ok then
        logger.err("EreaderDashboard: could not check for an update:", due)
        return false
    end
    if not due then
        return false
    end

    local update = SleepUpdate.new(plugin, function()
        self.running = nil
        self.original()
    end)
    self.running = update
    local started, err = pcall(update.start, update)
    if not started then
        logger.err("EreaderDashboard: could not start the update:", err)
        update:finish()
    end
    return true
end

local EreaderDashboard = WidgetContainer:extend{
    name = "ereader-dashboard",
    is_doc_only = false,
}

function EreaderDashboard:init()
    self.settings = LuaSettings:open(SETTINGS_PATH)
    putFirstInTools(require("ui/elements/filemanager_menu_order"))
    putFirstInTools(require("ui/elements/reader_menu_order"))
    self.ui.menu:registerToMainMenu(self)
    SleepHook:attach(self)
end

function EreaderDashboard:onCloseWidget()
    SleepHook:detach(self)
end

function EreaderDashboard:isEnabled()
    return self.settings:isTrue("enabled")
end

--- True when the plugin is on and the last attempt was at least UPDATE_EVERY_SECONDS ago.
function EreaderDashboard:shouldUpdateBeforeSleep()
    if not self:isEnabled() then
        return false
    end
    local last_attempt = self.settings:readSetting("last_attempt_time") or 0
    return os.time() - last_attempt >= UPDATE_EVERY_SECONDS
end

function EreaderDashboard:markAttempt()
    self.settings:saveSetting("last_attempt_time", os.time())
    self.settings:flush()
end

function EreaderDashboard:saveResult(ok, message)
    self.settings:saveSetting("last_result", { ok = ok, message = message, time = os.time() })
    self.settings:flush()
    return ok, message
end

--- Gets the weather and draws a new picture now. Expects the network to be connected.
function EreaderDashboard:update()
    local width, height = portraitScreenSize()
    local ok, err = pcall(function()
        Dashboard.fetch(os.time()):save(IMAGE_PATH, width, height)
    end)
    if not ok then
        logger.warn("EreaderDashboard: update failed:", err)
        return self:saveResult(false, T(_("Could not update the picture: %1"), tostring(err)))
    end
    return self:saveResult(true, _("The sleep screen picture was updated."))
end

function EreaderDashboard:updateNow()
    NetworkMgr:runWhenConnected(function()
        self:markAttempt()
        local ok, message = self:update()
        UIManager:show(InfoMessage:new{ text = message, timeout = ok and 3 or nil })
        NetworkMgr:afterWifiAction()
    end)
end

--- Points the sleep screen at the picture and remembers the old sleep screen.
function EreaderDashboard:enable()
    self.settings:saveSetting("previous_sleep_screen", {
        type = G_reader_settings:readSetting("screensaver_type"),
        image = G_reader_settings:readSetting("screensaver_document_cover"),
    })
    G_reader_settings:saveSetting("screensaver_type", "document_cover")
    G_reader_settings:saveSetting("screensaver_document_cover", IMAGE_PATH)
    self.settings:makeTrue("enabled")
    self.settings:flush()
end

--- Puts back the sleep screen that was set before enable.
function EreaderDashboard:disable()
    local previous = self.settings:readSetting("previous_sleep_screen") or {}
    G_reader_settings:saveSetting("screensaver_type", previous.type or "disable")
    G_reader_settings:saveSetting("screensaver_document_cover", previous.image)
    self.settings:delSetting("previous_sleep_screen")
    self.settings:makeFalse("enabled")
    self.settings:flush()
end

function EreaderDashboard:lastResultText()
    local result = self.settings:readSetting("last_result")
    if not result then
        return _("Last update: never")
    end
    local when = os.date("%d %b %H:%M", result.time)
    if result.ok then
        return T(_("Last update: %1"), when)
    end
    return T(_("Last update failed: %1"), when)
end

function EreaderDashboard:addToMainMenu(menu_items)
    menu_items[MENU_ID] = {
        text = _("E-reader dashboard"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Show dashboard on sleep screen"),
                keep_menu_open = true,
                checked_func = function()
                    return self:isEnabled()
                end,
                callback = function()
                    if self:isEnabled() then
                        self:disable()
                        return
                    end
                    self:enable()
                    self:updateNow()
                end,
            },
            {
                text = _("Update now"),
                keep_menu_open = true,
                callback = function()
                    self:updateNow()
                end,
            },
            {
                text_func = function()
                    return self:lastResultText()
                end,
                keep_menu_open = true,
                callback = function()
                    local result = self.settings:readSetting("last_result")
                    UIManager:show(InfoMessage:new{
                        text = result and result.message or _("No update has run yet."),
                    })
                end,
                separator = true,
            },
            PluginUpdate.menu_item(self),
        },
    }
end

return EreaderDashboard
