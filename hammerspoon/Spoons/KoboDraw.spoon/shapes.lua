-- Shapes: turn one Excalidraw element into a list of hs.canvas element
-- tables. Coordinates stay in scene units; the canvas transformation maps
-- them to screen points, which also scales line widths and text sizes.

local Shapes = {}

-- Excalidraw stroke widths are 1, 2 or 4 scene units; doubling keeps them visible.
local WIDTH_BOOST = 2

-- A fixed frame in points. Without one hs.canvas parses its default frame,
-- written as percentages, on every redraw of every line.
local LINE_FRAME = { x = 0, y = 0, w = 1, h = 1 }

function Shapes.color(el, style)
    if style.colorOverride then return style.colorOverride end
    local opacity = (tonumber(el.opacity) or 100) / 100
    return { hex = el.strokeColor or "#1e1e1e", alpha = opacity }
end

function Shapes.width(el, style)
    return (tonumber(el.strokeWidth) or 2) * WIDTH_BOOST * style.strokeScale
end

function Shapes.line(points, color, width)
    return {
        type = "segments",
        action = "stroke",
        frame = LINE_FRAME,
        closed = false,
        coordinates = points,
        strokeColor = color,
        strokeWidth = width,
        strokeCapStyle = "round",
        strokeJoinStyle = "round",
    }
end

-- Points first to last of an element, which are relative to its x, y, as
-- absolute scene points. Without first and last it returns all of them. A
-- single point gets a second one right next to it, so it draws as a dot.
function Shapes.points(el, first, last)
    local all = el.points or {}
    first, last = math.max(first or 1, 1), math.min(last or #all, #all)
    local ox, oy = tonumber(el.x) or 0, tonumber(el.y) or 0
    local out, n = {}, 0
    for i = first, last do
        local p = all[i]
        n = n + 1
        out[n] = { x = ox + (p[1] or 0), y = oy + (p[2] or 0) }
    end
    if n == 1 then out[2] = { x = out[1].x + 0.01, y = out[1].y } end
    return out
end

-- Points first to last of a freedraw element as one line, all of them
-- without first and last. Parts that share their end points join without a
-- gap. Returns nil when the range holds no point.
function Shapes.stroke(el, first, last, style)
    local points = Shapes.points(el, first, last)
    if #points == 0 then return nil end
    return Shapes.line(points, Shapes.color(el, style), Shapes.width(el, style))
end

function Shapes.freedraw(el, style)
    return { Shapes.stroke(el, nil, nil, style) }
end

function Shapes.box(kind, el, style)
    return { {
        type = kind,
        action = "stroke",
        frame = { x = el.x or 0, y = el.y or 0, w = el.width or 0, h = el.height or 0 },
        strokeColor = Shapes.color(el, style),
        strokeWidth = Shapes.width(el, style),
    } }
end

-- The two short lines of an arrow head at to, for a line coming from from.
-- Returns nil when both points are the same.
function Shapes.arrowHead(from, to, width)
    local dx, dy = to.x - from.x, to.y - from.y
    local length = math.sqrt(dx * dx + dy * dy)
    if length == 0 then return nil end
    local ux, uy = dx / length, dy / length
    local size = math.max(12, width * 4)
    local cos, sin = math.cos(math.pi / 6), math.sin(math.pi / 6)
    local left = { x = to.x - size * (ux * cos - uy * sin), y = to.y - size * (uy * cos + ux * sin) }
    local right = { x = to.x - size * (ux * cos + uy * sin), y = to.y - size * (uy * cos - ux * sin) }
    return { left, { x = to.x, y = to.y }, right }
end

-- Draws a line, adding an arrow head at the last point when the element has one.
function Shapes.linear(el, style)
    local points = Shapes.points(el)
    if #points < 2 then return {} end
    local color, width = Shapes.color(el, style), Shapes.width(el, style)
    local shaft = Shapes.line(points, color, width)
    local wantsHead = el.type == "arrow" or type(el.endArrowhead) == "string"
    if not wantsHead then return { shaft } end
    local head = Shapes.arrowHead(points[#points - 1], points[#points], width)
    if not head then return { shaft } end
    return { shaft, Shapes.line(head, color, width) }
end

-- Where the text frame sits against the element's box for each alignment:
-- the share of the spare width that goes left of the text.
local ALIGN_SHARE = { left = 0, center = 0.5, right = 1 }

function Shapes.text(el, style)
    local text = tostring(el.text or el.originalText or "")
    local size = (tonumber(el.fontSize) or 20) * style.strokeScale
    local width = tonumber(el.width) or 0
    local w = math.max(width, size) * 1.5 + size
    local h = math.max(tonumber(el.height) or 0, size * 1.25) * 1.5
    local align = ALIGN_SHARE[el.textAlign] and el.textAlign or "left"
    local x = (tonumber(el.x) or 0) + (width - w) * ALIGN_SHARE[align]
    return { {
        type = "text",
        text = text,
        textSize = size,
        textColor = Shapes.color(el, style),
        textAlignment = align,
        frame = { x = x, y = el.y or 0, w = w, h = h },
    } }
end

-- The four sides of a diamond inside the element's box as one closed line.
function Shapes.diamond(el, style)
    local x, y = tonumber(el.x) or 0, tonumber(el.y) or 0
    local w, h = tonumber(el.width) or 0, tonumber(el.height) or 0
    local cx, cy = x + w / 2, y + h / 2
    local corners = { { x = cx, y = y }, { x = x + w, y = cy }, { x = cx, y = y + h }, { x = x, y = cy }, { x = cx, y = y } }
    return { Shapes.line(corners, Shapes.color(el, style), Shapes.width(el, style)) }
end

Shapes.byType = {
    freedraw = Shapes.freedraw,
    line = Shapes.linear,
    arrow = Shapes.linear,
    rectangle = function(el, style) return Shapes.box("rectangle", el, style) end,
    ellipse = function(el, style) return Shapes.box("oval", el, style) end,
    diamond = Shapes.diamond,
    text = Shapes.text,
}

-- The canvas elements that draw el. Deleted elements and unknown types give none.
function Shapes.render(el, style)
    if el.isDeleted == true then return {} end
    local fn = Shapes.byType[el.type]
    if not fn then return {} end
    return fn(el, style)
end

return Shapes
