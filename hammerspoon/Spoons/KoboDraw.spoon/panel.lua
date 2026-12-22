-- Panel: the small floating window with a switch or a button for every
-- action. The page is panel.html. The Spoon sends it one state table, and
-- the page sends back messages { action, value } that name a function in
-- Panel.actions. While the panel is open it follows the state once a second.

local import = ...
local Switches = import("switches")
local Util = import("util")

local PAGE_FILE = debug.getinfo(1, "S").source:match("^@(.*/)") .. "panel.html"
local PORT = "kobodraw" -- webkit.messageHandlers.kobodraw in the page
local POSITION_KEY = "kobodraw.panel"
-- HEIGHT is only the first guess; the page asks for what it needs.
local WIDTH, HEIGHT, MARGIN = 300, 290, 16
local REFRESH_SECONDS = 1
local NAME_LIMIT = 64

local Panel = {}
Panel.__index = Panel

-- api holds the actions the panel runs. view is the window, made on the
-- first show. tablets is the last list of paired tablets from the hub, nil
-- before the first answer or after a failed one. sent is the last state the
-- page got.
function Panel.new(api)
    return setmetatable({ api = api, view = nil, timer = nil, tablets = nil, pairProblem = nil, sent = nil }, Panel)
end

------------------------------------------------------------------------------
-- Window
------------------------------------------------------------------------------

local function readPage()
    local file = assert(io.open(PAGE_FILE, "r"))
    local html = file:read("a")
    file:close()
    return html
end

-- The usable area of the screen a panel at x, y is on, or nil when it is
-- on none.
local function areaAround(x, y)
    for _, screen in ipairs(hs.screen.allScreens()) do
        local f = screen:frame()
        if x >= f.x and x <= f.x + f.w - WIDTH and y >= f.y and y < f.y + f.h - MARGIN then return f end
    end
    return nil
end

-- Where the panel opens: where it was left when that is still on a screen,
-- else the top right corner of the main screen.
local function startPosition()
    local saved = hs.settings.get(POSITION_KEY)
    if type(saved) == "table" and saved.x and saved.y and areaAround(saved.x, saved.y) then return saved end
    local f = hs.screen.mainScreen():frame()
    return { x = f.x + f.w - WIDTH - MARGIN, y = f.y + MARGIN }
end

function Panel:createView()
    local at = startPosition()
    -- kept in self: the page's messages stop when it is collected
    self.port = hs.webview.usercontent.new(PORT)
    self.port:setCallback(function(message) self:receive(message.body) end)
    self.view = hs.webview.new({ x = at.x, y = at.y, w = WIDTH, h = HEIGHT }, {}, self.port)
    self.view:windowStyle({ "titled", "closable", "utility", "nonactivating" })
    self.view:level(hs.canvas.windowLevels.floating)
    self.view:behaviorAsLabels({ "canJoinAllSpaces", "fullScreenAuxiliary" })
    self.view:allowTextEntry(true) -- without it the window gets no keys, so no Escape
    self.view:closeOnEscape(true)
    self.view:shadow(true)
    self.view:windowCallback(function(event, _, frame)
        if event == "frameChange" then hs.settings.set(POSITION_KEY, { x = frame.x, y = frame.y }) end
    end)
    self.view:html(readPage())
end

function Panel:isVisible()
    return self.view ~= nil and self.view:isVisible()
end

function Panel:show()
    if not self.view then self:createView() end
    self.view:show()
    self.pairProblem = nil
    self:refresh()
    if self.timer then self.timer:stop() end
    self.timer = hs.timer.doEvery(REFRESH_SECONDS, function() self:refresh() end)
end

function Panel:hide()
    if self.view then self.view:hide() end
    self:stopTimer()
end

function Panel:toggle()
    if self:isVisible() then
        self:hide()
        return
    end
    self:show()
end

function Panel:stopTimer()
    if self.timer then self.timer:stop() end
    self.timer = nil
end

-- Makes the panel invisible while the screen is captured. It stays open, so
-- it takes no focus when it comes back.
function Panel:conceal(concealed)
    if self.view then self.view:alpha(concealed and 0 or 1) end
end

-- Gives the window the height the page needs, and moves it up when it would
-- reach below its screen. short is how many points the page is short of,
-- negative when it has room to spare.
function Panel:grow(short)
    local at = self.view:frame()
    local h, area = at.h + short, areaAround(at.x, at.y)
    local y = area and math.max(area.y, math.min(at.y, area.y + area.h - h)) or at.y
    self.view:frame({ x = at.x, y = y, w = at.w, h = h })
end

------------------------------------------------------------------------------
-- State
------------------------------------------------------------------------------

-- The tablets as the page shows them, or nil when the list is not known.
function Panel:tabletRows()
    if not self.tablets then return nil end
    local rows = {}
    for _, tablet in ipairs(self.tablets) do
        if type(tablet) == "table" and tablet.id ~= nil then
            rows[#rows + 1] = {
                id = tostring(tablet.id),
                name = Util.cleanText(tablet.name, NAME_LIMIT) or "unnamed tablet",
                added = type(tablet.added) == "number" and os.date("%Y-%m-%d", tablet.added) or nil,
                connected = tablet.connected == true,
            }
        end
    end
    return rows
end

-- Everything the page shows.
function Panel:state()
    local st = self.api.status()
    return {
        running = st.running,
        problem = st.problem,
        connection = st.connection,
        note = st.running and (st.name or st.note) or nil,
        overlay = st.running and st.visible,
        frame = st.running and st.frame.visible,
        hover = Switches.hover:isOn(),
        mouse = Switches.mouse:isOn(),
        screen = Switches.screen:isOn(),
        screens = #hs.screen.allScreens(),
        tablets = self:tabletRows(),
        pairSeconds = st.pairSeconds,
        pairProblem = self.pairProblem,
    }
end

-- Sends the state to the page when it differs from what the page has.
function Panel:push()
    if not self.view then return end
    local state = hs.json.encode(self:state())
    if state == self.sent then return end
    self.sent = state
    self.view:evaluateJavaScript("render(" .. state .. ")")
end

-- Sends the state now and again once the hub answered with the paired
-- tablets. Stops the timer when the panel was closed.
function Panel:refresh()
    if not self:isVisible() then
        self:stopTimer()
        return
    end
    self:push()
    if not self.api.status().running then return end
    self.api.listTablets(function(list)
        self.tablets = list
        self:push()
    end)
end

------------------------------------------------------------------------------
-- Messages from the page
------------------------------------------------------------------------------

-- What each message does. value is the wanted state for a switch and the
-- tablet's id for forget.
Panel.actions = {
    -- The page has loaded and knows nothing yet.
    ready = function(self) self.sent = nil end,
    grow = function(self, value) self:grow(value) end,
    overlay = function(self, on) self.api.setVisible(on) end,
    frame = function(self, on) self.api.showFrame(on) end,
    hover = function(self, on) self.api.setHover(on) end,
    mouse = function(_, on) Switches.mouse:set(on) end,
    screen = function(_, on) Switches.screen:set(on) end,
    clear = function(self) self.api.clear() end,
    redraw = function(self) self.api.follow() end,
    resetFrame = function(self) self.api.resetFrame() end,
    nextScreen = function(self) self.api.nextScreen() end,
    sendScreen = function(self) self.api.sendScreen() end,
    clearBackground = function(self) self.api.clearBackground() end,
    openLive = function(self) self.api.openLivePage() end,
    openReports = function(self) self.api.openReports() end,
    restartHub = function(self) self.api.restartHub() end,
    pair = function(self)
        self.api.armPairing(function(_, err)
            self.pairProblem = err
            self:push()
        end)
    end,
    forget = function(self, id)
        self.api.forgetTablet(id, function(ok, err)
            if not ok then hs.alert.show("kobodraw: forgetting the tablet failed: " .. err) end
            self:refresh()
        end)
    end,
}

function Panel:receive(message)
    local action = type(message) == "table" and Panel.actions[message.action]
    if not action then return end
    action(self, message.value)
    self:push()
end

return Panel
