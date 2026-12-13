-- Frame: the rectangle on the overlay screen that the tablet screen maps
-- onto. rect is in points relative to the top left of the screen's full
-- frame and always has the upright tablet's aspect ratio. bounds is the
-- screen size the rect was last fitted to, so the rect can follow a screen
-- that changes size. The rect and screen id are saved with hs.settings.
-- tablet is the tablet's screen size as it is turned now. While the tablet
-- lies on its side the rect is left alone and the tablet maps onto the
-- whole screen instead.

local Frame = {}
Frame.__index = Frame

-- The upright tablet screen in pixels.
Frame.TABLET = { w = 1264, h = 1680 }

local TABLET = Frame.TABLET
local TABLET_RATIO = TABLET.w / TABLET.h
local SETTINGS_KEY = "kobodraw.frame"
local MIN_WIDTH = 200
-- A new frame takes this share of the largest tablet shaped rectangle, so
-- it has room to move in every direction.
local DEFAULT_SHARE = 0.75

local function screenBounds(screen)
    local f = screen:fullFrame()
    return { w = f.w, h = f.h }
end

-- The largest tablet shaped rectangle centred in bounds.
function Frame.fitRect(bounds)
    local scale = math.min(bounds.w / TABLET.w, bounds.h / TABLET.h)
    local w, h = TABLET.w * scale, TABLET.h * scale
    return { x = (bounds.w - w) / 2, y = (bounds.h - h) / 2, w = w, h = h }
end

-- The rectangle a new frame starts with: a share of the fit rectangle,
-- centred.
function Frame.defaultRect(bounds)
    local fit = Frame.fitRect(bounds)
    local w, h = fit.w * DEFAULT_SHARE, fit.h * DEFAULT_SHARE
    return { x = (bounds.w - w) / 2, y = (bounds.h - h) / 2, w = w, h = h }
end

function Frame.new(screen)
    local bounds = screenBounds(screen)
    return setmetatable({ screenId = screen:id(), rect = Frame.defaultRect(bounds), bounds = bounds,
        tablet = { w = TABLET.w, h = TABLET.h } }, Frame)
end

-- Stores the tablet's screen size. Returns true when it changed.
function Frame:setTablet(w, h)
    w, h = tonumber(w), tonumber(h)
    if not w or not h or w <= 0 or h <= 0 then return false end
    if w == self.tablet.w and h == self.tablet.h then return false end
    self.tablet = { w = w, h = h }
    return true
end

-- True while the tablet lies on its side.
function Frame:isWide()
    return self.tablet.w > self.tablet.h
end

-- The rectangle the tablet screen maps onto: rect while the tablet is
-- upright. On its side, the smallest tablet shaped rectangle that covers
-- the whole screen from the top left corner, so every screen point can be
-- reached; the part of the tablet past the right or bottom edge maps off
-- screen.
function Frame:target()
    if not self:isWide() then return self.rect end
    local t, b = self.tablet, self.bounds
    local scale = math.max(b.w / t.w, b.h / t.h)
    return { x = 0, y = 0, w = t.w * scale, h = t.h * scale }
end

-- The part of the target that lies on the screen.
function Frame:visibleRect()
    local r, b = self:target(), self.bounds
    return { x = r.x, y = r.y, w = math.min(r.w, b.w - r.x), h = math.min(r.h, b.h - r.y) }
end

-- Where a tablet point may click or scroll on the Mac, in points from the
-- screen's top left: the visible part of the target. With the "canvas"
-- mapping (canvas true) it is the area the tablet view covers from the
-- screen's top left, cut to the screen.
function Frame:reach(view, canvas)
    if not canvas then return self:visibleRect() end
    local w, h = self.tablet.w / view.scale, self.tablet.h / view.scale
    return { x = 0, y = 0, w = math.min(w, self.bounds.w), h = math.min(h, self.bounds.h) }
end

-- True when x, y lies inside rect. Points on the right or bottom edge are
-- outside, and so is a point that is not a number.
function Frame.inside(rect, x, y)
    return x >= rect.x and y >= rect.y and x < rect.x + rect.w and y < rect.y + rect.h
end

-- The point, in points from the screen's top left, where a scene point
-- x, y of the tablet view lands with mapping m (see Frame:mapping), or nil
-- when it falls outside reach. A tablet click or scroll outside reach is
-- dropped, not moved to the edge.
function Frame.mousePoint(m, view, reach, x, y)
    local px, py = m.ox + (x - view.x) * m.scale, m.oy + (y - view.y) * m.scale
    if not Frame.inside(reach, px, py) then return nil end
    return { x = px, y = py }
end

local function isSize(size)
    return type(size) == "table" and type(size.w) == "number" and type(size.h) == "number" and size.w > 0 and size.h > 0
end

local function isRect(rect)
    return isSize(rect) and type(rect.x) == "number" and type(rect.y) == "number"
end

-- The saved frame for this screen, or a new default frame.
function Frame.restore(screen)
    local frame = Frame.new(screen)
    local saved = hs.settings.get(SETTINGS_KEY)
    if type(saved) ~= "table" or saved.screenId ~= screen:id() or not isRect(saved.rect) then return frame end
    frame.rect = { x = saved.rect.x, y = saved.rect.y, w = saved.rect.w, h = saved.rect.h }
    if isSize(saved.bounds) then frame.bounds = { w = saved.bounds.w, h = saved.bounds.h } end
    frame:follow(screen)
    return frame
end

-- The screen a saved frame belongs to, when that screen exists.
function Frame.savedScreen()
    local saved = hs.settings.get(SETTINGS_KEY)
    if type(saved) ~= "table" or type(saved.screenId) ~= "number" then return nil end
    return hs.screen.find(saved.screenId)
end

function Frame:save()
    hs.settings.set(SETTINGS_KEY, { screenId = self.screenId, rect = self.rect, bounds = self.bounds })
end

-- Keeps the aspect ratio, a minimum width and the whole rect inside bounds.
function Frame.clamp(rect, bounds)
    local maxW = math.min(bounds.w, bounds.h * TABLET_RATIO)
    local w = math.min(math.max(rect.w, MIN_WIDTH), maxW)
    local h = w / TABLET_RATIO
    local x = math.min(math.max(rect.x, 0), bounds.w - w)
    local y = math.min(math.max(rect.y, 0), bounds.h - h)
    return { x = x, y = y, w = w, h = h }
end

-- Moves the rect to a screen, scaled by how much the screen size changed.
function Frame:follow(screen)
    local bounds = screenBounds(screen)
    local sx, sy = bounds.w / self.bounds.w, bounds.h / self.bounds.h
    local r = self.rect
    local w = r.w * math.min(sx, sy)
    local h = w / TABLET_RATIO
    local cx, cy = (r.x + r.w / 2) * sx, (r.y + r.h / 2) * sy
    self.rect = Frame.clamp({ x = cx - w / 2, y = cy - h / 2, w = w, h = h }, bounds)
    self.bounds = bounds
    self.screenId = screen:id()
end

-- Puts the rect back to the default for a screen.
function Frame:reset(screen)
    self.bounds = screenBounds(screen)
    self.rect = Frame.defaultRect(self.bounds)
    self.screenId = screen:id()
end

-- Moves the rect by dx, dy from start, the rect it had when a drag began.
function Frame:moveFrom(start, dx, dy)
    self.rect = Frame.clamp({ x = start.x + dx, y = start.y + dy, w = start.w, h = start.h }, self.bounds)
end

-- Grows or shrinks the rect from its top left corner by a drag of dx, dy
-- from start, the rect it had when the drag began. The larger of the two
-- changes wins, so a diagonal drag feels natural.
function Frame:resizeFrom(start, dx, dy)
    local w = math.max(start.w + dx, (start.h + dy) * TABLET_RATIO)
    w = math.min(w, self.bounds.w - start.x, (self.bounds.h - start.y) * TABLET_RATIO)
    self.rect = Frame.clamp({ x = start.x, y = start.y, w = w, h = w / TABLET_RATIO }, self.bounds)
end

-- The visible rect in absolute screen coordinates.
function Frame:absolute(screen)
    local f, r = screen:fullFrame(), self:visibleRect()
    return { x = f.x + r.x, y = f.y + r.y, w = r.w, h = r.h }
end

-- The size in pixels of the Mac screen picture: the whole screen fitted
-- into the tablet screen lying on its side, however the tablet is turned
-- now, so upright and sideways send the same picture. Sideways that is the
-- tablet's own scale, so the picture lines up with the mapping.
function Frame:captureSize()
    local t, b = self.tablet, self.bounds
    local scale = math.min(math.max(t.w, t.h) / b.w, math.min(t.w, t.h) / b.h)
    return { w = math.floor(b.w * scale + 0.5), h = math.floor(b.h * scale + 0.5) }
end

-- Scale and offset that map the tablet view onto the target: a scene point
-- (sx, sy) lands at (ox + (sx - view.x) * scale, oy + (sy - view.y) * scale)
-- in points from the screen's top left.
function Frame:mapping(view)
    local r = self:target()
    return { scale = r.w / (self.tablet.w / view.scale), ox = r.x, oy = r.y }
end

return Frame
