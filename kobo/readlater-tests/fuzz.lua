-- Random HTML into the part that turns an article into a book: it must take
-- anything, and keep every word. Run it with:
--   luajit kobo/readlater-tests/fuzz.lua [seconds]

local dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$") or "."
package.path = dir .. "/../readlater.koplugin/?.lua;" .. package.path
package.preload["util"] = function() return { htmlEntitiesToUtf8 = function(s) return s end } end
local Epub = require("readlater.epub")

local PARTS = { "<", ">", "</", "/>", "<!--", "-->", "=", '"', "'", "&", "&amp;", "&#x", ";", " ", "\n", "\0", "\255",
    "p", "h1", "h2", "img", "br", "a", "script", "style", "table", "src", "href", "id", "alt", "width", "dir", "auto",
    "https://example.com/a.png", "data:image/png;base64,AAAA", "word", "کلمه", "é" }

local seconds = tonumber(arg and arg[1]) or 10
local started, tries = os.clock(), 0
math.randomseed(os.time())
while os.clock() - started < seconds do
    local parts = {}
    for i = 1, math.random(0, 60) do
        parts[i] = PARTS[math.random(#PARTS)]
    end
    local html = table.concat(parts)
    local ok, r = pcall(Epub.rewrite, html)
    for _, p in ipairs(ok and r.pictures or {}) do
        ok = ok and r.pieces[p.slot] == false
    end
    if not ok or not html:find("<", 1, true) and table.concat(r.pieces) ~= html then
        io.stderr:write(("failed on %q: %s\n"):format(html, tostring(r)))
        os.exit(1)
    end
    tries = tries + 1
end
print(tries .. " tries, no failure")
