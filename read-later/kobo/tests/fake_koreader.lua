--[[
Small stand-ins of the KOReader modules the plugin's screens use (menu.lua,
dialogs.lua, sync_ui.lua, sleep.lua), for tests under plain LuaJIT.

  local KO = require("fake_koreader")
  local Menu, SyncUI = KO.load("menu", "sync_ui")   -- fresh copies over the stand-ins
  KO.reset()                 -- before each case
  KO.shown                   -- the widgets shown and not closed, in order;
                             -- each is the table given to :new, plus kind
  KO.top()                   -- the last of them
  KO.all_text()              -- every text on the screen, to look for a secret in
  KO.trapper                 -- Trapper: infos (every progress line),
                             -- dismiss_at (the number of the info call the
                             -- owner stops the work at), paused, resets;
                             -- tap() taps its message while the loop turns,
                             -- answer is what is chosen then (true: stop)
  KO.PluginShare             -- the pluginshare table
  KO.clock                   -- seconds since the start of the device
  KO.run(seconds)            -- KOReader's loop: runs what is scheduled in
                             -- the next `seconds` (default: all of it)
  KO.standby                 -- preventStandby calls not yet taken back
  KO.device                  -- Device: screen_saver_mode, is_cover_closed,
                             -- battery, charging
  KO.radio                   -- NetworkMgr: on, connected; connects_in, the
                             -- seconds it needs (nil: never); refuse: it cannot
                             -- be turned on at all; ons and offs count the
                             -- calls
  KO.ui                      -- the reader or file browser under KO.shown
  KO.touch()                 -- the owner touches the screen
  KO.with_engine(engine, fn) -- runs fn with `engine` as the sync engine

The stand-ins are in package.loaded only while the modules load, so other
tests see KOReader's modules as they were.
]]

local KO = { shown = {}, repaints = 0 }

local function widget(kind)
    local class = {}
    function class:new(t)
        t.kind = kind
        if kind == "InputDialog" then
            t.typed = t.input
            function t:getInputText() return self.typed end
            function t:onShowKeyboard() self.keyboard = true end
        end
        return t
    end
    return class
end

local UIManager = {}
function UIManager:show(w) KO.shown[#KO.shown + 1] = w end
function UIManager:close(w)
    for i, s in ipairs(KO.shown) do
        if s == w then
            table.remove(KO.shown, i)
            return
        end
    end
end
function UIManager:forceRePaint() KO.repaints = KO.repaints + 1 end
UIManager.event_handlers = {}
function UIManager:scheduleIn(seconds, fn)
    KO.tasks[#KO.tasks + 1] = { at = KO.clock + seconds, fn = fn }
end
-- KO.draw(callback), when a test sets it, is kobo-draw next to this plugin.
function UIManager:broadcastEvent(event)
    if event.handler == "onKoboDrawSendNotes" and KO.draw then
        KO.draw(event.args[1])
    end
end
function UIManager:nextTick(fn) self:scheduleIn(0, fn) end
function UIManager:unschedule(fn)
    local found = false
    for i = #KO.tasks, 1, -1 do
        if KO.tasks[i].fn == fn then
            table.remove(KO.tasks, i)
            found = true
        end
    end
    return found
end
function UIManager:getTopmostVisibleWidget() return KO.shown[#KO.shown] or KO.ui end
function UIManager:isWidgetShown(w)
    for _, shown in ipairs(KO.shown) do
        if shown == w then return true end
    end
    return false
end
function UIManager:preventStandby() KO.standby = KO.standby + 1 end
function UIManager:allowStandby() KO.standby = KO.standby - 1 end
KO.UIManager = UIManager

function KO.run(seconds)
    local stop_at = KO.clock + (seconds or math.huge)
    while true do
        local first
        for i, task in ipairs(KO.tasks) do
            if task.at <= stop_at and (not first or task.at < KO.tasks[first].at) then
                first = i
            end
        end
        if not first then
            break
        end
        local task = table.remove(KO.tasks, first)
        KO.clock = math.max(KO.clock, task.at)
        task.fn()
    end
    if seconds then
        KO.clock = stop_at
    end
end

local touch_hooks = {}
function KO.touch()
    for _, hook in ipairs(touch_hooks) do hook() end
end

local Device = { input = {} }
function Device.input:registerEventAdjustHook(hook) touch_hooks[#touch_hooks + 1] = hook end
function Device:getPowerDevice()
    return {
        getCapacity = function() return self.battery end,
        isCharging = function() return self.charging end,
    }
end
KO.device = Device

local NetworkMgr = {}
function NetworkMgr:isWifiOn() return self.on end
function NetworkMgr:isConnected() return self.connected end
function NetworkMgr:enableWifi()
    self.ons = self.ons + 1
    if self.pending_connection then
        return nil
    end
    if self.refuse then
        -- KOReader aborts the attempt itself (_abortWifiConnection).
        self.on, self.wifi_was_on = false, false
        _G.G_reader_settings:saveSetting("wifi_was_on", false)
        return false
    end
    self.on, self.pending_connection = true, true
    if self.connects_in then
        UIManager:scheduleIn(self.connects_in, function()
            if self.on then
                self.connected, self.pending_connection, self.wifi_was_on = true, false, true
            end
        end)
    end
    return true
end
function NetworkMgr:disableWifi()
    self.offs = self.offs + 1
    self.on, self.connected, self.pending_connection = false, false, false
end
KO.radio = NetworkMgr

local Trapper = {}
function Trapper:wrap(fn)
    self.co = coroutine.create(fn)
    assert(coroutine.resume(self.co))
end
function Trapper:tap() assert(coroutine.resume(self.co, false)) end
function Trapper:confirm() return self.answer end
function Trapper:info(text)
    self.infos[#self.infos + 1] = text
    return not (self.dismiss_at and #self.infos >= self.dismiss_at)
end
function Trapper:setPausedText(...) self.paused = { ... } end
function Trapper:reset() self.resets = self.resets + 1 end
KO.trapper = Trapper

KO.PluginShare = {}

KO.InfoMessage = widget("InfoMessage")

local stubs = {
    ["ui/widget/infomessage"] = KO.InfoMessage,
    ["ui/widget/inputdialog"] = widget("InputDialog"),
    ["ui/widget/buttondialog"] = widget("ButtonDialog"),
    ["ui/widget/notification"] = widget("Notification"),
    ["ui/widget/textviewer"] = widget("TextViewer"),
    ["ui/event"] = { new = function(_, name, ...) return { handler = "on" .. name, args = { ... } } end },
    ["ui/uimanager"] = UIManager,
    ["ui/trapper"] = Trapper,
    ["pluginshare"] = KO.PluginShare,
    ["device"] = Device,
    ["ui/network/manager"] = NetworkMgr,
    ["ui/time"] = {
        to_number = function(t) return t end,
        boottime_or_monotonic = function() return KO.clock end,
    },
    ["logger"] = { info = function() end, warn = function() end, err = function() end },
    ["ffi/util"] = {
        template = function(s, ...)
            local params = { ... }
            return (s:gsub("%%([1-9][0-9]?)", function(i) return tostring(params[tonumber(i)]) end))
        end,
    },
    ["gettext"] = function(s) return s end,
}

-- The plugin modules that use KOReader's widgets: loaded afresh together.
local SCREENS = { "menu", "dialogs", "sync_ui", "sleep", "pair_ui" }

-- Fresh copies of the named plugin modules, loaded over the stand-ins.
function KO.load(...)
    local saved = {}
    for name, stub in pairs(stubs) do
        saved[name] = package.loaded[name]
        package.loaded[name] = stub
    end
    for _, name in ipairs(SCREENS) do
        package.loaded["readlater." .. name] = nil
    end
    local out = {}
    local ok, err = pcall(function(...)
        for i = 1, select("#", ...) do
            out[i] = require("readlater." .. select(i, ...))
        end
    end, ...)
    for _, name in ipairs(SCREENS) do
        package.loaded["readlater." .. name] = nil
    end
    for name in pairs(stubs) do
        package.loaded[name] = saved[name]
    end
    assert(ok, err)
    return unpack(out)
end

function KO.reset()
    KO.shown, KO.repaints = {}, 0
    Trapper.answer = nil
    Trapper.infos, Trapper.dismiss_at, Trapper.paused, Trapper.resets = {}, nil, nil, 0
    KO.PluginShare.pause_auto_suspend = nil
    KO.ui = nil
    KO.clock, KO.tasks, KO.standby = 1000, {}, 0
    Device.screen_saver_mode, Device.is_cover_closed = false, false
    Device.battery, Device.charging = 80, false
    NetworkMgr.on, NetworkMgr.connected, NetworkMgr.pending_connection = false, false, false
    NetworkMgr.connects_in, NetworkMgr.refuse, NetworkMgr.wifi_was_on = 3, nil, false
    NetworkMgr.ons, NetworkMgr.offs = 0, 0
end

function KO.with_engine(engine, fn)
    local saved = package.loaded["readlater.sync"]
    package.loaded["readlater.sync"] = engine
    local ok, err = pcall(fn)
    package.loaded["readlater.sync"] = saved
    assert(ok, err)
end

function KO.top() return KO.shown[#KO.shown] end

function KO.all_text()
    local parts = {}
    for _, w in ipairs(KO.shown) do
        parts[#parts + 1] = tostring(w.text) .. tostring(w.title) .. tostring(w.description) .. tostring(w.input_hint)
    end
    return table.concat(parts, "\n")
end

-- A stand-in for KOReader's LuaSettings.
function KO.settings_store(data)
    local s = { data = data or {} }
    function s:readSetting(k) return self.data[k] end
    function s:saveSetting(k, v) self.data[k] = v return self end
    function s:delSetting(k) self.data[k] = nil return self end
    function s:flush() end
    return s
end

-- A new empty folder for a test's files.
function KO.temp_dir()
    local dir = os.tmpname()
    os.remove(dir)
    assert(os.execute("mkdir -p '" .. dir .. "'"))
    return dir
end

KO.reset()
return KO
