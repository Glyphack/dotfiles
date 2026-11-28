local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Math = require("optmath")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socket = require("socket")
local socketutil = require("socketutil")
local verbs = require("dutch_verbs")

local BLACK = Blitbuffer.Color8(0)
local GRAY = Blitbuffer.Color8(90)
local LIGHT_GRAY = Blitbuffer.Color8(170)

local BLOCK_TIMEOUT_SECONDS = 5
local TOTAL_TIMEOUT_SECONDS = 15

-- id is the number at the end of the address of the place's Buienradar weather page.
local HOME = { name = "Amsterdam", id = 2759794, lat = 52.37, lon = 4.89 }
local RAIN_STEP_SECONDS = 5 * 60
local RAIN_AHEAD_SECONDS = 2 * 60 * 60
-- Buienradar gives times in local time in this format, so they compare as text with os.date.
local TIME_FORMAT = "%Y-%m-%dT%H:%M:%S"

local function getJson(url)
    local chunks = {}
    socketutil:set_timeout(BLOCK_TIMEOUT_SECONDS, TOTAL_TIMEOUT_SECONDS)
    local code, _, status = socket.skip(1, https.request{
        url = url,
        sink = ltn12.sink.table(chunks),
    })
    socketutil:reset_timeout()
    if code ~= 200 then
        error(string.format("%s answered with %s", url, tostring(status or code)), 0)
    end
    local data, decode_error = rapidjson.decode(table.concat(chunks))
    if not data then
        error(string.format("%s sent bad JSON: %s", url, tostring(decode_error)), 0)
    end
    return data
end

--- Gets the temperature in the coming hour and the rain in the next two hours,
--- from the same addresses the Buienradar website uses.
--- Rain levels go from 0 for dry to 100 for the heaviest rain, and bands are the
--- levels Buienradar calls light, moderate and heavy.
local function fetchWeather(place, now)
    local rain = getJson(string.format(
        "https://graphdata.buienradar.nl/3.0/forecast/geo/RainHistoryForecast?lat=%.2f&lon=%.2f", place.lat, place.lon))
    local forecast = getJson(string.format("https://forecast.buienradar.nl/2.0/forecast/%d", place.id))

    local weather = { rain = {}, bands = {} }
    for _, border in ipairs(rain.borders) do
        table.insert(weather.bands, border.percentageValue)
    end
    local from, to = os.date(TIME_FORMAT, now - RAIN_STEP_SECONDS), os.date(TIME_FORMAT, now + RAIN_AHEAD_SECONDS)
    for _, point in ipairs(rain.forecasts) do
        if point.dateTime > from and point.dateTime <= to then
            table.insert(weather.rain, { time = point.dateTime, level = point.percentageValue })
        end
    end
    -- The first hour in the forecast is the coming hour.
    for _, day in ipairs(forecast.days) do
        local hour = day.hours[1]
        if hour then
            weather.temperature, weather.feels_like = hour.temperature, hour.feeltemperature
            return weather
        end
    end
    error(string.format("the forecast for %s has no hours", place.name), 0)
end

local Verb = {}
Verb.__index = Verb

--- Goes through the verbs in order, one per calendar day.
function Verb.ofTheDay(now)
    local date = os.date("*t", now)
    local day = math.floor(os.time{ year = date.year, month = date.month, day = date.day, hour = 12 } / (24 * 60 * 60))
    return setmetatable(verbs[day % #verbs + 1], Verb)
end

--- Each tense has a name and pronoun and form pairs, drawn two pairs per row.
function Verb:tenses()
    local regular = self.ik
    if regular:sub(-1) ~= "t" then
        regular = regular .. "t"
    end
    local jij, hij, wij = self.jij or regular, self.hij or regular, self.wij or self.infinitive
    local tenses = {
        { name = "Present", pairs = { { "ik", self.ik }, { "wij", wij }, { "jij", jij }, { "jullie", wij }, { "hij/zij", hij }, { "zij", wij } } },
        { name = "Past", pairs = { { "ik", self.past_singular }, { "wij", self.past_plural } } },
    }
    if self.participle then
        table.insert(tenses, { name = "Perfect", pairs = { { "ik", self.helper .. " " .. self.participle } } })
    end
    return tenses
end

--- A grayscale canvas that lays out text from top to bottom.
--- Sizes are in units of 1% of the width, capped so a wide screen doesn't overflow,
--- and multiplied by the scale.
local Card = {}
Card.__index = Card

function Card.new(width, height, scale)
    local bb = Blitbuffer.new(width, height, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    local unit = math.min(width, height * 0.74) / 100 * scale
    local left = math.floor(unit * 8)
    return setmetatable({ bb = bb, unit = unit, left = left, right = width - left, y = left }, Card)
end

function Card:px(units)
    return math.floor(units * self.unit)
end

-- Font:getFace multiplies the size by Screen:scaleBySize, so this divides it back out.
function Card:face(units)
    return Font:getFace("cfont", units * self.unit * 100 / Screen:scaleBySize(100))
end

function Card:textWidget(text, units, color, bold)
    return TextWidget:new{
        text = text,
        face = self:face(units),
        bold = bold,
        fgcolor = color,
        padding = 0,
    }
end

function Card:width(text, units, bold)
    local widget = self:textWidget(text, units, BLACK, bold)
    local width = widget:getWidth()
    widget:free()
    return width
end

--- How far text reaches above the line it sits on.
function Card:ascent(text, units, bold)
    local widget = self:textWidget(text, units, BLACK, bold)
    local ascent = widget:getBaseline()
    widget:free()
    return ascent
end

--- Writes text with its top at y.
function Card:text(x, y, text, units, color, bold)
    local widget = self:textWidget(text, units, color, bold)
    widget:paintTo(self.bb, math.floor(x), y)
    widget:free()
end

function Card:fill(x, y, width, height, color)
    self.bb:paintRect(x, y, width, height, color)
end

function Card:gap(units)
    self.y = self.y + self:px(units)
end

function Card:line(text, units, color, bold)
    self:text(self.left, self.y, text, units, color, bold)
    self:gap(units * 1.3)
end

function Card:label(text)
    self:line(text:upper(), 2.8, GRAY, true)
    self:gap(0.6)
end

--- Draws text over as many lines as it needs to fit the width.
function Card:wrapped(text, units, color)
    local line = ""
    for word in text:gmatch("%S+") do
        local longer = line == "" and word or line .. " " .. word
        if line ~= "" and self:width(longer, units) > self.right - self.left then
            self:line(line, units, color)
            longer = word
        end
        line = longer
    end
    self:line(line, units, color)
end

function Card:thickness()
    return math.max(1, self:px(0.25))
end

function Card:rule()
    self:gap(3.5)
    self:fill(self.left, self.y, self.right - self.left, self:thickness(), LIGHT_GRAY)
    self:gap(3.5)
end

--- Draws the temperature and what it feels like on one line, with the note in
--- gray on the right, and the rain chart below them.
function Card:weather(weather, note)
    local units, small_units = 10, 2.8
    local temperature = string.format("%d°", Math.round(weather.temperature))
    local feels_like = string.format("feels like %d°", Math.round(weather.feels_like))
    local small = self.y + self:ascent(temperature, units, true) - self:ascent(feels_like, small_units)
    self:text(self.left, self.y, temperature, units, BLACK, true)
    self:text(self.left + self:width(temperature, units, true) + self:px(2), small, feels_like, small_units, GRAY)
    self:text(self.right - self:width(note, small_units), small, note, small_units, GRAY)
    self:gap(units * 1.3)
    self:rainChart(weather)
end

--- Draws one bar per forecast step across the width, light lines at the rain
--- bands, and the time under every half hour.
function Card:rainChart(weather)
    local chart_units, time_units = 9, 2.6
    local top, bottom = self.y, self.y + self:px(chart_units)
    local function levelY(level)
        return bottom - math.floor(math.min(level, 100) / 100 * (bottom - top))
    end
    for _, band in ipairs(weather.bands) do
        self:fill(self.left, levelY(band), self.right - self.left, 1, LIGHT_GRAY)
    end
    local step = (self.right - self.left) / math.max(#weather.rain, 1)
    for i, rain in ipairs(weather.rain) do
        local x = self.left + math.floor((i - 1) * step)
        local y = levelY(rain.level)
        self:fill(x, y, math.floor(step * 0.75), bottom - y, BLACK)
        local label = rain.time:sub(12, 16)
        if tonumber(label:sub(4)) % 30 == 0 then
            local label_width = self:width(label, time_units)
            local center = x + step * 0.375
            local label_x = math.min(math.max(center - label_width / 2, self.left), self.right - label_width)
            self:text(label_x, bottom + self:px(1), label, time_units, GRAY)
        end
    end
    self:fill(self.left, bottom, self.right - self.left, self:thickness(), LIGHT_GRAY)
    self.y = bottom + self:px(1 + time_units * 1.3)
end

function Card:verb(verb)
    self:label("Dutch verb")
    self:gap(1)
    self:line(verb.infinitive, 8.5, BLACK, true)
    self:wrapped(verb.english, 3.8, GRAY)
    self:rule()
    for i, tense in ipairs(verb:tenses()) do
        if i > 1 then
            self:gap(2.5)
        end
        self:tense(tense)
    end
    self:rule()
    self:label("Example")
    self:wrapped(verb.example_nl, 5.2, BLACK)
    self:gap(0.5)
    self:wrapped(verb.example_en, 4.2, GRAY)
end

--- Draws the tense name and its pairs in two columns, gray pronoun then bold form.
function Card:tense(tense)
    local units = 4
    self:label(tense.name)
    local indent = self:width("hij/zij", units) + self:px(units * 0.8)
    for i, pair in ipairs(tense.pairs) do
        local x = self.left + (i - 1) % 2 * math.floor((self.right - self.left) / 2)
        self:text(x, self.y, pair[1], units, GRAY)
        self:text(x + indent, self.y, pair[2], units, BLACK, true)
        if i % 2 == 0 or i == #tense.pairs then
            self:gap(units * 1.45)
        end
    end
end

--- Everything on the sleep screen picture.
local Dashboard = {}
Dashboard.__index = Dashboard

--- Needs the network to be connected.
function Dashboard.fetch(now)
    return setmetatable({ weather = fetchWeather(HOME, now), verb = Verb.ofTheDay(now), updated = now }, Dashboard)
end

function Dashboard:draw(width, height, scale)
    local card = Card.new(width, height, scale)
    card:weather(self.weather, "updated " .. os.date("%d %b %H:%M", self.updated))
    card:rule()
    card:verb(self.verb)
    return card
end

--- Draws the dashboard, smaller than usual when it would not fit the height.
function Dashboard:image(width, height)
    local card = self:draw(width, height, 1)
    -- The bottom margin is as wide as the side margins.
    local fit = height / (card.y + card.left)
    if fit < 1 then
        card.bb:free()
        card = self:draw(width, height, fit)
    end
    return card.bb
end

--- Writes the picture to a temporary file first, so a failure never breaks the picture at path.
function Dashboard:save(path, width, height)
    local bb = self:image(width, height)
    local partial_path = path .. ".part"
    -- Older KOReader versions return nothing from writePNG, also when it worked.
    local written, write_error = bb:writePNG(partial_path)
    bb:free()
    if written == false then
        os.remove(partial_path)
        error("could not save the picture: " .. tostring(write_error), 0)
    end
    local renamed, rename_error = os.rename(partial_path, path)
    if not renamed then
        os.remove(partial_path)
        error("could not save the picture: " .. tostring(rename_error), 0)
    end
end

return Dashboard
