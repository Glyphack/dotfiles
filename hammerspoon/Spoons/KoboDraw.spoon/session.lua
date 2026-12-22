-- Session: one running overlay with its note, renderer and connection to
-- the hub.

local import = ...
local Connection = import("connection")
local HubApi = import("api")
local JsonReader = import("json")
local Mouse = import("mouse")
local Note = import("note")
local Overlay = import("overlay")
local Pairing = import("pairing")
local Renderer = import("renderer")
local Switches = import("switches")
local Util = import("util")

local CAPTURE_DELAY = 0.08
local NO_NOTE = "No note open on the tablet"
-- How long the alert about a saved selection stays, in seconds.
local CLIP_ALERT_SECONDS = 4
local SCREEN_OFF_ERROR = "Screen pictures are off on the Mac. Turn on Ask for screen pictures in the KoboDraw panel there."
local SCREEN_FAILED_ERROR = "The Mac could not send its screen"

local Session = {}
Session.__index = Session

-- token is the LocalToken for the websocket and the /api requests.
-- onCapture(capturing) runs before and after a capture of the screen.
function Session.new(settings, token)
    local self = setmetatable({ settings = settings, messages = 0, hoverOn = false, capturing = false,
        onCapture = function() end }, Session)
    self.note = Note.new()
    self.mouse = Mouse.new()
    self.overlay = Overlay.new(settings)
    self.renderer = Renderer.new(self.overlay, self.note, settings)
    self.api = HubApi.new(Util.httpBase(settings.url), token)
    self.connection = Connection.new({
        url = settings.url,
        token = token,
        onMessage = function(text) self:receive(text) end,
        onStatus = function(status) self:statusChanged(status) end,
    })
    self.pairing = Pairing.new(function(msg) return self.connection:send(msg) end)
    self.screenWatcher = hs.screen.watcher.new(function() self:screensChanged() end)
    return self
end

-- Starts with the overlay hidden. Show it from the panel.
function Session:start()
    self:setVisible(false)
    self.screenWatcher:start()
    self.connection:open()
end

function Session:stop()
    self:endDrag()
    self:stopPressTap()
    self.screenWatcher:stop()
    self.pairing:stop()
    self.connection:close()
    self.renderer:stop()
    self.overlay:delete()
end

function Session:statusChanged(status)
    if status == "connected" then
        Util.log("overlay connected to the hub")
        self.connection:send({ t = "hover_on", on = Switches.hover:isOn() })
    elseif self.lastStatus == "connected" then
        Util.log("overlay lost the hub, reconnecting")
    end
    self.lastStatus = status
    if status ~= "connected" then self.pairing:closed() end
    self.overlay:setConnected(status == "connected")
    local callback = self.settings.onStatus
    if callback then callback(status) end
end

-- Keeps the overlay on its screen, or moves it to the main screen when
-- that screen is gone.
function Session:screensChanged()
    local still = hs.screen.find(self.overlay.screen:id())
    self:moveToScreen(still or hs.screen.mainScreen())
end

-- Moves the overlay to a screen, given as an hs.screen, an index or a name.
function Session:moveToScreen(screen)
    self:endDrag()
    self.overlay:place(screen)
    self.renderer:markView()
end

-- Moves the overlay and its frame to the next screen. The frame keeps its
-- relative position and size.
function Session:nextScreen()
    self:moveToScreen(self.overlay.screen:next())
end

-- Empties the overlay. New strokes and the next full note draw again.
function Session:clear()
    self.note:clear()
    self.renderer:markAll()
    self.overlay:setHasInk(false)
end

-- Asks the hub for the note the tablet shows, which draws its ink again.
function Session:follow()
    self.connection:send({ t = "follow" })
end

-- Asks the hub to show one note and stay on it.
function Session:open(noteId)
    self.connection:send({ t = "open", note = noteId })
end

function Session:status()
    local overlay = self.overlay
    return {
        running = true,
        connection = self.connection.status,
        visible = overlay.visible,
        screen = overlay.screen:name(),
        note = self.note.id,
        name = self.note.name,
        elements = #self.note.order,
        canvasElements = overlay.ink:elementCount(),
        messages = self.messages,
        view = self.note.view,
        frame = { rect = overlay.frame.rect, screen = overlay.screen:name(), visible = overlay:frameShown() },
        hover = { on = self.hoverOn, shown = overlay.cursor.visible },
        pairSeconds = self.pairing:secondsLeft(),
        allow = { mouse = Switches.mouse:isOn(), screen = Switches.screen:isOn() },
    }
end

------------------------------------------------------------------------------
-- Clicks on the overlay: while it is shown, an event tap watches mouse
-- presses. A press on the close button or a frame handle is swallowed
-- together with the moves and the release that follow; every other press
-- passes through. The close button hides the overlay on release, a handle
-- moves or resizes the frame and saves it on release.
------------------------------------------------------------------------------

function Session:setVisible(visible)
    if visible then
        self.overlay:show()
        self.renderer:resume()
        self:startPressTap()
        return
    end
    self:endDrag()
    self:stopPressTap()
    self.overlay:hide()
end

function Session:showFrame(visible)
    if not visible then self:endDrag() end
    self.overlay:setFrameVisible(visible)
end

function Session:startPressTap()
    if self.pressTap then return end
    self.pressTap = hs.eventtap.new({ hs.eventtap.event.types.leftMouseDown }, function(event)
        local point = event:location()
        local kind = self.overlay:hitAt(point)
        if not kind then return false end
        self:beginDrag(kind, point)
        return true
    end)
    self.pressTap:start()
end

function Session:stopPressTap()
    if not self.pressTap then return end
    self.pressTap:stop()
    self.pressTap = nil
end

function Session:resetFrame()
    self:endDrag()
    self.overlay.frame:reset(self.overlay.screen)
    self.overlay.frame:save()
    self:frameChanged()
end

function Session:frameChanged()
    self.overlay:placeFrame()
    self.renderer:markView()
end

-- Follows a press on kind ("close", "move" or "resize") from the mouse
-- point where it was pressed until the button is released. Those events are
-- swallowed so the app below sees nothing of them.
function Session:beginDrag(kind, point)
    self:endDrag()
    local r = self.overlay.frame.rect
    local types = hs.eventtap.event.types
    local tap = hs.eventtap.new({ types.leftMouseDragged, types.leftMouseUp }, function(event)
        if event:getType() == types.leftMouseUp then
            self:release()
        else
            self:dragTo(event:location())
        end
        return true
    end)
    self.drag = { kind = kind, mouse = point, rect = { x = r.x, y = r.y, w = r.w, h = r.h }, tap = tap }
    tap:start()
end

function Session:dragTo(point)
    local drag = self.drag
    if not drag or drag.kind == "close" then return end
    local frame = self.overlay.frame
    local dx, dy = point.x - drag.mouse.x, point.y - drag.mouse.y
    if drag.kind == "move" then
        frame:moveFrom(drag.rect, dx, dy)
    else
        frame:resizeFrom(drag.rect, dx, dy)
    end
    self:frameChanged()
end

-- The mouse button went up: a press on the close button hides the overlay.
function Session:release()
    local drag = self.drag
    self:endDrag()
    if drag and drag.kind == "close" then self:setVisible(false) end
end

-- Stops following the mouse and saves the frame when it was moved or resized.
function Session:endDrag()
    local drag = self.drag
    if not drag then return end
    self.drag = nil
    drag.tap:stop()
    if drag.kind ~= "close" then self.overlay.frame:save() end
end

------------------------------------------------------------------------------
-- Aiming aids: hover streaming and sending the Mac screen to the tablet.
------------------------------------------------------------------------------

-- Saves the hover cursor choice and asks the hub to pass it on. The choice
-- is sent again every time the overlay connects. Returns false when the hub
-- is not connected.
function Session:setHover(on)
    Switches.hover:set(on)
    if self.connection:send({ t = "hover_on", on = on == true }) then return true end
    hs.alert.show("kobodraw: hub not connected")
    return false
end

-- Hides the overlay, captures the whole screen a moment later, shows the
-- overlay again, flashes the screen with an alert and posts the image as the
-- note's background. fromTablet marks a request from the tablet, which gets
-- a background error back when the picture cannot be sent.
function Session:sendScreen(noteId, fromTablet)
    noteId = noteId or self.note.id
    if not noteId then
        hs.alert.show(NO_NOTE)
        return
    end
    if self.capturing then return end
    self.capturing = true
    self.onCapture(true)
    local req = { note = noteId, fromTablet = fromTablet == true }
    self.overlay:conceal()
    hs.timer.doAfter(CAPTURE_DELAY, function()
        self.capturing = false
        if not self.overlay.ink then
            self.onCapture(false)
            return
        end
        local path, sizeOrError = self.overlay:capture()
        self.onCapture(false)
        self.overlay:reveal()
        if not path then
            self:screenFailed(req, tostring(sizeOrError))
            return
        end
        self.overlay:flashScreen()
        hs.alert.show("Sending screen to tablet")
        self:postBackground(req, path)
    end)
end

-- Answers the tablet's screenshot request with a background error.
function Session:refuseScreen(noteId, text)
    self.connection:send({ t = "background", note = noteId, error = text })
end

-- Logs why the screen for req was not sent and shows an alert. The tablet
-- gets a background error when it asked for the picture.
function Session:screenFailed(req, reason)
    Util.log("sending the screen failed: " .. reason)
    hs.alert.show("kobodraw: sending the screen failed")
    if req.fromTablet then self:refuseScreen(req.note, SCREEN_FAILED_ERROR) end
end

-- Posts the image file at path as the background of req's note and removes
-- the file.
function Session:postBackground(req, path)
    local file = io.open(path, "rb")
    if not file then
        self:screenFailed(req, "cannot read " .. path)
        return
    end
    local data = file:read("a")
    file:close()
    os.remove(path)
    self.api:setBackground(req.note, data, function(code, body)
        if Util.isSuccess(code) then
            Util.log("sent the screen to the tablet (" .. #data .. " bytes)")
            return
        end
        self:screenFailed(req, HubApi.failure(code, body))
    end)
end

function Session:clearBackground()
    local noteId = self.note.id
    if not noteId then
        hs.alert.show(NO_NOTE)
        return
    end
    self.api:clearBackground(noteId, function(code, body)
        if Util.isSuccess(code) then
            Util.log("cleared the tablet background")
            return
        end
        local reason = HubApi.failure(code, body)
        Util.log("clearing the background failed: " .. reason)
        hs.alert.show("kobodraw: clearing the background failed (" .. reason .. ")")
    end)
end

------------------------------------------------------------------------------
-- Messages from the hub
------------------------------------------------------------------------------

function Session:receive(text)
    local msg = JsonReader.decode(text)
    if type(msg) ~= "table" then return end
    self.messages = self.messages + 1
    local handler = Session.handlers[msg.t]
    if handler then handler(self, msg) end
    self.overlay:setHasInk(#self.note.order > 0)
end

-- Stores the element of a begin or add message and draws it. isLive marks
-- it as a stroke still being drawn.
function Session:addElement(msg, isLive)
    if not self.note:accepts(msg.note) then return end
    if type(msg.el) ~= "table" then return end
    local isNew = self.note:put(msg.el)
    if isLive then
        self.note:setLive(msg.el.id, true)
        self.overlay.cursor:hide()
    end
    if isNew then
        self.renderer:add(msg.el.id)
        return
    end
    self.renderer:markAll()
end

Session.handlers = {}

-- A full note. A newer copy of the shown note only redraws what differs.
function Session.handlers.note(self, msg)
    if type(msg.note) ~= "table" then return end
    local changes = self.note:load(msg.note)
    self.renderer:markView()
    if not changes then
        self.renderer:markAll()
        return
    end
    for _, id in ipairs(changes.changed) do self.renderer:markElement(id) end
    for _, id in ipairs(changes.added) do self.renderer:add(id) end
end

function Session.handlers.begin(self, msg)
    self:addElement(msg, true)
end

function Session.handlers.add(self, msg)
    self:addElement(msg, false)
end

Session.handlers["end"] = function(self, msg)
    if not self.note:accepts(msg.note) then return end
    if not self.note.live[msg.id] then return end
    self.note:setLive(msg.id, false)
    self.renderer:markFinished(msg.id)
end

function Session.handlers.update(self, msg)
    if not self.note:accepts(msg.note) then return end
    if type(msg.el) ~= "table" then return end
    if self.note:put(msg.el) then
        self.renderer:add(msg.el.id)
        return
    end
    self.renderer:markElement(msg.el.id)
end

function Session.handlers.pts(self, msg)
    if not self.note:accepts(msg.note) then return end
    if self.note:appendPoints(msg.id, msg.points, msg.pressures) then self.renderer:markPoints(msg.id) end
end

function Session.handlers.delete(self, msg)
    if not self.note:accepts(msg.note) then return end
    if self.note:remove(msg.ids) then self.renderer:markAll() end
end

function Session.handlers.view(self, msg)
    if not self.note:accepts(msg.note) then return end
    self.note:setView(msg.scrollX, msg.scrollY, msg.zoom)
    self.renderer:markView()
end

function Session.handlers.rename(self, msg)
    if not self.note:accepts(msg.note) then return end
    self.note.name = msg.name
end

function Session.handlers.hover(self, msg)
    if msg.off then
        self.overlay.cursor:hide()
        return
    end
    if not self.note:accepts(msg.note) then return end
    local x, y = tonumber(msg.x), tonumber(msg.y)
    if not x or not y then return end
    self.overlay:showCursor(self.note.view, x, y)
end

-- A pen tap or pen scroll that acts as the Mac's mouse at a scene point.
-- It is ignored while Click and scroll here is off, while the overlay is not
-- on screen, and when the point falls outside the visible frame.
function Session.handlers.mouse(self, msg)
    if not Switches.mouse:isOn() then return end
    if not self.note:accepts(msg.note) or not self.overlay:isShown() then return end
    local x, y = tonumber(msg.x), tonumber(msg.y)
    if not x or not y then return end
    local point = self.overlay:mousePoint(self.note.view, x, y)
    if not point then return end
    if msg.kind == "click" then
        self.mouse:click(point)
        return
    end
    if msg.kind ~= "scroll" then return end
    local scale = self.overlay:tabletScale()
    self.mouse:scroll(point, (tonumber(msg.dx) or 0) * scale, (tonumber(msg.dy) or 0) * scale)
end

function Session.handlers.hover_on(self, msg)
    self.hoverOn = msg.on == true
end

-- The tablet's screen size, which changes when it is turned.
function Session.handlers.screen(self, msg)
    if not self.overlay.frame:setTablet(msg.w, msg.h) then return end
    self:endDrag()
    self:frameChanged()
end

-- The tablet asks for the screen. While Ask for screen
-- pictures is off it gets a background error instead.
function Session.handlers.screenshot(self, msg)
    if not self.note:accepts(msg.note) then return end
    local noteId = msg.note or self.note.id
    if not noteId then return end
    if not Switches.screen:isOn() then
        Util.log("the tablet asked for the screen, but screen pictures are off")
        self:refuseScreen(noteId, SCREEN_OFF_ERROR)
        return
    end
    self:sendScreen(noteId, true)
end

-- The hub saved a selection the tablet sent: a short alert names the file.
function Session.handlers.clip_saved(self, msg)
    if type(msg.file) ~= "string" or msg.file == "" then return end
    Util.log("selection from the tablet saved as " .. msg.file .. " in " .. tostring(msg.dir))
    hs.alert.show("Kobo selection saved: " .. (msg.file:gsub("%.svg$", "")), CLIP_ALERT_SECONDS)
end

-- A tablet asks to pair. The prompt opens outside this websocket callback.
function Session.handlers.pair_request(self, msg)
    self.pairing:request(msg)
end

-- A pairing request ended.
function Session.handlers.pair_done(self, msg)
    self.pairing:done(msg)
end

return Session
