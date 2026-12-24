--[[
Turns one article into one EPUB for KOReader's crengine: a short head block
(title, author and site, the link) and the article in one content document,
its pictures as files next to it, and a table of contents of its h1 to h3.

The article comes from Dots or the reading server as a browser writes a page
out: every element closed but the void ones, every value in double quotes, no
scripts, few attributes. An EPUB is XML, so the void elements are closed here
and < > in values are escaped. The text itself is copied as it is: a passage
highlighted in KOReader must be found again in Obsidian's copy.

A built EPUB is never rebuilt, because KOReader's highlight positions depend
on its structure.
]]

local Epub = {}

-- Pictures in one EPUB, bytes of one, and bytes of all of them.
Epub.MAX_IMAGES = 150
Epub.MAX_IMAGE_BYTES = 5 * 1024 * 1024
Epub.MAX_TOTAL_BYTES = 30 * 1024 * 1024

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

-- Elements that never have content: true for those that say something here.
local VOID = { br = true, hr = true, wbr = true, col = true, area = true, base = false, embed = false,
    input = false, link = false, meta = false, param = false, source = false, track = false }
-- Left out with all that is in them.
local LEFT_OUT = { form = true, object = true, template = true, textarea = true, title = true,
    noscript = true, noembed = true, noframes = true, xmp = true }

local ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
local function escape(s)
    return (s:gsub('[&<>"]', ESCAPES))
end

--[[
The article's HTML as XML. Returns
  pieces    the output, a list of strings, with `false` at each picture's place
  pictures  { slot, url, alt, attrs } of each img: slot is its place in
            pieces, attrs its other attributes, written out
  headings  { id, level, label } of each h1 to h3
]]
function Epub.rewrite(html)
    local decode = require("util").htmlEntitiesToUtf8
    local out, pictures, headings = {}, {}, {}
    local heading
    local function text(t)
        out[#out + 1] = t
        if heading then
            heading.label = heading.label .. t
        end
    end

    local function start_tag(name, values, attrs)
        if name == "img" then
            pictures[#pictures + 1] = { slot = #out + 1, url = decode(values.src or ""), alt = values.alt, attrs = attrs }
            out[#out + 1] = false
        elseif VOID[name] ~= nil then
            out[#out + 1] = VOID[name] and "<" .. name .. attrs .. "/>" or ""
        else
            local level = name:match("^h([123])$")
            if level and not heading then
                heading = { name = name, id = decode(values.id or ""), level = tonumber(level), label = "" }
                if heading.id == "" then
                    heading.id = "rl-h" .. #out
                    attrs = attrs .. ' id="' .. heading.id .. '"'
                end
            end
            out[#out + 1] = "<" .. name .. attrs .. ">"
        end
    end

    local function end_tag(name)
        out[#out + 1] = "</" .. name .. ">"
        if heading and heading.name == name then
            heading.label = decode(heading.label):gsub("%s+", " "):match("^ ?(.-) ?$")
            if heading.label ~= "" then
                headings[#headings + 1] = heading
            end
            heading = nil
        end
    end

    local pos = 1
    while true do
        local lt = html:find("<", pos, true)
        text(html:sub(pos, (lt or 0) - 1))
        if not lt then
            break
        end
        local slash, name, after = html:match("^<(/?)(%a[^%s/>]*)()", lt)
        if html:sub(lt, lt + 3) == "<!--" then
            local _, last = html:find("-->", lt + 4, true)
            pos = (last or #html) + 1
        elseif not name then
            text("&lt;")
            pos = lt + 1
        else
            local values, attrs = {}, ""
            while true do
                local key, next_pos = html:match("^%s*([^%s=/>]+)()", after)
                if not key then
                    break
                end
                local value, value_end = html:match('^="([^"]*)"()', next_pos)
                value, after = value or "", value_end or next_pos
                values[key] = value
                if name ~= "img" or not (key == "src" or key == "width" or key == "height") then
                    attrs = attrs .. " " .. key .. '="' .. value:gsub("[<>]", ESCAPES) .. '"'
                end
            end
            pos = (html:find(">", after, true) or #html) + 1
            if LEFT_OUT[name] then
                local _, last = html:find("</" .. name .. ">", pos, true)
                pos = (last or #html) + 1
            elseif slash == "/" then
                end_tag(name)
            else
                start_tag(name, values, attrs)
            end
        end
    end
    return { pieces = out, pictures = pictures, headings = headings }
end

-- The type of a picture by its first bytes, as extension and media type, or
-- nil for anything else.
local function sniff(b)
    if b:sub(1, 8) == "\137PNG\r\n\26\n" then
        return "png", "image/png"
    elseif b:sub(1, 3) == "\255\216\255" then
        return "jpg", "image/jpeg"
    elseif b:sub(1, 6) == "GIF87a" or b:sub(1, 6) == "GIF89a" then
        return "gif", "image/gif"
    elseif b:sub(1, 4) == "RIFF" and b:sub(9, 12) == "WEBP" then
        return "webp", "image/webp"
    end
    local head = b:sub(1, 4096):lower():gsub("^\239\187\191", "")
    if head:match("^%s*<") and head:find("<svg", 1, true) and not head:find("<html", 1, true) then
        return "svg", "image/svg+xml"
    end
end

-- The bytes of a data: URI, or nil when they are too many.
local function data_uri(url)
    local meta, payload = url:match("^[^,]*:([^,]*),(.*)$")
    if not meta or #payload > 2 * Epub.MAX_IMAGE_BYTES then
        return nil
    end
    payload = require("util").urlDecode(payload)
    return meta:lower():find(";base64", 1, true) and require("ffi/sha2").base64_to_bin(payload) or payload
end

local function present(v)
    return v and v:match("%S") and v or nil
end

-- The block before the article. `titled`: the article starts with its own
-- heading that is the title, so the block does not show it twice.
local function head_block(doc, titled)
    local parts = { '<div class="rl-head" id="rl-top">\n' }
    if not titled then
        parts[#parts + 1] = '<h1 class="rl-title">' .. escape(doc.title) .. "</h1>\n"
    end
    local author, site = present(doc.author), present(doc.site_name)
    if author or site then
        parts[#parts + 1] = '<p class="rl-byline">'
            .. escape(author and site and author .. " \194\183 " .. site or author or site) .. "</p>\n"
    end
    local url = escape(doc.source_url)
    parts[#parts + 1] = '<p class="rl-source"><a href="' .. url .. '">' .. url .. "</a></p>\n"
    parts[#parts + 1] = '</div>\n<hr class="rl-sep"/>\n'
    return table.concat(parts)
end

local function content_document(doc, body, titled)
    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">\n',
        "<head>\n<title>", escape(doc.title), "</title>\n",
        '<link rel="stylesheet" type="text/css" href="style.css"/>\n</head>\n<body>\n',
        head_block(doc, titled),
        '<div class="rl-article">\n', body, "\n</div>\n</body>\n</html>\n",
    })
end

local function opf(doc, files)
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">\n',
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">\n',
        "    <dc:title>", escape(doc.title), "</dc:title>\n",
        '    <dc:identifier id="bookid">readlater:', escape(doc.id), "</dc:identifier>\n",
        "    <dc:source>", escape(doc.source_url), "</dc:source>\n",
        present(doc.author) and '    <dc:creator opf:role="aut">' .. escape(doc.author) .. "</dc:creator>\n" or "",
        present(doc.site_name) and "    <dc:publisher>" .. escape(doc.site_name) .. "</dc:publisher>\n" or "",
        "    <dc:language>en</dc:language>\n  </metadata>\n  <manifest>\n",
        '    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>\n',
        '    <item id="content" href="content.xhtml" media-type="application/xhtml+xml"/>\n',
        '    <item id="css" href="style.css" media-type="text/css"/>\n',
    }
    for _, f in ipairs(files) do
        parts[#parts + 1] = string.format('    <item id="%s" href="%s" media-type="%s"/>\n', f.id, f.name, f.media_type)
    end
    parts[#parts + 1] = '  </manifest>\n  <spine toc="ncx">\n    <itemref idref="content"/>\n  </spine>\n</package>\n'
    return table.concat(parts)
end

local function ncx(doc, headings)
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n',
        '  <head>\n    <meta name="dtb:uid" content="readlater:', escape(doc.id), '"/>\n  </head>\n',
        "  <docTitle><text>", escape(doc.title), "</text></docTitle>\n  <navMap>\n",
    }
    local n = 0
    local function entry(id, label)
        n = n + 1
        parts[#parts + 1] = string.format(
            '    <navPoint id="nav%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="content.xhtml#%s"/></navPoint>\n',
            n, n, escape(label), escape(id))
    end
    entry("rl-top", doc.title)
    for _, h in ipairs(headings) do
        -- One that only repeats the title is the entry above.
        if h.label ~= doc.title then
            entry(h.id, h.label)
        end
    end
    parts[#parts + 1] = "  </navMap>\n</ncx>\n"
    return table.concat(parts)
end

-- The zip file at `path`, open for writing: add(name, bytes, store), which
-- raises why it cannot, and close.
local function open_zip(path)
    local zip = require("ffi/archiver").Writer:new{}
    local function check(ok)
        if not ok then
            error({ kind = "write", error = "cannot write " .. path .. ": " .. tostring(zip.err) }, 0)
        end
    end
    check(zip:open(path, "epub"))
    return {
        add = function(name, bytes, store)
            check(zip:setZipCompression(store and "store" or "deflate"))
            -- Always the same time, so an article that comes back is the same
            -- file, and what other plugins keep about it by its checksum
            -- still fits.
            check(zip:addFileFromMemory(name, bytes, 946684800))
        end,
        close = function() zip:close() end,
    }
end

-- Whether the zip file ends as one: a full disk may only show at the end.
local function is_whole(path)
    local f = io.open(path, "rb")
    local whole = f and f:seek("end", -22) and f:read(4) == "PK\5\6"
    if f then
        f:close()
    end
    return whole
end

local function write_epub(doc, zip)
    zip.add("mimetype", "application/epub+zip", true)
    zip.add("META-INF/container.xml", CONTAINER)
    zip.add("style.css", STYLESHEET)

    local article = Epub.rewrite(doc.html)
    -- Each URL is fetched once: its file, or false. Also the ones that failed
    -- count for MAX_IMAGES: each of those can take half a minute.
    local got, tried, files, total = {}, 0, {}, 0
    local function get(url)
        tried = tried + 1
        if tried > Epub.MAX_IMAGES then
            return false
        end
        local body
        if url:match("^[dD][aA][tT][aA]:") then
            body = data_uri(url)
        else
            body = doc.fetch(url, Epub.MAX_IMAGE_BYTES)
        end
        local ext, media_type = sniff(body or "")
        if not ext or #body > Epub.MAX_IMAGE_BYTES or total + #body > Epub.MAX_TOTAL_BYTES then
            return false
        end
        total = total + #body
        local id = string.format("img%03d", #files + 1)
        local file = { id = id, name = "images/" .. id .. "." .. ext, media_type = media_type }
        zip.add(file.name, body, ext ~= "svg")
        files[#files + 1] = file
        return file
    end
    for i, p in ipairs(article.pictures) do
        if doc.progress(i, #article.pictures) == false then
            error({ kind = "cancelled" }, 0)
        end
        if got[p.url] == nil then
            got[p.url] = get(p.url)
        end
        local file = got[p.url]
        if file then
            article.pieces[p.slot] = '<img src="' .. file.name .. '"' .. p.attrs .. "/>"
        else
            local alt = present(p.alt)
            article.pieces[p.slot] = '<span class="rl-missing">['
                .. (alt and "Picture: " .. alt:gsub("[<>]", ESCAPES) or "Picture") .. "]</span>"
        end
    end

    local first = article.headings[1]
    zip.add("content.xhtml", content_document(doc, table.concat(article.pieces), first ~= nil and first.label == doc.title))
    zip.add("content.opf", opf(doc, files))
    zip.add("toc.ncx", ncx(doc, article.headings))
end

--[[
Builds the EPUB of one article. doc:
  html, id, title, source_url, author, site_name (the last two optional)
  out_path               where it goes, once it is whole
  fetch(url, max_bytes)  a picture's bytes, or nil
  progress(i, count)     before each picture; false cancels
A picture that could not be had shows as its alt text in brackets. Returns
{ ok = true }, or { ok = false, kind = "cancelled", "write" or "error",
error }; then no file is left.
]]
function Epub.build(doc)
    local part = doc.out_path .. ".part"
    local zip
    local ok, err = pcall(function()
        zip = open_zip(part)
        write_epub(doc, zip)
    end)
    if zip then
        zip.close()
    end
    if ok and not is_whole(part) then
        ok, err = false, { kind = "write", error = part .. " is not whole" }
    end
    if ok then
        ok, err = os.rename(part, doc.out_path)
        err = { kind = "write", error = err }
    end
    if ok then
        return { ok = true }
    end
    os.remove(part)
    err = type(err) == "table" and err or { kind = "error", error = tostring(err) }
    err.ok = false
    return err
end

return Epub
