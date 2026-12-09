-- JsonReader: a JSON decoder in plain Lua. It walks the text once, so its
-- time grows in step with the message size. JSON null becomes nil. Values
-- nested deeper than MAX_DEPTH are refused.

local JsonReader = {}
JsonReader.__index = JsonReader

local MAX_DEPTH = 64
local ESCAPES = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
local BYTE = { quote = 34, comma = 44, colon = 58, open = 91, close = 93, brace = 123, unbrace = 125, t = 116, f = 102, n = 110 }
-- Stands in for a \u escape that is half of a surrogate pair without its other half.
local REPLACEMENT = utf8.char(0xFFFD)

-- Decodes text. Returns the value, or nil and an error message.
function JsonReader.decode(text)
    if type(text) ~= "string" then return nil, "not a string" end
    local reader = setmetatable({ text = text, pos = 1 }, JsonReader)
    local ok, value = pcall(reader.document, reader)
    if not ok then return nil, value end
    return value
end

function JsonReader:fail(what)
    error(string.format("json: %s at byte %d", what, self.pos), 0)
end

function JsonReader:skipSpace()
    self.pos = self.text:match("^[ \t\r\n]*()", self.pos)
end

function JsonReader:document()
    local value = self:value(1)
    self:skipSpace()
    if self.pos <= #self.text then self:fail("extra text") end
    return value
end

-- Reads the value at the current position. depth is how deep a list or an
-- object starting here would be nested.
function JsonReader:value(depth)
    self:skipSpace()
    local c = self.text:byte(self.pos)
    if c == BYTE.quote then return self:string() end
    if c == BYTE.open then return self:array(depth) end
    if c == BYTE.brace then return self:object(depth) end
    if c == BYTE.t then return self:literal("true", true) end
    if c == BYTE.f then return self:literal("false", false) end
    if c == BYTE.n then return self:literal("null", nil) end
    return self:number()
end

function JsonReader:literal(word, value)
    if self.text:sub(self.pos, self.pos + #word - 1) ~= word then self:fail("unknown word") end
    self.pos = self.pos + #word
    return value
end

function JsonReader:number()
    local digits, after = self.text:match("^(-?%d+%.?%d*[eE]?[-+]?%d*)()", self.pos)
    if not digits then self:fail("unexpected character") end
    local n = tonumber(digits)
    if not n then self:fail("bad number") end
    self.pos = after
    return n
end

-- Reads a string starting at the opening quote. A string without escapes is
-- one substring; escapes are decoded piece by piece.
function JsonReader:string()
    local text = self.text
    local pos = self.pos + 1
    local parts
    while true do
        local stop = text:find('["\\]', pos)
        if not stop then self:fail("unterminated string") end
        local piece = text:sub(pos, stop - 1)
        if text:byte(stop) == BYTE.quote then
            self.pos = stop + 1
            if not parts then return piece end
            parts[#parts + 1] = piece
            return table.concat(parts)
        end
        parts = parts or {}
        parts[#parts + 1] = piece
        parts[#parts + 1], pos = self:escape(stop)
    end
end

-- Decodes the escape whose backslash is at pos. Returns its text and the
-- position after it.
function JsonReader:escape(pos)
    local letter = self.text:sub(pos + 1, pos + 1)
    if letter == "u" then return self:unicodeEscape(pos) end
    local char = ESCAPES[letter]
    if char then return char, pos + 2 end
    self.pos = pos
    self:fail("bad escape")
end

-- The code unit of a \uXXXX escape whose backslash is at pos, or nil.
function JsonReader:codeUnit(pos)
    local hex = self.text:match("^\\u(%x%x%x%x)", pos)
    return hex and tonumber(hex, 16)
end

-- Decodes \uXXXX at the backslash at pos, joining a surrogate pair into one
-- character. Half a pair alone becomes the replacement character. Returns
-- the UTF-8 text and the position after the escape.
function JsonReader:unicodeEscape(pos)
    local code = self:codeUnit(pos)
    if not code then
        self.pos = pos
        self:fail("bad unicode escape")
    end
    local after = pos + 6
    if code < 0xD800 or code > 0xDFFF then return utf8.char(code), after end
    if code > 0xDBFF then return REPLACEMENT, after end
    local low = self:codeUnit(after)
    if not low or low < 0xDC00 or low > 0xDFFF then return REPLACEMENT, after end
    return utf8.char(0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)), after + 6
end

function JsonReader:array(depth)
    if depth > MAX_DEPTH then self:fail("nested too deep") end
    self.pos = self.pos + 1
    local out, n = {}, 0
    self:skipSpace()
    if self.text:byte(self.pos) == BYTE.close then
        self.pos = self.pos + 1
        return out
    end
    while true do
        n = n + 1
        out[n] = self:value(depth + 1)
        self:skipSpace()
        local c = self.text:byte(self.pos)
        if c ~= BYTE.close and c ~= BYTE.comma then self:fail("expected , or ]") end
        self.pos = self.pos + 1
        if c == BYTE.close then return out end
    end
end

function JsonReader:object(depth)
    if depth > MAX_DEPTH then self:fail("nested too deep") end
    self.pos = self.pos + 1
    local out = {}
    self:skipSpace()
    if self.text:byte(self.pos) == BYTE.unbrace then
        self.pos = self.pos + 1
        return out
    end
    while true do
        self:skipSpace()
        if self.text:byte(self.pos) ~= BYTE.quote then self:fail("expected a key") end
        local key = self:string()
        self:skipSpace()
        if self.text:byte(self.pos) ~= BYTE.colon then self:fail("expected :") end
        self.pos = self.pos + 1
        out[key] = self:value(depth + 1)
        self:skipSpace()
        local c = self.text:byte(self.pos)
        if c ~= BYTE.unbrace and c ~= BYTE.comma then self:fail("expected , or }") end
        self.pos = self.pos + 1
        if c == BYTE.unbrace then return out end
    end
end

return JsonReader
