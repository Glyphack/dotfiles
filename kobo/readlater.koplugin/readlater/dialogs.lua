--[[
The small screens the plugin shows with plain KOReader widgets: a message,
a message for a step that blocks the screen, a short notice that goes
away by itself, a long text to page through, text typed by the owner, and
the wait for Wi-Fi.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Dialogs = {}

-- Shows a message until tapped. after_work: a tap from before it was there
-- does not close it.
function Dialogs.tell(text, after_work)
    UIManager:show(InfoMessage:new{ text = text, flush_events_on_show = after_work })
end

-- Shows a message and paints it at once, for a step that blocks the
-- screen right after. Returns the function that takes it away.
function Dialogs.busy(text)
    local info = InfoMessage:new{ text = text }
    UIManager:show(info)
    UIManager:forceRePaint()
    return function()
        UIManager:close(info)
    end
end

-- Shows a line at the top of the screen for a few seconds.
function Dialogs.notice(text)
    UIManager:show(Notification:new{ text = text })
end

-- Shows a long text to page through, under a title.
function Dialogs.show_text(title, text)
    UIManager:show(TextViewer:new{ title = title, text = text })
end

--[[
Asks for text. opts: title, description, hint, text (what the field
starts with, default empty), multiline (a note: several lines, as tall as
the screen allows) and save(text), which returns true, or nil and why the
text is refused; then the reason shows and the dialog stays.
]]
function Dialogs.ask_text(opts)
    local dialog
    dialog = InputDialog:new{
        title = opts.title,
        description = opts.description,
        input = opts.text or "",
        input_hint = opts.hint,
        allow_newline = opts.multiline or nil,
        add_scroll_buttons = opts.multiline or nil,
        use_available_height = opts.multiline or nil,
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dialog)
                end,
            },
            {
                text = _("Save"),
                is_enter_default = not opts.multiline,
                callback = function()
                    local ok, why = opts.save(dialog:getInputText())
                    if ok then
                        UIManager:close(dialog)
                    else
                        Dialogs.tell(why)
                    end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--[[
Runs fn once Wi-Fi is connected. When it is off, a dialog that says
`text` with Cancel stays while KOReader turns Wi-Fi on, and fn runs only
if that dialog is still there when Wi-Fi is up; after Cancel nothing
happens. The dialog has no tap-outside close; only Cancel cancels.
KOReader can also end its attempt without calling back: it gives up
after about 45 s with its own error, or its list of networks is closed.
Its NetworkMgr.pending_connection turns false then, so a check each
second while the dialog waits closes it too: fn runs if Wi-Fi is up
after all. (A KOReader without that flag leaves the dialog to Cancel.)
`failed` holds the texts for Wi-Fi that does not come on (no_wifi) and
for KOReader still busy connecting (busy).
]]
function Dialogs.when_connected(text, fn, failed)
    if NetworkMgr:isConnected() then
        fn()
        return
    end
    local waiting
    local state = "waiting"
    waiting = ButtonDialog:new{
        title = text,
        title_align = "center",
        modal = true,
        dismissable = false,
        buttons = { { {
            text = _("Cancel"),
            callback = function()
                state = "cancelled"
                UIManager:close(waiting)
            end,
        } } },
    }
    UIManager:show(waiting)
    local function connected()
        if state ~= "waiting" or not UIManager:isWidgetShown(waiting) then
            return
        end
        state = "done"
        UIManager:close(waiting)
        fn()
    end
    -- Closes the dialog for Wi-Fi that did not come on. KOReader usually
    -- said why already in a message over it (one other than its own
    -- "Connecting" message `info`); a second message would only stack on
    -- top of it.
    local function not_connected(info)
        state = "done"
        local top = UIManager:getTopmostVisibleWidget()
        UIManager:close(waiting)
        if top == waiting or (info and top == info) then
            Dialogs.tell(failed.no_wifi)
        end
    end
    local status = NetworkMgr:turnOnWifiAndWaitForConnection(connected)
    if state ~= "waiting" then
        -- Wi-Fi was up after all and fn already ran.
        return
    end
    if status == false then
        not_connected()
    elseif status == nil then
        -- Another connection attempt is still going on; KOReader drops
        -- this one.
        state = "done"
        UIManager:close(waiting)
        Dialogs.tell(failed.busy)
    else
        local function check()
            if state ~= "waiting" or not UIManager:isWidgetShown(waiting) then
                return
            end
            if NetworkMgr.pending_connection ~= false then
                UIManager:scheduleIn(1, check)
            elseif NetworkMgr:isConnected() then
                connected()
            else
                not_connected(status)
            end
        end
        UIManager:scheduleIn(1, check)
    end
end

return Dialogs
