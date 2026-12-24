--[[
Settings > Pair with your computer (pair.lua does the exchange).

The owner runs `read-later pair` on the computer and taps here. The computer is
looked for on the network; when it does not answer, its address can be typed.
Then the code shows until the owner typed it on the computer, or cancels, or
pairing closes there. When it fits, the address, the secret and the certificate
are stored and the plugin syncs with that computer from then on. The secret is
never shown.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local UIManager = require("ui/uimanager")
local Dialogs = require("readlater.dialogs")
local Pair = require("readlater.pair")
local _ = require("gettext")
local T = require("ffi/util").template

local PairUI = {}

-- Seconds between two questions whether the code was typed.
PairUI.EVERY = 2

local HOW = _("On the computer, run:\nread-later pair <the folder of your vault>")

-- What to say when pairing did not work.
local function failure_text(reason, err)
    local texts = {
        closed = _("Pairing is not open on the computer.") .. "\n\n" .. HOW .. "\n\n" .. _("Then tap Pair again, within three minutes."),
        mismatch = _("The computer that answered does not know the code, so it is not the one you typed it on. Nothing was paired. Somebody else on this network may have answered: try again, and on a network you do not trust, do not."),
    }
    return texts[reason] or T(_("The computer could not be reached: %1\n\nIt has to be awake and on the same Wi-Fi, with read-later running."), err or reason)
end

local function with(plugin, base, touchmenu)
    local done = Dialogs.busy(_("Asking the computer…"))
    -- What the computer shows for this device.
    local session, reason, err = Pair.start(base, "Kobo " .. Device.model:gsub("^Kobo_?", ""))
    done()
    if not session then
        Dialogs.tell(failure_text(reason, err))
        return
    end
    local running = true
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Type this code on the computer:\n\n%1\n\nIt waits there for three minutes."), session.code:gsub("(....)", "%1 ")),
        title_align = "center",
        modal = true,
        dismissable = false,
        buttons = { { { text = _("Cancel"), callback = function()
            running = false
            UIManager:close(dialog)
        end } } },
    }
    UIManager:show(dialog)
    local function ask()
        if not running then
            return
        end
        local secret, why, wrong = Pair.poll(session)
        if secret == "waiting" then
            UIManager:scheduleIn(PairUI.EVERY, ask)
            return
        end
        UIManager:close(dialog)
        if secret then
            local settings = plugin.shared.settings
            settings:set("address", session.base)
            settings:set("pin", session.fingerprint)
            settings:set("secret", secret)
        end
        touchmenu:updateItems()
        Dialogs.tell(secret and _("Paired. The plugin syncs with that computer now.") or failure_text(why, wrong))
    end
    UIManager:scheduleIn(0, ask)
end

-- Asks for the address when the computer was not found by itself.
local function ask_address(plugin, touchmenu, found)
    Dialogs.ask_text{
        title = _("Address of your computer"),
        description = (found and _("Your computer answered, but pairing is not open there.") or _("Your computer did not answer on this network."))
            .. "\n\n" .. HOW .. "\n\n" .. _("Then tap Pair again. When that does not find it, type the address read-later shows here, like 192.168.1.20:7323."),
        text = (plugin.shared.settings:get("address") or ""):gsub("^https://", ""),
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
    plugin.shared.wifi(_("Waiting for Wi-Fi to pair…"), function()
        local done = Dialogs.busy(_("Looking for your computer…"))
        local found = Pair.find()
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
