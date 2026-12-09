-- Note: the elements of the note being shown, in drawing order.

local import = ...
local Util = import("util")

local Note = {}
Note.__index = Note

function Note.new()
    return setmetatable({ id = nil, name = nil, view = { x = 0, y = 0, scale = 1 }, order = {}, byId = {}, live = {} }, Note)
end

function Note:clear()
    self.order = {}
    self.byId = {}
    self.live = {}
end

-- Marks a stroke as still being drawn, or finished when isLive is false.
function Note:setLive(id, isLive)
    if self.byId[id] == nil then return false end
    self.live[id] = isLive or nil
    return true
end

-- Loads a full Excalidraw document with its kobodraw block. When the
-- document is a newer copy of the shown note that keeps every element in the
-- same order, it returns what differs: changed, the ids whose content
-- differs, and added, the new ids at the end. Otherwise it returns nil and
-- everything has to be drawn again. Strokes still being drawn keep the
-- points that arrived live.
function Note:load(doc)
    local meta = type(doc.kobodraw) == "table" and doc.kobodraw or {}
    local appState = type(doc.appState) == "table" and doc.appState or {}
    local before = { id = self.id, order = self.order, byId = self.byId, live = self.live }
    self:clear()
    self.id = meta.id
    self.name = appState.name
    self:setView(appState.scrollX, appState.scrollY, appState.zoom)
    for _, el in ipairs(doc.elements or {}) do
        self:put(el)
    end
    if before.id == nil or before.id ~= self.id then return nil end
    for id in pairs(before.live) do
        if self.byId[id] then
            self.byId[id] = before.byId[id]
        else
            self:put(before.byId[id])
        end
        self.live[id] = true
    end
    return self:differences(before)
end

-- What differs from an earlier state of the same note, or nil when an
-- element was removed or the order changed.
function Note:differences(before)
    for i, id in ipairs(before.order) do
        if self.order[i] ~= id then return nil end
    end
    local changes = { changed = {}, added = {} }
    for i, id in ipairs(self.order) do
        if i > #before.order then
            table.insert(changes.added, id)
        elseif not self.live[id] and not Note.sameLook(before.byId[id], self.byId[id]) then
            table.insert(changes.changed, id)
        end
    end
    return changes
end

local LOOK_FIELDS = {
    "type", "x", "y", "width", "height", "angle", "strokeColor", "strokeWidth", "opacity",
    "text", "fontSize", "textAlign", "endArrowhead", "isDeleted",
}

-- True when two copies of an element draw the same: the fields the overlay
-- uses match, and so do the point count and the last point.
function Note.sameLook(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for _, key in ipairs(LOOK_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    local pa, pb = a.points or {}, b.points or {}
    if #pa ~= #pb then return false end
    if #pa == 0 then return true end
    local la, lb = pa[#pa], pb[#pb]
    return la[1] == lb[1] and la[2] == lb[2]
end

-- Stores the tablet view from Excalidraw terms: the scene point at the
-- tablet's top left is (-scrollX, -scrollY). zoom is a number or { value = n }.
function Note:setView(scrollX, scrollY, zoom)
    if type(zoom) == "table" then zoom = zoom.value end
    local scale = tonumber(zoom) or 1
    if scale <= 0 then scale = 1 end
    self.view = { x = -(tonumber(scrollX) or 0), y = -(tonumber(scrollY) or 0), scale = scale }
end

-- Stores an element. Returns true when the id is new.
function Note:put(el)
    if type(el) ~= "table" or el.id == nil then return false end
    local isNew = self.byId[el.id] == nil
    self.byId[el.id] = el
    if isNew then table.insert(self.order, el.id) end
    return isNew
end

-- Appends points (relative to the element's x, y) and their pressures.
-- Returns false when the element is not known.
function Note:appendPoints(id, points, pressures)
    local el = self.byId[id]
    if not el or type(points) ~= "table" then return false end
    el.points = el.points or {}
    Util.append(el.points, points)
    if type(pressures) ~= "table" then return true end
    el.pressures = el.pressures or {}
    Util.append(el.pressures, pressures)
    return true
end

-- Removes the elements with the given ids. Returns true when any was known.
function Note:remove(ids)
    local doomed = {}
    for _, id in ipairs(ids or {}) do
        if self.byId[id] then doomed[id] = true end
        self.byId[id] = nil
        self.live[id] = nil
    end
    if next(doomed) == nil then return false end
    local kept = {}
    for _, id in ipairs(self.order) do
        if not doomed[id] then table.insert(kept, id) end
    end
    self.order = kept
    return true
end

-- Accepts events for the shown note, or adopts the note id when none is shown yet.
function Note:accepts(noteId)
    if self.id == nil then self.id = noteId end
    return noteId == nil or noteId == self.id
end

return Note
