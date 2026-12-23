--[[
Settings > Pair with your computer, for the reading server on the owner's
computer (sides.lua, `paired`; pair.lua does the exchange).

The owner runs `pair` on the computer and taps here. The computer is looked
for on the network; when it does not answer, its address can be typed. Then
the code shows until the owner typed it on the computer, or cancels. When
it fits, the address, the secret and the certificate are stored for that
side and the plugin syncs with it from then on. The secret is never shown.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local Dialogs = require("readlater.dialogs")
local Pair = require("readlater.pair")
local Sides = require("readlater.sides")
local _ = require("gettext")
local T = require("ffi/util").template

local PairUI = {}

-- Seconds between two questions whether the code was typed.
PairUI.EVERY = 2

local HOW = _("On the computer, in the folder of the reading server, run:\n./start.sh pair")

-- What to say when pairing did not work.
function PairUI.failure_text(reason, err)
    local texts = {
        closed = _("Pairing is not open on the computer.") .. "\n\n" .. HOW .. "\n\n" .. _("Then tap Pair again, within three minutes."),
        busy = _("Another e-reader is pairing with the computer right now. Try again in a moment."),
        wrong_code = _("The code typed on the computer was not the one shown here. Nothing was paired. Tap Pair to try again."),
        declined = _("Pairing was refused on the computer."),
        mismatch = _("The computer that answered does not know the code, so it is not the one you typed it on. Nothing was paired. Somebody else on this network may have answered: try again, and on a network you do not trust, do not."),
        no_random = _("The e-reader could not make a code."),
    }
    return texts[reason] or T(_("The computer could not be reached: %1\n\nIt has to be awake and on the same Wi-Fi, with the reading server running."), err or reason)
end

--[[
The exchange without its screens (the bench drives it too). on_code(code)
when the code is to be shown; on_done(result) with the result of Pair.poll
once it is no longer waiting. Returns a function that stops asking, or nil,
the reason and the error when the computer refused at the start.
]]
function PairUI.begin(plugin, base, on_code, on_done)
    local shared = plugin.shared
    local session, reason, err = Pair.start{ https = shared.https, net = shared.net, base = base, name = PairUI.device_name() }
    if not session then
        return nil, reason, err
    end
    local running = true
    local left = session.seconds + 10
    local function ask()
        if not running then
            return
        end
        local result = Pair.poll(session)
        left = left - PairUI.EVERY
        if result == "waiting" and left > 0 then
            UIManager:scheduleIn(PairUI.EVERY, ask)
            return
        end
        running = false
        if result == "waiting" then
            result = { ok = false, reason = "closed" }
        end
        if result.ok then
            PairUI.keep(plugin, result)
        end
        on_done(result)
    end
    on_code(Pair.group(session.code))
    UIManager:scheduleIn(0, ask)
    return function() running = false end
end

-- Stores what pairing gave, and chooses the side.
function PairUI.keep(plugin, result)
    local settings = plugin.shared.settings
    local side = Sides.computer
    assert(settings:set("api_base", result.base, side))
    assert(settings:set("pin", result.fingerprint, side))
    assert(settings:set("token", result.secret, side))
    assert(settings:set("side", side.id))
end

-- What the computer shows for this device.
function PairUI.device_name()
    local ok, Device = pcall(require, "device")
    local model = ok and type(Device.model) == "string" and Device.model or ""
    return model ~= "" and ("Kobo " .. model:gsub("^Kobo_?", "")) or "Kobo"
end

local function with(plugin, base, touchmenu)
    local done = Dialogs.busy(_("Asking the computer…"))
    local dialog
    local stop, reason, err = PairUI.begin(plugin, base, function(code)
        dialog = ButtonDialog:new{
            title = T(_("Type this code on the computer:\n\n%1\n\nIt waits there for three minutes."), code),
            title_align = "center",
            modal = true,
            dismissable = false,
            buttons = { { { text = _("Cancel"), callback = function() dialog.cancel() end } } },
        }
    end, function(result)
        UIManager:close(dialog)
        if touchmenu then
            touchmenu:updateItems()
        end
        Dialogs.tell(result.ok and T(_("Paired with %1. The plugin syncs with Obsidian through that computer now."), result.name ~= "" and result.name or _("the computer"))
            or PairUI.failure_text(result.reason, result.error))
    end)
    done()
    if not stop then
        Dialogs.tell(PairUI.failure_text(reason, err))
        return
    end
    dialog.cancel = function()
        stop()
        UIManager:close(dialog)
    end
    UIManager:show(dialog)
end

-- Asks for the address when the computer was not found by itself.
local function ask_address(plugin, touchmenu, found)
    Dialogs.ask_text{
        title = _("Address of your computer"),
        description = (found and _("A reading server answered, but pairing is not open there.") or _("No reading server answered on this network."))
            .. "\n\n" .. HOW .. "\n\n" .. _("Then tap Pair again. When that does not find it, type the address the server shows here, like 192.168.1.20:7323."),
        text = (plugin.shared.settings:get("api_base", Sides.computer) or ""):gsub("^https://", ""),
        hint = "192.168.1.20:7323",
        save = function(text)
            local base = Pair.base_of(text)
            if not base then
                return nil, _("That is not an address. It looks like 192.168.1.20:7323.")
            end
            UIManager:nextTick(function() with(plugin, base, touchmenu) end)
            return true
        end,
    }
end

function PairUI.run(plugin, touchmenu)
    local shared = plugin.shared
    shared.wifi(_("Waiting for Wi-Fi to pair…"), function()
        local done = Dialogs.busy(_("Looking for your computer…"))
        local found = Pair.find(shared.net)
        done()
        for _, server in ipairs(found) do
            if server.open then
                with(plugin, server.base, touchmenu)
                return
            end
        end
        ask_address(plugin, touchmenu, #found > 0)
    end, {
        no_wifi = _("Wi-Fi did not connect, so the e-reader could not pair. Check Wi-Fi and try again."),
        busy = _("Wi-Fi is still connecting from an earlier request. Try again in a moment."),
    })
end

return PairUI
