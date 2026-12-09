-- Pairing: the prompt on the Mac for a tablet that asks to pair. The tablet
-- shows a one-time code, the person at the Mac types it into the prompt,
-- and the hub checks it with the tablet. A pair_request from the hub opens
-- the prompt and pair_done says how the request ended.

local import = ...
local Util = import("util")

local CODE_LENGTH = 16
-- Crockford's base32 alphabet: the digits and the letters without I, L, O
-- and U.
local CODE_PATTERN = "^[0-9A-HJKMNP-TV-Z]+$"
local TEXT_LIMIT = 64
local ERROR_LIMIT = 300
local PAIR_BUTTON = "Pair"
local DECLINE_BUTTON = "Not now"
local ASK_TEXT = "Type the code the tablet shows."
local FORMAT_HINT = "That is not a pairing code. It has 16 letters and digits, like 7KQ2 M9XD 4RTA W8PN."
local ALERT_SECONDS = 4

-- How a request that did not end in paired ended, in plain words.
local REASONS = {
    wrong_code = "the code did not match",
    declined = "declined",
    timeout = "timed out",
    gone = "the tablet went away",
}

local Pairing = {}
Pairing.__index = Pairing

-- send sends a message table to the hub and returns false when the hub is
-- not connected. requests holds the requests seen and not ended, by id.
-- open is the id whose prompt is open or about to open, queued the id of a
-- request that arrived meanwhile.
function Pairing.new(send)
    return setmetatable({ send = send, requests = {}, open = nil, queued = nil, stopped = false }, Pairing)
end

-- The code as the hub reads it: spaces and dashes dropped, upper case, I
-- and L read as 1, O read as 0.
function Pairing.normalize(code)
    local upper = code:gsub("[%s%-]", ""):upper()
    return (upper:gsub("[IL]", "1"):gsub("O", "0"))
end

-- True when a normalized code is 16 characters of the code alphabet.
function Pairing.isCode(code)
    return #code == CODE_LENGTH and code:match(CODE_PATTERN) ~= nil
end

-- The alert text for a request that ended with result.
function Pairing.endingText(name, result)
    if result == "paired" then return "Paired with " .. name end
    return "Not paired with " .. name .. ": " .. (REASONS[result] or result)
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

-- Asks until the prompt gets a code in the right format or a decline, then
-- sends the answer. A code in the wrong format shows the prompt again with
-- a hint and the typed text. Nothing is sent when the request ended while
-- the prompt was open.
function Pairing:askUntilAnswered(req)
    local hint, typed = req.error, ""
    while not self.stopped and not req.result do
        local button, text = self:ask(req, hint, typed)
        if self.stopped or req.result then return end
        if button ~= PAIR_BUTTON then
            self:answer(req, { decline = true })
            return
        end
        local code = Pairing.normalize(text or "")
        if Pairing.isCode(code) then
            self:answer(req, { code = code })
            return
        end
        hint, typed = FORMAT_HINT, text or ""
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

-- A pair_done from the hub: marks the request as ended and shows how.
function Pairing:done(msg)
    local req = type(msg.id) == "string" and self.requests[msg.id] or nil
    local result = Util.cleanText(msg.result, TEXT_LIMIT) or "unknown"
    if req then
        req.result = result
        self.requests[msg.id] = nil
    end
    local name = Util.cleanText(msg.name, TEXT_LIMIT) or (req and req.name) or "the tablet"
    local text = Pairing.endingText(name, result)
    Util.log(text)
    hs.alert.show(text, ALERT_SECONDS)
end

-- Opens no more prompts. A prompt already on screen stays until it is
-- answered, and its answer is not sent.
function Pairing:stop()
    self.stopped = true
end

return Pairing
