-- Small helpers for text that more than one module needs.

local Text = {}

function Text.trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Whether the byte at i goes on with a UTF-8 character that began before it.
function Text.goes_on(s, i)
    local b = s:byte(i)
    return b ~= nil and b >= 0x80 and b < 0xC0
end

-- The first `bytes` bytes of s, never cutting a character.
function Text.cut(s, bytes)
    while bytes > 0 and Text.goes_on(s, bytes + 1) do
        bytes = bytes - 1
    end
    return s:sub(1, bytes)
end

-- Soft hyphen, zero width space, non-joiner, joiner, word joiner, byte order
-- mark.
local INVISIBLE = { "\194\173", "\226\128\139", "\226\128\140", "\226\128\141", "\226\129\160", "\239\187\191" }

-- A passage as it is compared and searched: without what cannot be seen, and
-- with one plain space for any white space.
function Text.normalize(s)
    s = (s or ""):gsub("\194\160", " ")
    for _, c in ipairs(INVISIBLE) do
        s = s:gsub(c, "")
    end
    return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

return Text
