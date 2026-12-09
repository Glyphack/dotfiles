-- Switches: on and off choices saved with hs.settings, so they survive a
-- reload. A switch with no saved value has its default.

local Switch = {}
Switch.__index = Switch

function Switch.new(key, default)
    return setmetatable({ key = key, default = default }, Switch)
end

function Switch:isOn()
    local saved = hs.settings.get(self.key)
    if saved == nil then return self.default end
    return saved == true
end

function Switch:set(on)
    hs.settings.set(self.key, on == true)
end

return {
    -- Pen taps and pen scrolls from the tablet act as the Mac's mouse.
    mouse = Switch.new("kobodraw.allowMouse", false),
    -- The tablet may ask for a picture of the screen inside the frame. Off
    -- until it is turned on; a choice saved before stays as it was.
    screen = Switch.new("kobodraw.allowScreen", false),
    -- The tablet streams pen hover positions for the cursor on the overlay.
    hover = Switch.new("kobodraw.hover", true),
}
