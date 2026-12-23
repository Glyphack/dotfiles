-- The wait for Wi-Fi (dialogs.lua) over the stand-ins of
-- tests/fake_koreader.lua.

local T = require("helper")
local KO = require("fake_koreader")

local Dialogs = KO.load("dialogs")

T.case("Wi-Fi: waits while it comes on, says so when it does not, and Cancel stops it", function()
    local ran, answer = 0, nil
    local radio = KO.radio
    -- What KOReader does when asked for Wi-Fi: answer(connected) says how.
    radio.turnOnWifiAndWaitForConnection = function(_, connected) return answer(connected) end
    local function ask(how)
        KO.reset()
        answer = how
        Dialogs.when_connected("waiting", function() ran = ran + 1 end, { no_wifi = "no wifi", busy = "busy" })
    end

    ask(function(connected) connected() return true end)
    T.eq(ran, 1)
    T.eq(#KO.shown, 0, "the waiting dialog closed")

    ask(function() return false end)
    T.eq(ran, 1)
    T.eq(#KO.shown, 1)
    T.eq(KO.top().text, "no wifi")

    ask(function() return nil end)
    T.eq(#KO.shown, 1)
    T.eq(KO.top().text, "busy")

    -- KOReader gives up by itself, later.
    ask(function() radio.pending_connection = true return true end)
    KO.run(3)
    T.eq(KO.top().kind, "ButtonDialog", "still waiting")
    radio.pending_connection = false
    KO.run(3)
    T.eq(#KO.shown, 1)
    T.eq(KO.top().text, "no wifi")

    -- KOReader is connecting; the owner taps Cancel, then Wi-Fi comes up.
    local late
    ask(function(connected) late, radio.pending_connection = connected, true return true end)
    T.eq(KO.top().dismissable, false)
    KO.top().buttons[1][1].callback()
    radio.connected, radio.pending_connection = true, false
    late()
    KO.run()
    T.eq(ran, 1, "nothing runs after Cancel")
    T.eq(#KO.shown, 0)
    radio.turnOnWifiAndWaitForConnection = nil
end)
