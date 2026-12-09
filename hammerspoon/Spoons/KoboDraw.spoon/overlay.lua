-- The windows on screen: Handle, FrameView, Cursor and the Overlay that owns
-- them all. No window takes mouse events, so every click passes through to
-- the apps below.

local import = ...
local Frame = import("frame")
local Util = import("util")

local DOT_SIZE = 8
local DOT_INSET = 6
local HANDLE_SIZE = 26
local CLOSE_BUTTON_SIZE = 22
local CLOSE_BUTTON_INSET = 4
local CURSOR_SIZE = 44
local CURSOR_HIDE_SECONDS = 0.4
local CAPTURE_FILE = "kobodraw-screen.png"
local FLASH_SECONDS = 0.2
local FLASH_FADE_SECONDS = 0.35
local FLASH_FILL = { white = 1, alpha = 0.45 }
local FLASH_EDGE = { red = 0.1, green = 0.45, blue = 0.9, alpha = 0.95 }
local FLASH_EDGE_WIDTH = 4
local WINDOW_BEHAVIOR = { "canJoinAllSpaces", "stationary" }

-- A click-through canvas window that shows on every Space.
local function newWindow(frame, level, alpha)
    local c = hs.canvas.new(frame)
    c:level(level)
    c:behavior(WINDOW_BEHAVIOR)
    c:clickActivating(false)
    if alpha then c:alpha(alpha) end
    return c
end

------------------------------------------------------------------------------
-- Handle: a small square window with a glyph on a dark rounded square. It
-- is click-through like every other window; contains tells whether a mouse
-- point is on it.
------------------------------------------------------------------------------

local Handle = {}
Handle.__index = Handle

local HANDLE_FILL = { white = 0.12, alpha = 0.7 }
local HANDLE_TEXT = { white = 1, alpha = 0.95 }

function Handle.new(size, glyph, glyphSize, level)
    local self = setmetatable({ rect = { x = 0, y = 0, w = size, h = size } }, Handle)
    self.window = newWindow(self.rect, level)
    self.window:appendElements(
        { type = "rectangle", action = "fill", fillColor = HANDLE_FILL, roundedRectRadii = { xRadius = 8, yRadius = 8 } },
        { type = "text", text = glyph, textSize = glyphSize, textColor = HANDLE_TEXT, textAlignment = "center",
          frame = { x = 0, y = (size - glyphSize * 1.25) / 2, w = size, h = glyphSize * 1.3 } }
    )
    return self
end

-- Moves the top left corner to an absolute screen point, rounded to whole
-- points, which is where the window server puts a window anyway.
function Handle:place(x, y)
    self.rect.x, self.rect.y = math.floor(x + 0.5), math.floor(y + 0.5)
    self.window:topLeft(self.rect)
end

-- True when an absolute screen point is on the handle.
function Handle:contains(point)
    local r = self.rect
    return point.x >= r.x and point.x < r.x + r.w and point.y >= r.y and point.y < r.y + r.h
end

function Handle:show() self.window:show() end

function Handle:hide() self.window:hide() end

function Handle:delete() self.window:delete() end

------------------------------------------------------------------------------
-- FrameView: the frame drawn on screen. An outline window with a small
-- label, a move handle on the top edge and a resize handle in the bottom
-- right corner.
------------------------------------------------------------------------------

local FrameView = {}
FrameView.__index = FrameView

function FrameView.new(level)
    local self = setmetatable({}, FrameView)
    self.outline = newWindow({ x = 0, y = 0, w = 10, h = 10 }, level)
    self.outline:appendElements(
        { type = "rectangle", action = "stroke", strokeWidth = 1, strokeColor = { white = 0.5, alpha = 0.6 },
          roundedRectRadii = { xRadius = 6, yRadius = 6 }, frame = { x = 0.5, y = 0.5, w = 9, h = 9 } },
        { type = "text", text = "Kobo", textSize = 11, textColor = { white = 0.45, alpha = 0.8 },
          frame = { x = 8, y = 5, w = 60, h = 16 } }
    )
    self.move = Handle.new(HANDLE_SIZE, "✥", 16, level)
    self.resize = Handle.new(HANDLE_SIZE, "⤡", 16, level)
    return self
end

-- The handle under an absolute screen point: "move", "resize" or nil.
function FrameView:handleAt(point)
    if self.move:contains(point) then return "move" end
    if self.resize:contains(point) then return "resize" end
    return nil
end

-- Places the outline on rect and the handles on its top edge and bottom
-- right corner, keeping the move handle inside screenFrame. A fixed frame
-- shows no handles.
function FrameView:place(rect, screenFrame, fixed)
    self.outline:frame(rect)
    self.outline:elementAttribute(1, "frame", { x = 0.5, y = 0.5, w = rect.w - 1, h = rect.h - 1 })
    local half = HANDLE_SIZE / 2
    self.move:place(rect.x + rect.w / 2 - half, math.max(screenFrame.y, rect.y - half))
    self.resize:place(rect.x + rect.w - HANDLE_SIZE - 2, rect.y + rect.h - HANDLE_SIZE - 2)
    self.fixed = fixed
    self:showHandles()
end

-- Shows the handles while the frame is shown and not fixed.
function FrameView:showHandles()
    if self.shown and not self.fixed then
        self.move:show()
        self.resize:show()
        return
    end
    self.move:hide()
    self.resize:hide()
end

function FrameView:show()
    self.shown = true
    self.outline:show()
    self:showHandles()
end

function FrameView:hide()
    self.shown = false
    self.outline:hide()
    self:showHandles()
end

function FrameView:delete()
    self.outline:delete()
    self.move:delete()
    self.resize:delete()
end

------------------------------------------------------------------------------
-- Cursor: a crosshair showing where the pen hovers. The window covers the
-- screen and never moves; the crosshair is one image inside it that is
-- shifted with the canvas transformation, so it keeps its size at any zoom.
-- It hides itself when no hover position arrives for a short while.
------------------------------------------------------------------------------

local Cursor = {}
Cursor.__index = Cursor

-- A ring with four ticks in the given color and line width.
local function crosshairElements(color, width)
    local c = CURSOR_SIZE / 2
    local inner, outer = 13, 19
    local function tick(x1, y1, x2, y2)
        return { type = "segments", action = "stroke", strokeColor = color, strokeWidth = width, strokeCapStyle = "round",
                 coordinates = { { x = x1, y = y1 }, { x = x2, y = y2 } } }
    end
    return {
        { type = "circle", action = "stroke", center = { x = c, y = c }, radius = 10, strokeColor = color, strokeWidth = width },
        tick(c, c - inner, c, c - outer),
        tick(c, c + inner, c, c + outer),
        tick(c - inner, c, c - outer, c),
        tick(c + inner, c, c + outer, c),
    }
end

-- The crosshair as an image: dark grey with a white edge, so it shows on
-- light and dark content.
local function crosshairImage()
    local c = hs.canvas.new({ x = 0, y = 0, w = CURSOR_SIZE, h = CURSOR_SIZE })
    c:appendElements(crosshairElements({ white = 1, alpha = 0.9 }, 3.5))
    c:appendElements(crosshairElements({ white = 0.2, alpha = 0.95 }, 1.5))
    local image = c:imageFromCanvas()
    c:delete()
    return image
end

function Cursor.new(frame, level)
    local self = setmetatable({ visible = false }, Cursor)
    self.window = newWindow(frame, level)
    self.window:appendElements({ type = "image", image = crosshairImage(), frame = { x = 0, y = 0, w = CURSOR_SIZE, h = CURSOR_SIZE } })
    self.hideTimer = hs.timer.delayed.new(CURSOR_HIDE_SECONDS, function() self:hide() end)
    return self
end

-- Moves the window to cover frame.
function Cursor:place(frame)
    self.window:frame(frame)
end

-- Centres the crosshair on a point, given in points from the window's top
-- left, and shows it.
function Cursor:showAt(x, y)
    local half = CURSOR_SIZE / 2
    self.window:transformation(hs.canvas.matrix.translate(math.floor(x - half + 0.5), math.floor(y - half + 0.5)))
    if not self.visible then self.window:show() end
    self.visible = true
    self.hideTimer:start()
end

function Cursor:hide()
    self.hideTimer:stop()
    if not self.visible then return end
    self.visible = false
    self.window:hide()
end

function Cursor:delete()
    self.hideTimer:stop()
    self.window:delete()
end

------------------------------------------------------------------------------
-- Overlay: every window of one running overlay, all on one screen. An
-- optional background canvas, the ink, recent and live canvases (see
-- Renderer), a tiny status dot, a close button in the top right corner of
-- the frame, the hover cursor and the frame view. The close button shows
-- only while there is something to close: ink on the overlay or the frame
-- outline. The close button and the frame handles get their clicks from the
-- session's event tap, which asks hitAt what is under the mouse.
------------------------------------------------------------------------------

local Overlay = {}
Overlay.__index = Overlay

local DOT_GREEN = { red = 0.18, green = 0.62, blue = 0.27, alpha = 0.9 }
local DOT_GREY = { white = 0.5, alpha = 0.8 }

local function resolveScreen(screenOrIndex)
    if screenOrIndex == nil then return hs.screen.mainScreen() end
    if type(screenOrIndex) == "number" then
        return hs.screen.allScreens()[screenOrIndex] or hs.screen.mainScreen()
    end
    if type(screenOrIndex) == "string" then
        return hs.screen.find(screenOrIndex) or hs.screen.mainScreen()
    end
    return screenOrIndex
end

-- A window level as a number, from a number or an hs.canvas.windowLevels name.
local function levelNumber(level)
    if type(level) == "number" then return level end
    return hs.canvas.windowLevels[level] or hs.canvas.windowLevels.screenSaver
end

-- The screen to start on: the option when given, else the screen of the
-- saved frame when it still exists, else the main screen.
local function startScreen(settings)
    if settings.screen ~= nil then return resolveScreen(settings.screen) end
    return Frame.savedScreen() or hs.screen.mainScreen()
end

function Overlay.new(settings)
    local self = setmetatable({ settings = settings, visible = true, concealed = false, hasInk = false }, Overlay)
    self.screen = startScreen(settings)
    self.frame = Frame.restore(self.screen)
    self.topLevel = levelNumber(settings.level) + 1
    local full = self.screen:fullFrame()
    local function layer() return newWindow(full, settings.level, settings.alpha) end
    if settings.background then
        self.background = layer()
        self.background:appendElements({ type = "rectangle", action = "fill", fillColor = Util.toColor(settings.background) })
    end
    self.ink, self.recent, self.live = layer(), layer(), layer()
    self.layers = { self.ink, self.recent, self.live }
    self.dot = newWindow(self:dotFrame(), settings.level, settings.alpha)
    self.dot:appendElements({ type = "circle", action = "fill", fillColor = DOT_GREY })
    self.closeButton = Handle.new(CLOSE_BUTTON_SIZE, "✕", 12, self.topLevel)
    self.cursor = Cursor.new(full, self.topLevel)
    -- the windows that show and hide with the overlay; the close button
    -- follows them only while closeWanted says so
    self.windows = { self.ink, self.recent, self.live, self.dot }
    if self.background then table.insert(self.windows, 1, self.background) end
    self:placeFrame()
    return self
end

function Overlay:dotFrame()
    local f = self.screen:frame()
    return { x = f.x + f.w - DOT_SIZE - DOT_INSET, y = f.y + f.h - DOT_SIZE - DOT_INSET, w = DOT_SIZE, h = DOT_SIZE }
end

-- Moves every window to a screen, given as an hs.screen, an index or a name.
function Overlay:place(screen)
    self.screen = resolveScreen(screen)
    local full = self.screen:fullFrame()
    if self.background then self.background:frame(full) end
    for _, canvas in ipairs(self.layers) do canvas:frame(full) end
    self.dot:frame(self:dotFrame())
    self.cursor:hide()
    self.cursor:place(full)
    self.frame:follow(self.screen)
    self.frame:save()
    self:placeFrame()
end

-- Scale and offset that map scene units to points from the screen's top
-- left: the tablet view onto the frame, or one unit per point with the
-- "canvas" mapping.
function Overlay:sceneMapping(view)
    if self.settings.mapping == "canvas" then return { scale = 1, ox = 0, oy = 0 } end
    return self.frame:mapping(view)
end

-- Sets the transformation of the three ink canvases for a tablet view.
function Overlay:applyView(view)
    local m = self:sceneMapping(view)
    local matrix = hs.canvas.matrix.translate(m.ox - view.x * m.scale, m.oy - view.y * m.scale):scale(m.scale)
    for _, canvas in ipairs(self.layers) do canvas:transformation(matrix) end
end

-- Shows the hover cursor at a scene point, using the same mapping as the ink.
function Overlay:showCursor(view, x, y)
    if not self:isShown() then return end
    local m = self:sceneMapping(view)
    self.cursor:showAt(m.ox + (x - view.x) * m.scale, m.oy + (y - view.y) * m.scale)
end

-- The absolute screen point where a tablet click or scroll at a scene
-- point acts, or nil when that point falls outside the visible frame.
function Overlay:mousePoint(view, x, y)
    local reach = self.frame:reach(view, self.settings.mapping == "canvas")
    local p = Frame.mousePoint(self:sceneMapping(view), view, reach, x, y)
    if not p then return nil end
    local full = self.screen:fullFrame()
    return { x = full.x + p.x, y = full.y + p.y }
end

-- Screen points per pixel of the tablet screen.
function Overlay:tabletScale()
    return self.frame:target().w / self.frame.tablet.w
end

function Overlay:setConnected(connected)
    self.dot:elementAttribute(1, "fillColor", connected and DOT_GREEN or DOT_GREY)
end

-- True when the windows are on screen: shown and not concealed for a capture.
function Overlay:isShown()
    return self.visible and not self.concealed
end

-- True when the close button has something to close: ink on the overlay or
-- the frame outline.
function Overlay:closeWanted()
    return self.hasInk or self:frameShown()
end

-- True while the frame outline and handles exist.
function Overlay:frameShown()
    return self.frameView ~= nil
end

-- Says whether the overlay holds any ink, which decides whether the close
-- button shows.
function Overlay:setHasInk(hasInk)
    if self.hasInk == hasInk then return end
    self.hasInk = hasInk
    self:refreshClose()
end

function Overlay:refreshClose()
    if self:isShown() and self:closeWanted() then
        self.closeButton:show()
        return
    end
    self.closeButton:hide()
end

-- Shows or hides every window to match isShown.
function Overlay:refresh()
    local shown = self:isShown()
    for _, w in ipairs(self.windows) do
        if shown then w:show() else w:hide() end
    end
    self:refreshClose()
    if not shown then self.cursor:hide() end
    if not self.frameView then return end
    if shown then self.frameView:show() else self.frameView:hide() end
end

function Overlay:show()
    self.visible = true
    self:refresh()
end

function Overlay:hide()
    self.visible = false
    self:refresh()
end

-- Hides every window so a screen capture shows only the apps below.
function Overlay:conceal()
    self.concealed = true
    self:refresh()
end

function Overlay:reveal()
    self.concealed = false
    self:refresh()
end

-- Shows or hides the frame outline and handles.
function Overlay:setFrameVisible(visible)
    if not visible then
        if self.frameView then self.frameView:delete() end
        self.frameView = nil
        self:refreshClose()
        return
    end
    if self.frameView then return end
    self.frameView = FrameView.new(self.topLevel)
    self:placeFrame()
    if self:isShown() then self.frameView:show() end
    self:refreshClose()
end

-- What is under an absolute screen point while the windows are on screen:
-- "close", "move", "resize" or nil.
function Overlay:hitAt(point)
    if not self:isShown() then return nil end
    if self:closeWanted() and self.closeButton:contains(point) then return "close" end
    if not self.frameView or self.frame:isWide() then return nil end
    return self.frameView:handleAt(point)
end

-- Places the close button in the top right corner of the frame, and the
-- frame outline and handles when they exist.
function Overlay:placeFrame()
    local rect = self.frame:absolute(self.screen)
    self.closeButton:place(rect.x + rect.w - CLOSE_BUTTON_SIZE - CLOSE_BUTTON_INSET, rect.y + CLOSE_BUTTON_INSET)
    if not self.frameView then return end
    self.frameView:place(rect, self.screen:fullFrame(), self.frame:isWide())
end

-- Captures the screen area the tablet maps onto and saves it as a PNG at
-- the tablet's scale: exactly the tablet's size in pixels for an upright
-- tablet. The snapshot rect is relative to the screen's own top left. Saving with scale on writes the image size as
-- pixels, so a Retina screen does not double it. Returns the path and the
-- image size, or nil and an error message.
function Overlay:capture()
    local image = self.screen:snapshot(self.frame:visibleRect())
    if not image then return nil, "screen capture failed" end
    local scaled = image:setSize(self.frame:captureSize(), true)
    if not scaled then return nil, "scaling the capture failed" end
    local path = hs.fs.temporaryDirectory() .. CAPTURE_FILE
    if not scaled:saveToFile(path, true, "PNG") then return nil, "saving " .. path .. " failed" end
    return path, scaled:size()
end

-- Lights up the captured area for a moment and fades it out, also while
-- the overlay is hidden, so a capture never goes unnoticed.
function Overlay:flashFrame()
    local rect = self.frame:absolute(self.screen)
    local flash = newWindow(rect, self.topLevel)
    flash:appendElements(
        { type = "rectangle", action = "fill", fillColor = FLASH_FILL },
        { type = "rectangle", action = "stroke", strokeColor = FLASH_EDGE, strokeWidth = FLASH_EDGE_WIDTH }
    )
    flash:show()
    hs.timer.doAfter(FLASH_SECONDS, function() flash:delete(FLASH_FADE_SECONDS) end)
end

function Overlay:delete()
    for _, w in ipairs(self.windows) do w:delete() end
    self.closeButton:delete()
    self.cursor:delete()
    if self.frameView then self.frameView:delete() end
    self.windows, self.layers = {}, {}
    self.background, self.ink, self.recent, self.live, self.dot, self.closeButton, self.frameView =
        nil, nil, nil, nil, nil, nil, nil
end

return Overlay
