-- Renderer: copies the note into three canvases. hs.canvas redraws every
-- element of a canvas whenever one of them changes. A redraw costs about a
-- millisecond plus time for every element and every point on that canvas,
-- so elements are split by age:
--   live    strokes being drawn, one line each. Every redraw replaces the
--           points of that line. Once a line holds LIVE_POINTS_LIMIT
--           points it moves to the recent canvas and the live line starts
--           again at its last point, so a long stroke never makes a redraw
--           slower.
--   recent  elements finished since the last settle. It is redrawn when a
--           stroke ends or a part of a long stroke moves here.
--   ink     settled elements. It is only redrawn when elements settle,
--           change or are removed, never while the pen moves.
-- Recent elements settle into the ink canvas in one batch once no stroke has
-- started for SETTLE_SECONDS, or when their weight reaches a limit. The
-- weight of an element is its point count plus ELEMENT_WEIGHT, which is
-- about what the element itself costs on a redraw, counted in points. The
-- recent canvas is redrawn at every stroke end and the ink canvas at every
-- settle, so the limit grows with the square root of the ink weight: a
-- large note settles less often.
-- Changes are collected and written by a short timer, so a burst of
-- messages costs one canvas update.

local import = ...
local Shapes = import("shapes")
local Util = import("util")

local REDRAW_SECONDS = 0.03
local SETTLE_SECONDS = 1.0
local RECENT_WEIGHT_MIN = 700
local RECENT_WEIGHT_FACTOR = 14
local ELEMENT_WEIGHT = 25
local LIVE_POINTS_LIMIT = 100

local Renderer = {}
Renderer.__index = Renderer

local function clear(canvas)
    while canvas:elementCount() > 0 do canvas:removeElement() end
end

-- Empties canvas and draws elements on it.
local function redraw(canvas, elements)
    clear(canvas)
    if #elements > 0 then canvas:appendElements(elements) end
end

function Renderer.new(overlay, note, settings)
    local self = setmetatable({
        overlay = overlay, note = note,
        style = {
            strokeScale = settings.strokeScale,
            colorOverride = settings.colorOverride and Util.toColor(settings.colorOverride) or nil,
        },
        -- everything has to be drawn again
        stale = true,
        -- the canvas transformation has to be set again
        viewDirty = true,
        timer = nil,
    }, Renderer)
    self:reset()
    self.settleTimer = hs.timer.delayed.new(SETTLE_SECONDS, function() self:settle() end)
    return self
end

-- Forgets where every element is drawn.
function Renderer:reset()
    -- canvas of each id that is not settled: "live" or "recent"
    self.layer = {}
    -- ink canvas: canvas element count per settled id, settled ids to draw
    -- again, and the weight of all settled elements
    self.ink = { pieces = {}, dirty = {}, weight = 0 }
    -- recent canvas: its ids in order, their weight, and what still has to
    -- be appended: { id = id, from = n } draws the element from point n, or
    -- whole without from
    self.recent = { order = {}, weight = 0, pending = {}, stale = false }
    -- live canvas: its ids in order, one canvas element each; per id the
    -- point count already drawn and the last point moved to the recent canvas
    self.live = { order = {}, drawn = {}, frozen = {}, stale = false }
end

-- Asks for a redraw soon. While the overlay is hidden nothing is drawn;
-- everything is marked to be drawn again once it is shown.
function Renderer:schedule()
    if self.timer then return end
    if not self.overlay.visible then
        self.stale = true
        return
    end
    self.timer = hs.timer.doAfter(REDRAW_SECONDS, function() self:flush() end)
end

-- Draws what was left out while the overlay was hidden.
function Renderer:resume()
    if self.stale or self.viewDirty then self:schedule() end
end

function Renderer:markAll()
    self.stale = true
    self:schedule()
end

function Renderer:markView()
    self.viewDirty = true
    self:schedule()
end

-- A new element: a stroke still being drawn goes to the live canvas,
-- anything else to the recent canvas.
function Renderer:add(id)
    if self.layer[id] then
        self:markElement(id)
        return
    end
    if self.note.live[id] then
        self.layer[id] = "live"
        self.live.drawn[id] = 0
        table.insert(self.live.order, id)
        self.settleTimer:stop()
    else
        self:toRecent(id, nil)
    end
    self:schedule()
end

-- Puts an element on the recent canvas, whole or from point from.
function Renderer:toRecent(id, from)
    local recent = self.recent
    self.layer[id] = "recent"
    table.insert(recent.order, id)
    table.insert(recent.pending, { id = id, from = from })
    recent.weight = recent.weight + self:weight(id)
    self.settleTimer:start()
end

function Renderer:weight(id)
    local el = self.note.byId[id]
    return ELEMENT_WEIGHT + (el and el.points and #el.points or 0)
end

-- An element whose content changed.
function Renderer:markElement(id)
    local layer = self.layer[id]
    if layer == "live" then
        self.live.stale = true
        if self.live.frozen[id] then self.recent.stale = true end
    elseif layer == "recent" then
        self.recent.stale = true
    else
        self.ink.dirty[id] = true
    end
    self:schedule()
end

-- New points for a stroke.
function Renderer:markPoints(id)
    if self.layer[id] == "live" then
        self:schedule()
        return
    end
    self:markElement(id)
end

-- A finished stroke moves from the live canvas to the recent canvas, where
-- it joins the parts of it that are there already.
function Renderer:markFinished(id)
    if self.layer[id] ~= "live" then
        self:markElement(id)
        return
    end
    local live = self.live
    for i, other in ipairs(live.order) do
        if other == id then
            table.remove(live.order, i)
            break
        end
    end
    local from = live.frozen[id]
    live.drawn[id], live.frozen[id] = nil, nil
    live.stale = true
    self:toRecent(id, from)
    self:schedule()
end

-- Moves every recent element to the ink canvas.
function Renderer:settle()
    if #self.recent.order == 0 then return end
    for _, id in ipairs(self.recent.order) do
        self.layer[id] = nil
        if self.note.byId[id] then self.ink.dirty[id] = true end
    end
    self.ink.weight = self.ink.weight + self.recent.weight
    self.recent.order, self.recent.weight = {}, 0
    self.recent.stale = true
    self:schedule()
end

-- The weight at which the recent elements settle.
function Renderer:recentLimit()
    return math.max(RECENT_WEIGHT_MIN, RECENT_WEIGHT_FACTOR * math.sqrt(self.ink.weight))
end

function Renderer:flush()
    self.timer = nil
    if not self.overlay.ink then return end
    if not self.overlay.visible then
        self.stale = true
        return
    end
    if self.viewDirty then
        self.overlay:applyView(self.note.view)
        self.viewDirty = false
    end
    if self.stale then
        self:rebuildAll()
        return
    end
    if not self:patchInk() then self:rebuildInk() end
    self.ink.dirty = {}
    if self.recent.stale then self:rebuildRecent() else self:appendRecent() end
    if self.live.stale then self:rebuildLive() else self:updateLive() end
    if self.recent.weight >= self:recentLimit() then self:settle() end
end

-- Draws everything again: strokes being drawn on the live canvas, all
-- other elements on the ink canvas.
function Renderer:rebuildAll()
    self:reset()
    for _, id in ipairs(self.note.order) do
        if self.note.live[id] then
            self.layer[id] = "live"
            table.insert(self.live.order, id)
        end
    end
    self:rebuildInk()
    self:rebuildRecent()
    self:rebuildLive()
    self.stale = false
end

------------------------------------------------------------------------------
-- Ink canvas
------------------------------------------------------------------------------

function Renderer:rebuildInk()
    local all = {}
    self.ink.pieces, self.ink.weight = {}, 0
    for _, id in ipairs(self.note.order) do
        if not self.layer[id] then
            local list = Shapes.render(self.note.byId[id], self.style)
            self.ink.pieces[id] = #list
            self.ink.weight = self.ink.weight + self:weight(id)
            Util.append(all, list)
        end
    end
    redraw(self.overlay.ink, all)
end

-- Writes only the changed settled elements. Returns false when the ink
-- canvas has to be drawn again.
function Renderer:patchInk()
    local ink = self.ink
    if next(ink.dirty) == nil then return true end
    local canvas = self.overlay.ink
    local index = 1
    for _, id in ipairs(self.note.order) do
        local known = ink.pieces[id]
        if ink.dirty[id] and not self.layer[id] then
            local list = Shapes.render(self.note.byId[id], self.style)
            if not Renderer.writePieces(canvas, index, known, list) then return false end
            ink.pieces[id] = #list
            known = #list
        end
        index = index + (known or 0)
    end
    return true
end

-- Writes the canvas elements of one note element at index. known is how
-- many it has there now, nil for a new one, which can only go at the end.
-- Returns false when they do not fit in place.
function Renderer.writePieces(canvas, index, known, list)
    if known == nil then
        if index ~= canvas:elementCount() + 1 then return false end
        if #list > 0 then canvas:appendElements(list) end
        return true
    end
    if known ~= #list then return false end
    for i, piece in ipairs(list) do canvas:assignElement(piece, index + i - 1) end
    return true
end

------------------------------------------------------------------------------
-- Recent canvas
------------------------------------------------------------------------------

function Renderer:appendRecent()
    local recent = self.recent
    if #recent.pending == 0 then return end
    local out = {}
    for _, item in ipairs(recent.pending) do
        local el = self.note.byId[item.id]
        local pieces = {}
        if el and item.from then
            pieces = { Shapes.stroke(el, item.from, nil, self.style) }
        elseif el then
            pieces = Shapes.render(el, self.style)
        end
        Util.append(out, pieces)
    end
    recent.pending = {}
    if #out > 0 then self.overlay.recent:appendElements(out) end
end

-- Draws every recent element whole, plus the parts of strokes being drawn
-- that were moved here.
function Renderer:rebuildRecent()
    local recent, live = self.recent, self.live
    local out, kept = {}, {}
    for _, id in ipairs(recent.order) do
        local el = self.note.byId[id]
        if el then
            table.insert(kept, id)
            Util.append(out, Shapes.render(el, self.style))
        end
    end
    for _, id in ipairs(live.order) do
        local el = self.note.byId[id]
        local part = el and live.frozen[id] and Shapes.stroke(el, 1, live.frozen[id], self.style)
        if part then table.insert(out, part) end
    end
    redraw(self.overlay.recent, out)
    recent.order, recent.pending, recent.stale = kept, {}, false
end

------------------------------------------------------------------------------
-- Live canvas
------------------------------------------------------------------------------

-- The line of a stroke being drawn: its points after the part on the recent
-- canvas, starting at the last point of that part so the two join.
function Renderer:liveLine(id, el)
    return Shapes.stroke(el, self.live.frozen[id] or 1, nil, self.style)
end

-- Draws the points that arrived for every stroke being drawn.
function Renderer:updateLive()
    local live, canvas = self.live, self.overlay.live
    for i, id in ipairs(live.order) do
        local el = self.note.byId[id]
        local count = el and #(el.points or {}) or 0
        if count > live.drawn[id] then
            if i > canvas:elementCount() + 1 then
                self:rebuildLive()
                return
            end
            self:freezeLong(id, el, count)
            local line = self:liveLine(id, el)
            if i > canvas:elementCount() then
                canvas:appendElements(line)
            else
                canvas:elementAttribute(i, "coordinates", line.coordinates)
            end
            live.drawn[id] = count
        end
    end
end

-- Moves the live line of a stroke to the recent canvas when it has grown
-- to LIVE_POINTS_LIMIT points.
function Renderer:freezeLong(id, el, count)
    local live = self.live
    if count - (live.frozen[id] or 1) < LIVE_POINTS_LIMIT then return end
    self.overlay.recent:appendElements(self:liveLine(id, el))
    live.frozen[id] = count
end

-- Draws every stroke being drawn again, one line each. A stroke without
-- points or without its element leaves the live canvas.
function Renderer:rebuildLive()
    local live = self.live
    local out, kept = {}, {}
    for _, id in ipairs(live.order) do
        local el = self.note.byId[id]
        local line = el and self:liveLine(id, el)
        if line then
            table.insert(kept, id)
            table.insert(out, line)
            live.drawn[id] = #el.points
        else
            self.layer[id], live.drawn[id], live.frozen[id] = nil, nil, nil
        end
    end
    redraw(self.overlay.live, out)
    live.order, live.stale = kept, false
end

function Renderer:stop()
    if self.timer then self.timer:stop() end
    self.timer = nil
    self.settleTimer:stop()
end

return Renderer
