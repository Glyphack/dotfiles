--[[
Not a scenario: the helpers of the epub, kodoc and highlights scenarios.
  local L = dofile(B.bench .. "/scenarios/lib_epubs.lua")(B)

L.ARTICLES         the fixture articles by name: title, author, site_name
L.build(name)      writes B.docs/<name>.epub with the real Epub.build and
                   Epub.koreader_zip(), its pictures fetched over HTTPS from
                   the bench's server; returns { doc, result, path, fetched }
L.build_all()      the same for all of them, by name
L.vis(s)           invisible and non ASCII characters as \u{XXXX}
]]
return function(B)
    local L = {}
    local Https = require("readlater.https")
    local Epub = require("readlater.epub")

    L.ARTICLES = {
        ["small-tools"] = { title = "The Craft of Small Tools", author = "A. Writer", site_name = "Example Blog" },
        ["cafe-lyon"] = { title = "Notes from a Café in Lyon", author = "B. Writer", site_name = "Carnet" },
        ["old-canal"] = { title = "A Walk Along the Old Canal", author = "C. Walker", site_name = "Walks" },
    }

    function L.build(name)
        local doc = L.ARTICLES[name]
        doc.html = B.read_file(B.fixtures .. "/articles/" .. name .. ".html"):gsub("{BASE}", B.worker)
        local path, fetched = B.docs .. "/" .. name .. ".epub", {}
        local result = Epub.build{
            html = doc.html, id = name, title = doc.title, author = doc.author, site_name = doc.site_name,
            source_url = "https://example.org/reading/" .. name,
            out_path = path,
            fetch = function(url, max_bytes)
                fetched[#fetched + 1] = url
                return Https.request{
                    net = { socket = require("socket"), ssl = require("ssl") },
                    url = url, max_bytes = max_bytes, cafile = B.cafile, allow = function() return true end,
                }
            end,
            zip = assert(Epub.koreader_zip()),
            fs = { rename = os.rename, remove = os.remove },
        }
        B.check(result.ok, "Epub.build " .. name .. ": " .. tostring(result.error))
        return { doc = doc, result = result, path = path, fetched = fetched }
    end

    function L.build_all()
        local out = {}
        for name in pairs(L.ARTICLES) do
            out[name] = L.build(name)
        end
        return out
    end

    function L.vis(s)
        return (s:gsub("[\194-\244][\128-\191]*", function(ch)
            local b = ch:byte()
            local cp = b % (#ch == 2 and 32 or #ch == 3 and 16 or 8)
            for i = 2, #ch do cp = cp * 64 + ch:byte(i) % 64 end
            return string.format("\\u{%04X}", cp)
        end))
    end

    return L
end
