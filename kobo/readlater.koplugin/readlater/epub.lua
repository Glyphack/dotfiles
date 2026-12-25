--[[
Turns one article into one EPUB for KOReader's crengine: a short head block
(title, author and site, the link) and the article in one content document,
its pictures as files next to it, and a table of contents of its h1 to h3.

Cobble writes only a few elements, each closed but the void ones, and every value
in double quotes. An EPUB is XML, so the void ones are closed here. The text
itself is copied as it is: a passage highlighted in KOReader must be found again
in Obsidian.

A built EPUB is never rebuilt, because KOReader's highlight positions depend
on its structure.
]]

local Archiver = require("ffi/archiver")
local sha2 = require("ffi/sha2")
local util = require("util")

local Server = require("readlater.server")

local Epub = {}

-- Bytes of one picture, and of all in one EPUB.
local MAX_PICTURE = 5 * 1024 * 1024
local MAX_PICTURES = 30 * 1024 * 1024

-- Where the article is in the built document, as KOReader names places (an
-- xpointer): the second div of the body, after the head block.
Epub.ARTICLE = "/body/DocFragment/body/div[2]"

local STYLESHEET = [[
img { max-width: 100%; height: auto; }
pre { white-space: pre-wrap; }
blockquote { margin: 1em 0 1em 0.3em; padding-left: 0.8em; border-left: 0.25em solid #888; }
figure { margin: 1em 0; }
figcaption { font-size: 0.9em; }
.rl-head { margin-bottom: 1.2em; }
.rl-byline, .rl-source { font-size: 0.9em; margin: 0.2em 0; text-indent: 0; }
.rl-source { hyphens: none; }
.rl-sep { margin: 1em 0; }
.rl-missing { font-style: italic; }
]]

local CONTAINER = [[<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
]]

local CONTENT = [[<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
<head>
<title>{title}</title>
<link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body>
<div class="rl-head" id="rl-top">
{heading}{byline}<p class="rl-source"><a href="{url}">{url}</a></p>
</div>
<hr class="rl-sep"/>
<div class="rl-article">
{article}
</div>
</body>
</html>
]]

local PACKAGE = [[<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>{title}</dc:title>
    <dc:identifier id="bookid">readlater:{url}</dc:identifier>
    <dc:source>{url}</dc:source>
    <dc:creator opf:role="aut">{author}</dc:creator>
    <dc:publisher>{site}</dc:publisher>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="content" href="content.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
{pictures}  </manifest>
  <spine toc="ncx">
    <itemref idref="content"/>
  </spine>
</package>
]]

local CONTENTS = [[<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="readlater:{url}"/>
  </head>
  <docTitle><text>{title}</text></docTitle>
  <navMap>
{entries}  </navMap>
</ncx>
]]

local ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
local function escape(s)
    return (s:gsub('[&<>"]', ESCAPES))
end

local VOID = { br = true, hr = true, wbr = true, col = true }

-- What a picture can be: how its bytes begin, its extension and media type.
local TYPES = {
    { "\137PNG", "png", "image/png" }, { "\255\216\255", "jpg", "image/jpeg" },
    { "GIF8", "gif", "image/gif" }, { "RIFF", "webp", "image/webp" },
}
local function type_of(bytes)
    for _, t in ipairs(TYPES) do
        if bytes:sub(1, #t[1]) == t[1] then
            return t[2], t[3]
        end
    end
    local head = bytes:sub(1, 4096)
    if head:find("<svg", 1, true) and not head:find("<html", 1, true) then
        return "svg", "image/svg+xml"
    end
end

local function bytes_of(url)
    local kind, data = url:match("^data:([^,]*),(.*)$")
    if not kind then
        return Server.picture(url, MAX_PICTURE)
    end
    data = util.urlDecode(data)
    return kind:find(";base64", 1, true) and sha2.base64_to_bin(data) or data
end

-- The article as XML, with its pictures put in the zip by add; and its headings,
-- as { id, label }, and pictures, as { id, name, media_type }.
local function convert(html, add, progress)
    local pictures, by_url, total = {}, {}, 0
    -- The file of a picture, or false when it could not be had.
    local function picture(url)
        local bytes = bytes_of(url) or ""
        local extension, media_type = type_of(bytes)
        if not extension or total + #bytes > MAX_PICTURES then
            return false
        end
        total = total + #bytes
        local id = string.format("img%03d", #pictures + 1)
        local file = { id = id, name = "images/" .. id .. "." .. extension, media_type = media_type }
        add(file.name, bytes, extension ~= "svg")
        pictures[#pictures + 1] = file
        return file
    end

    local seen, count = 0, select(2, html:gsub("<img ", ""))
    for url in html:gmatch('<img [^>]*src="([^"]*)"') do
        seen = seen + 1
        progress(seen, count)
        if by_url[url] == nil then
            by_url[url] = picture(util.htmlEntitiesToUtf8(url))
        end
    end

    local headings = {}
    html = html:gsub("<h([123])([^>]*)>(.-)</h%1>", function(level, attributes, inner)
        local label = util.htmlEntitiesToUtf8((inner:gsub("<[^>]*>", ""))):gsub("%s+", " "):match("^ ?(.-) ?$")
        local id = attributes:match(' id="([^"]*)"')
        if not id then
            id = "rl-h" .. #headings + 1
            attributes = attributes .. ' id="' .. id .. '"'
        end
        if label ~= "" then
            headings[#headings + 1] = { id = id, label = label }
        end
        return "<h" .. level .. attributes .. ">" .. inner .. "</h" .. level .. ">"
    end)

    html = html:gsub("<(%l+)([^>]*)>", function(name, attributes)
        if VOID[name] then
            return "<" .. name .. attributes .. "/>"
        elseif name ~= "img" then
            return nil
        end
        local file = by_url[attributes:match(' src="([^"]*)"')]
        if file then
            attributes = attributes:gsub(' src="[^"]*"', ""):gsub(' width="[^"]*"', ""):gsub(' height="[^"]*"', "")
            return '<img src="' .. file.name .. '"' .. attributes .. "/>"
        end
        local alt = attributes:match(' alt="([^"]*%S[^"]*)"')
        return '<span class="rl-missing">[' .. (alt and "Picture: " .. alt or "Picture") .. "]</span>"
    end)
    return html, headings, pictures
end

--[[
Builds the EPUB of an article of the Inbox (Server:inbox) at `path`. A picture
that could not be had shows as its alt text in brackets. progress(i, count) is
called before each picture. An error in it, or any other, is raised again, and
no file is left.
]]
function Epub.build(article, path, progress)
    local tmp = path .. ".part"
    local zip = Archiver.Writer:new{}
    local function add(name, bytes, is_packed)
        assert(zip:setZipCompression(is_packed and "store" or "deflate"), zip.err)
        -- Always the same time: an article that comes back is the same file, so
        -- what other plugins keep about it by its checksum still fits.
        assert(zip:addFileFromMemory(name, bytes, 946684800), zip.err)
    end
    local ok, err = pcall(function()
        assert(zip:open(tmp, "epub"), zip.err)
        add("mimetype", "application/epub+zip", true)
        add("META-INF/container.xml", CONTAINER)
        add("style.css", STYLESHEET)
        local html, headings, pictures = convert(article.html, add, progress)

        local title, author, site = article.title, article.author or "", article.site or ""
        local values = {
            title = escape(title), author = escape(author), site = escape(site), url = escape(article.id), article = html,
        }
        local function fill(template)
            return (template:gsub("{(%l+)}", values))
        end
        -- An article that starts with its title does not show it twice.
        values.heading = headings[1] and headings[1].label == title and ""
            or '<h1 class="rl-title">' .. values.title .. "</h1>\n"
        values.byline = author .. site == "" and "" or '<p class="rl-byline">'
            .. values.author .. (author ~= "" and site ~= "" and " · " or "") .. values.site .. "</p>\n"
        add("content.xhtml", fill(CONTENT))

        local items = {}
        for i, p in ipairs(pictures) do
            items[i] = string.format('    <item id="%s" href="%s" media-type="%s"/>\n', p.id, p.name, p.media_type)
        end
        values.pictures = table.concat(items)
        add("content.opf", fill(PACKAGE))

        local entries = {}
        local function entry(id, label)
            entries[#entries + 1] = string.format('    <navPoint id="nav%d" playOrder="%d"><navLabel><text>%s</text>'
                .. '</navLabel><content src="content.xhtml#%s"/></navPoint>\n', #entries + 1, #entries + 1, label, id)
        end
        entry("rl-top", values.title)
        for _, h in ipairs(headings) do
            if h.label ~= title then
                entry(h.id, escape(h.label))
            end
        end
        values.entries = table.concat(entries)
        add("toc.ncx", fill(CONTENTS))
    end)
    zip:close()
    if ok then
        -- A full disk may only show at the end.
        local file = io.open(tmp, "rb")
        ok, err = file:seek("end", -22) and file:read(4) == "PK\5\6", "there is no room for it"
        file:close()
        ok = ok and os.rename(tmp, path)
    end
    if not ok then
        os.remove(tmp)
        error(err, 0)
    end
end

return Epub
