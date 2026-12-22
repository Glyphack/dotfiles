-- Pairing: the prompt on the Mac for a tablet that asks to pair. The tablet
-- shows a one-time code, the person at the Mac types it into the prompt,
-- and the hub checks it with the tablet. A pair_request from the hub opens
-- the prompt and pair_done says how the request ended.

local import = ...
local Util = import("util")

local TEXT_LIMIT = 64
local ERROR_LIMIT = 300
local PAIR_BUTTON = "Pair"
local DECLINE_BUTTON = "Not now"
local ASK_TEXT = "Type the code the tablet shows."
local ALERT_SECONDS = 4

local Pairing = {}
Pairing.__index = Pairing

-- send sends a message table to the hub and returns false when the hub is
-- not connected. requests holds the requests seen and not ended, by id.
-- open is the id whose prompt is open or about to open, queued the id of a
-- request that arrived meanwhile. openUntil is when pairing, opened from this
-- Mac, closes again, in os.time seconds.
function Pairing.new(send)
    return setmetatable({ send = send, requests = {}, open = nil, queued = nil, openUntil = nil, stopped = false }, Pairing)
end

-- The hub accepts pairing requests for this many seconds from now.
function Pairing:opened(seconds)
    self.openUntil = os.time() + seconds
end

function Pairing:closed()
    self.openUntil = nil
end

-- How many seconds pairing stays open, or nil when it is not open.
function Pairing:secondsLeft()
    local left = self.openUntil and self.openUntil - os.time() or 0
    return left > 0 and left or nil
end

-- A pair_request from the hub. Opens a prompt unless one is open for the
-- same request, or this Mac already answered it and the hub reports no
-- error. A request that arrives while another prompt is open waits for it.
function Pairing:request(msg)
    if self.stopped or type(msg.id) ~= "string" or msg.id == "" then return end
    local req = self.requests[msg.id] or { id = msg.id }
    self.requests[msg.id] = req
    req.name = Util.cleanText(msg.name, TEXT_LIMIT) or "A tablet"
    req.addr = Util.cleanText(msg.addr, TEXT_LIMIT) or "unknown address"
    req.error = Util.cleanText(msg.error, ERROR_LIMIT)
    if self.open == req.id then return end
    if req.answered and not req.error then return end
    if self.open then
        self.queued = req.id
        return
    end
    self:schedule(req)
end

-- Opens the prompt for req on a later turn of the run loop. The prompt
-- blocks until it is answered, so it never runs inside the websocket
-- callback.
function Pairing:schedule(req)
    self.open = req.id
    hs.timer.doAfter(0, function() self:prompt(req) end)
end

-- Shows the prompt in front of every window, then opens the next one.
function Pairing:prompt(req)
    Util.inFront(function() self:askUntilAnswered(req) end)
    self.open = nil
    self:next()
end

-- Asks until the prompt gets a code or a decline, then sends the text as
-- typed. The hub checks the format and returns an error with the request.
-- Nothing is sent when the request ended while the prompt was open.
function Pairing:askUntilAnswered(req)
    local hint = req.error
    while not self.stopped and not req.result do
        local button, text = self:ask(req, hint, req.typed or "")
        if self.stopped or req.result then return end
        if button ~= PAIR_BUTTON then
            self:answer(req, { decline = true })
            return
        end
        req.typed = text or ""
        self:answer(req, { code = req.typed })
        return
    end
end

-- One prompt. Returns the button pressed and the text typed. Return
-- presses Pair, Escape presses Not now.
function Pairing:ask(req, hint, typed)
    local message = req.name .. " (" .. req.addr .. ") wants to pair"
    local info = ASK_TEXT
    if hint then info = hint .. "\n\n" .. ASK_TEXT end
    return hs.dialog.textPrompt(message, info, typed, PAIR_BUTTON, DECLINE_BUTTON)
end

-- Sends pair_answer with either answer.code or answer.decline. When the hub
-- is not connected the request stays unanswered, so the hub's next
-- pair_request for it opens the prompt again.
function Pairing:answer(req, answer)
    local msg = { t = "pair_answer", id = req.id, code = answer.code, decline = answer.decline }
    if self.send(msg) then
        req.answered = true
        req.error = nil
        return
    end
    Util.log("pairing answer not sent: the hub is not connected")
    hs.alert.show("kobodraw: the hub is not connected, pairing answer not sent", ALERT_SECONDS)
end

-- Opens the prompt for a request that arrived while another prompt was
-- open, when that request has not ended.
function Pairing:next()
    local id = self.queued
    self.queued = nil
    local req = id and self.requests[id]
    if not req or req.result or self.stopped then return end
    self:schedule(req)
end

-- A pair_done from the hub: marks the request as ended and shows how, in
-- the hub's words. An older hub sends no text: then the result shows.
function Pairing:done(msg)
    self:closed()
    local req = type(msg.id) == "string" and self.requests[msg.id] or nil
    local result = Util.cleanText(msg.result, TEXT_LIMIT) or "unknown"
    if req then
        req.result = result
        self.requests[msg.id] = nil
    end
    local name = Util.cleanText(msg.name, TEXT_LIMIT) or (req and req.name) or "the tablet"
    local text = Util.cleanText(msg.text, ERROR_LIMIT) or ("Pairing with " .. name .. " ended: " .. result)
    Util.log(text)
    hs.alert.show(text, ALERT_SECONDS)
end

-- Opens no more prompts. A prompt already on screen stays until it is
-- answered, and its answer is not sent.
function Pairing:stop()
    self.stopped = true
end

return Pairing
