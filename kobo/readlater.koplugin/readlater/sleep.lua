--[[
Sends what waits when the device goes to sleep with Wi-Fi on
(SyncUI.before_sleep). Wi-Fi is never turned on for it, and what cannot go now
waits.

KOReader sleeps through UIManager.event_handlers.Suspend, which turns Wi-Fi off.
This module puts its own handler in front of that one, once. Other plugins do
the same before or after this one, so the replaced handler is never put back.
It is called once for every sleep, after a fault too: the device always sleeps.

The screen stands still meanwhile, and a press of the power button is read only
afterwards, by a device that sleeps already and would wake up. So KOReader's loop
gets one short turn before the device sleeps. Not with the cover closed:
KOReader ignores the button then, and an opened cover must wake it up.
]]

local Device = require("device")
local UIManager = require("ui/uimanager")

local Sleep = {}

-- Seconds of that turn.
Sleep.TURN = 0.3

-- get_plugin returns the newest plugin instance (main.lua), or nil.
function Sleep.install(get_plugin)
    local replaced = UIManager.event_handlers.Suspend
    if Sleep.installed or not replaced then
        return
    end
    Sleep.installed = true
    local waiting = false
    UIManager.event_handlers.Suspend = function()
        if waiting then
            return
        end
        local plugin = get_plugin()
        local sent = false
        -- Not when it sleeps already (a charger was plugged in).
        if plugin and not Device.screen_saver_mode then
            plugin:guarded(false, function() sent = require("readlater.sync_ui").before_sleep(plugin) end)
        end
        if not sent or Device.is_cover_closed then
            replaced()
            return
        end
        waiting = true
        UIManager:scheduleIn(Sleep.TURN, function()
            waiting = false
            replaced()
        end)
    end
end

return Sleep
