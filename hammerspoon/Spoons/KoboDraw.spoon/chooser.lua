-- Chooser: one searchable list of every action. It uses the fuzzy chooser
-- from the Clay spoon when that file exists, else a plain hs.chooser. The
-- list is rebuilt on every show so the labels match the current state.
-- Paired tablets turns the same chooser into a list of the paired tablets,
-- where picking one forgets it after a confirmation.

local import = ...
local Util = import("util")

local FUZZY_CHOOSER_FILE = hs.configdir .. "/Spoons/Clay.spoon/fuzzy_chooser.lua"
local NAME_LIMIT = 64
local PAIR_ALERT_SECONDS = 6

local Chooser = {}
Chooser.__index = Chooser

local function loadFuzzyChooser()
    if not hs.fs.attributes(FUZZY_CHOOSER_FILE) then return nil end
    local ok, result = pcall(dofile, FUZZY_CHOOSER_FILE)
    if ok and type(result) == "table" and result.new then return result end
    Util.log("fuzzy chooser failed to load: " .. tostring(result))
    return nil
end

-- api holds the actions the entries run.
-- mode is "actions" or "tablets", the list shown. tablets is the last list
-- of paired tablets from the hub, nil before the first answer or after a
-- failed one.
function Chooser.new(api)
    local self = setmetatable({ api = api, mode = "actions", tablets = nil }, Chooser)
    local function load() return self:choices() end
    local function pick(choice) self:pick(choice) end
    local Fuzzy = loadFuzzyChooser()
    if Fuzzy then
        self.fuzzy = Fuzzy.new("kobodraw", load, pick)
        self.chooser = self.fuzzy.chooser
        return self
    end
    self.chooser = hs.chooser.new(function(choice)
        if choice then pick(choice) end
    end)
    self.chooser:placeholderText("kobodraw")
    return self
end

-- Opens the list of actions and asks the hub for the paired tablets, so
-- the Paired tablets entry has news the next time.
function Chooser:show()
    self.mode = "actions"
    self:fetchTablets(nil)
    self:display()
end

-- Shows the chooser with fresh entries for the current mode.
function Chooser:display()
    if self.fuzzy then
        self.fuzzy:show()
        return
    end
    self.chooser:query("")
    self.chooser:choices(self:choices())
    self.chooser:show()
end

function Chooser:isVisible()
    return self.chooser:isVisible()
end

function Chooser:hide()
    self.chooser:hide()
end

function Chooser:toggle()
    if self:isVisible() then
        self:hide()
        return
    end
    self:show()
end

local function onOff(flag, ifOn, ifOff)
    if flag then return ifOn end
    return ifOff
end

------------------------------------------------------------------------------
-- Paired tablets
------------------------------------------------------------------------------

-- Asks the hub for the paired tablets and keeps the list. done(list, err)
-- runs with the answer when given.
function Chooser:fetchTablets(done)
    self.api.listTablets(function(list, err)
        self.tablets = list
        if done then done(list, err) end
    end)
end

-- Fetches the paired tablets and shows them in the chooser.
function Chooser:showTablets()
    self:fetchTablets(function(list, err)
        if not list then
            hs.alert.show("kobodraw: " .. err)
            return
        end
        if #list == 0 then
            hs.alert.show("No paired tablets")
            return
        end
        self.mode = "tablets"
        self:display()
    end)
end

-- The subText of the Paired tablets entry, from the last list.
function Chooser:tabletSummary()
    local list = self.tablets
    if not list then return "the tablets that may connect; pick to see them or forget one" end
    local connected = 0
    for _, tablet in ipairs(list) do
        if type(tablet) == "table" and tablet.connected == true then connected = connected + 1 end
    end
    return #list .. " paired, " .. connected .. " connected now; pick to see them or forget one"
end

local function addedText(added)
    if type(added) ~= "number" then return "added on an unknown date" end
    return "added " .. os.date("%Y-%m-%d", added)
end

-- The entry for one tablet from the hub's list, or nil when it has no id.
local function tabletChoice(tablet)
    if type(tablet) ~= "table" or tablet.id == nil then return nil end
    local name = Util.cleanText(tablet.name, NAME_LIMIT) or "unnamed tablet"
    local state = tablet.connected == true and "connected now" or "not connected"
    return {
        text = name,
        subText = addedText(tablet.added) .. ", " .. state .. "; pick to forget it",
        action = "forgetTablet",
        tabletId = tostring(tablet.id),
        tabletName = name,
    }
end

-- One entry per paired tablet: its name, the day it was added and whether
-- it is connected now.
function Chooser:tabletChoices()
    local out = {}
    for _, tablet in ipairs(self.tablets or {}) do
        local choice = tabletChoice(tablet)
        if choice then out[#out + 1] = choice end
    end
    return out
end

-- Asks whether to forget a tablet, then tells the hub. The question opens
-- after the chooser has closed. Cancel is the default button.
function Chooser:confirmForget(id, name)
    hs.timer.doAfter(0, function()
        local button = Util.inFront(function()
            return hs.dialog.blockAlert("Forget " .. name .. "?",
                "It can no longer connect to this Mac until it pairs again.", "Cancel", "Forget", "warning")
        end)
        if button ~= "Forget" then return end
        self.api.forgetTablet(id, function(ok, err)
            if not ok then
                hs.alert.show("kobodraw: forgetting " .. name .. " failed: " .. err)
                return
            end
            hs.alert.show("Forgot " .. name)
        end)
    end)
end

------------------------------------------------------------------------------
-- Entries
------------------------------------------------------------------------------

-- The entries of the current mode in display order. action names a
-- function in Chooser.actions.
function Chooser:choices()
    if self.mode == "tablets" then return self:tabletChoices() end
    return self:actionChoices()
end

function Chooser:actionChoices()
    local st = self.api.status()
    local frameShown = st.running and st.frame.visible
    local hoverOn = st.running and st.hover.on
    local mouseOn = self.api.mouseAllowed()
    local screenOn = self.api.screenAllowed()
    local noteName = st.name or st.note
    local noteText = noteName and ("note " .. noteName) or "no note open"
    return {
        { text = "Open live page", subText = self.api.liveUrl(), action = "openLive" },
        { text = onOff(frameShown, "Hide frame", "Show frame"), subText = "outline and handles of the area the tablet maps onto", action = "toggleFrame" },
        { text = "Reset frame", subText = "tablet shaped area centred on the screen, three quarters of its height", action = "resetFrame" },
        { text = "Send Mac screen to tablet", subText = "the area inside the frame, " .. noteText, action = "sendScreen" },
        { text = "Clear tablet background", subText = noteText, action = "clearBackground" },
        { text = onOff(hoverOn, "Hover cursor: on", "Hover cursor: off"), subText = onOff(hoverOn, "turn off", "turn on"), action = "toggleHover" },
        { text = onOff(mouseOn, "Allow tablet mouse: on", "Allow tablet mouse: off"),
          subText = onOff(mouseOn, "turn off: pen taps and pen scrolls stop acting on the Mac", "turn on: pen taps click and pen scrolls scroll on the Mac"),
          action = "toggleMouse" },
        { text = onOff(screenOn, "Allow screen pictures: on", "Allow screen pictures: off"),
          subText = onOff(screenOn, "turn off: the tablet can no longer ask for the screen inside the frame", "turn on: the tablet may ask for the screen inside the frame"),
          action = "toggleScreen" },
        { text = "Pair a tablet", subText = "opens pairing for 3 minutes; then tap Pair with Mac on the tablet", action = "pairTablet" },
        { text = "Paired tablets", subText = self:tabletSummary(), action = "pairedTablets" },
        { text = "Toggle overlay", subText = onOff(st.visible, "shown now, hides the ink on the Mac screen", "hidden now, shows the ink on the Mac screen"), action = "toggleOverlay" },
        { text = "Clear overlay", subText = "empties the Mac overlay only, the note stays", action = "clear" },
        { text = "Follow tablet", subText = "show whatever note the tablet shows", action = "follow" },
        { text = "Overlay to next screen", subText = "the frame keeps its relative position and size", action = "nextScreen" },
        { text = "Restart hub", subText = "stop the hub and start it again", action = "restartHub" },
        { text = "Status", subText = "connection, note, frame", action = "status" },
    }
end

-- Each action gets the actions table, the chooser and the picked entry.
Chooser.actions = {
    openLive = function(api) api.openLivePage() end,
    toggleFrame = function(api)
        local st = api.status()
        api.showFrame(not (st.running and st.frame.visible))
    end,
    resetFrame = function(api) api.resetFrame() end,
    sendScreen = function(api) api.sendScreen() end,
    clearBackground = function(api) api.clearBackground() end,
    toggleHover = function(api)
        local st = api.status()
        api.setHover(not (st.running and st.hover.on))
    end,
    toggleOverlay = function(api) api.toggle() end,
    clear = function(api) api.clear() end,
    follow = function(api) api.follow() end,
    nextScreen = function(api) api.nextScreen() end,
    toggleMouse = function(api)
        local on = not api.mouseAllowed()
        api.allowMouse(on)
        hs.alert.show(onOff(on, "Tablet mouse: on", "Tablet mouse: off"))
    end,
    toggleScreen = function(api)
        local on = not api.screenAllowed()
        api.allowScreen(on)
        hs.alert.show(onOff(on, "Screen pictures: on", "Screen pictures: off"))
    end,
    pairTablet = function(api)
        api.armPairing(function(seconds, err)
            if not seconds then
                Util.log("opening pairing failed: " .. err)
                hs.alert.show("kobodraw: pairing not opened: " .. err, PAIR_ALERT_SECONDS)
                return
            end
            hs.alert.show(string.format("Pairing open for %d minutes. Now tap Pair with Mac on the tablet.",
                math.max(1, math.floor(seconds / 60 + 0.5))), PAIR_ALERT_SECONDS)
        end)
    end,
    pairedTablets = function(_, chooser) chooser:showTablets() end,
    forgetTablet = function(_, chooser, choice) chooser:confirmForget(choice.tabletId, choice.tabletName) end,
    restartHub = function(api) api.restartHub() end,
    status = function(api) api.showStatus() end,
}

function Chooser:pick(choice)
    local action = Chooser.actions[choice.action]
    if action then action(self.api, self, choice) end
end

return Chooser
