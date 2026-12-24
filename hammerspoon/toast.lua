-- Small card at the top of the screen for short messages. The first line of a
-- message is the title, the other lines are smaller and lighter below it.

local DEFAULT_SECONDS = 2
local FADE_SECONDS = 0.18
local RADIUS = 14
local PADDING = { x = 20, y = 13 }
local TITLE_GAP = 4
local MAX_TEXT_WIDTH = 520
local SCREEN_TOP = 16
local STACK_GAP = 10
-- Room around the card for its shadow.
local MARGIN = 40

local TITLE_FONT = { name = ".AppleSystemUIFontDemi", size = 15 }
local DETAIL_FONT = { name = ".AppleSystemUIFont", size = 13 }

local THEMES = {
	light = {
		top = { hex = "#fcfcfd", alpha = 0.985 },
		bottom = { hex = "#f5f5f7", alpha = 0.985 },
		edge = { white = 0, alpha = 0.13 },
		title = { hex = "#1b1b1f" },
		detail = { hex = "#6b6b73" },
		shadow = { white = 0, alpha = 0.28 },
	},
	dark = {
		top = { hex = "#26262a", alpha = 0.985 },
		bottom = { hex = "#1d1d20", alpha = 0.985 },
		edge = { white = 1, alpha = 0.13 },
		title = { hex = "#f2f2f5" },
		detail = { hex = "#a2a2ab" },
		shadow = { white = 0, alpha = 0.5 },
	},
}

local Toast = {
	-- Toasts on screen, oldest first.
	visible = {},
}
Toast.__index = Toast

local function currentTheme()
	return hs.host.interfaceStyle() == "Dark" and THEMES.dark or THEMES.light
end

local function measure(text, font)
	local size = hs.drawing.getTextDrawingSize(text, { font = font.name, size = font.size })
	return { w = math.ceil(size.w), h = math.ceil(size.h) }
end

-- Breaks lines between words so they fit in MAX_TEXT_WIDTH. A single word that is
-- wider stays whole.
local function wrap(text, font)
	local lines = {}
	for paragraph in (text .. "\n"):gmatch("(.-)\n") do
		local line = ""
		for word in paragraph:gmatch("%S+") do
			local longer = line == "" and word or line .. " " .. word
			if line ~= "" and measure(longer, font).w > MAX_TEXT_WIDTH then
				table.insert(lines, line)
				longer = word
			end
			line = longer
		end
		table.insert(lines, line)
	end
	return table.concat(lines, "\n")
end

local function textBlock(text, font, color)
	local wrapped = wrap(text, font)
	return { text = wrapped, font = font, color = color, size = measure(wrapped, font) }
end

local function textBlocks(message, theme)
	local title, detail = message:match("^%s*([^\n]*)\n?(.-)%s*$")
	local blocks = { textBlock(title, TITLE_FONT, theme.title) }
	if detail ~= "" then
		table.insert(blocks, textBlock(detail, DETAIL_FONT, theme.detail))
	end
	return blocks
end

function Toast.new(message)
	local theme = currentTheme()
	local blocks = textBlocks(message, theme)
	local width, height = 0, (#blocks - 1) * TITLE_GAP
	for _, block in ipairs(blocks) do
		width = math.max(width, block.size.w)
		height = height + block.size.h
	end
	return setmetatable({
		theme = theme,
		blocks = blocks,
		textWidth = width,
		size = { w = width + 2 * PADDING.x, h = height + 2 * PADDING.y },
		bottom = 0,
		canvas = nil,
		timer = nil,
	}, Toast)
end

function Toast:elements()
	local card = { x = MARGIN, y = MARGIN, w = self.size.w, h = self.size.h }
	local radii = { xRadius = RADIUS, yRadius = RADIUS }
	local elements = {
		{
			type = "rectangle",
			action = "fill",
			frame = card,
			roundedRectRadii = radii,
			fillColor = self.theme.bottom,
			withShadow = true,
			shadow = { blurRadius = 24, color = self.theme.shadow, offset = { w = 0, h = 8 } },
		},
		{
			type = "rectangle",
			action = "strokeAndFill",
			frame = card,
			roundedRectRadii = radii,
			fillGradient = "linear",
			fillGradientAngle = 90,
			fillGradientColors = { self.theme.top, self.theme.bottom },
			strokeColor = self.theme.edge,
			strokeWidth = 1,
		},
	}
	local y = MARGIN + PADDING.y
	for _, block in ipairs(self.blocks) do
		table.insert(elements, {
			type = "text",
			text = block.text,
			textFont = block.font.name,
			textSize = block.font.size,
			textColor = block.color,
			textAlignment = "center",
			frame = { x = MARGIN + PADDING.x, y = y, w = self.textWidth, h = block.size.h },
		})
		y = y + block.size.h + TITLE_GAP
	end
	return elements
end

function Toast:show(seconds)
	local screen = hs.screen.mainScreen():frame()
	local last = Toast.visible[#Toast.visible]
	local top = last and last.bottom + STACK_GAP or screen.y + SCREEN_TOP
	self.bottom = top + self.size.h
	self.canvas = hs.canvas.new({
		x = math.floor(screen.x + (screen.w - self.size.w) / 2) - MARGIN,
		y = top - MARGIN,
		w = self.size.w + 2 * MARGIN,
		h = self.size.h + 2 * MARGIN,
	})
	self.canvas:appendElements(self:elements())
	self.canvas:level(hs.canvas.windowLevels.screenSaver)
	self.canvas:behaviorAsLabels({ "canJoinAllSpaces", "fullScreenAuxiliary", "transient" })
	self.canvas:show(FADE_SECONDS)
	table.insert(Toast.visible, self)
	self.timer = hs.timer.doAfter(seconds, function()
		self:close()
	end)
end

function Toast:close()
	for i, toast in ipairs(Toast.visible) do
		if toast == self then
			table.remove(Toast.visible, i)
			break
		end
	end
	self.canvas:delete(FADE_SECONDS)
end

-- Every message in the config and in the Spoons is shown with this function.
function hs.alert.show(message, seconds)
	Toast.new(tostring(message)):show(seconds or DEFAULT_SECONDS)
end

return Toast
