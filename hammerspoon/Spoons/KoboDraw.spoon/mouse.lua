-- Mouse: clicks and scrolls on the Mac for the tablet's pen. Clicks that
-- follow each other quickly at the same spot count up, so two taps make a
-- double click.

local Mouse = {}
Mouse.__index = Mouse

-- Clicks further apart than this many points start a new count.
local SAME_SPOT = 8

function Mouse.new()
    return setmetatable({ last = nil }, Mouse)
end

-- The number of this click in a run of quick clicks at one spot.
function Mouse:clickCount(point, now)
    local last = self.last
    if not last or now - last.time > hs.eventtap.doubleClickInterval() then return 1 end
    if math.abs(point.x - last.point.x) > SAME_SPOT or math.abs(point.y - last.point.y) > SAME_SPOT then return 1 end
    return last.count + 1
end

-- The press and release events of a left click at an absolute screen point.
function Mouse:clickEvents(point, count)
    local event = hs.eventtap.event
    local events = {}
    for i, kind in ipairs({ event.types.leftMouseDown, event.types.leftMouseUp }) do
        events[i] = event.newMouseEvent(kind, point):setProperty(event.properties.mouseEventClickState, count)
    end
    return events
end

-- Left clicks at an absolute screen point.
function Mouse:click(point)
    local now = hs.timer.secondsSinceEpoch()
    local count = self:clickCount(point, now)
    self.last = { time = now, point = point, count = count }
    for _, e in ipairs(self:clickEvents(point, count)) do e:post() end
end

-- Puts the pointer at an absolute screen point and scrolls what is under
-- it by dx, dy points. The content moves the way the pen moved.
function Mouse:scroll(point, dx, dy)
    hs.mouse.absolutePosition(point)
    hs.eventtap.event.newScrollEvent({ math.floor(dx + 0.5), math.floor(dy + 0.5) }, {}, "pixel"):post()
end

return Mouse
