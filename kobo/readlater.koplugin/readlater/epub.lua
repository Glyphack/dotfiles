--[[
Turns one article into one EPUB file that KOReader's crengine opens: its
HTML with a short head block (title, author and site, the source link) in one
content document, its pictures as separate files next to it, and a table of
contents from the article's h1 to h3.

The text is never changed: the owner highlights text in KOReader and the
plugin sends that passage to Obsidian, which must find it in its own copy. So the HTML is not processed with substitutions over the
whole string. rewrite() walks it once with a small tolerant scanner that
knows tags, comments, CDATA and quoted attribute values, and copies every
byte of text through as it is: entities stay entities, whitespace stays.
Only tags are rewritten, and only so that crengine reads the document
the way a browser would:

- crengine reads the content documents of an EPUB with its XML parser,
  which does not know HTML's rules for elements left open (a <p> without
  </p> would swallow the rest of the article, an <img> without the slash
  would hold the text after it). KOReader's news downloader runs
  cre.getBalancedHTML over its pages for this reason, but that writes the
  document out again from crengine's tree, text included. Here the scanner
  balances the tags itself instead: void elements are closed (<br/>),
  the end tags HTML implies are written out (a new <p> or <li> closes the
  open one, a block end tag closes what is open inside it), a stray end
  tag is dropped, and everything still open is closed at the end.
- Attributes are written quoted, once each, with " < > in their values
  escaped; names XML does not allow are dropped.
- script, style, iframe, noscript, form, object, embed (and template,
  textarea, head) are removed with their content; html and body tags,
  comments, doctypes and processing instructions are dropped. Everything
  else stays. CDATA sections are copied as they are.
- A "<" that starts no tag is written as &lt;, which shows the same
  character; it is the only change at a text position.
- Every picture (img src and its lazy-loading variants, srcset, the
  sources of a picture element) becomes a file in images/, named
  imgNNN.ext by the type its first bytes show; a picture that could not be
  had is shown as its alt text in brackets, never as a broken link. Links
  relative to the article become absolute. Headings h1 to h3 without an id
  get one, for the table of contents.

A built EPUB is never rebuilt, because KOReader's highlight positions depend
on its structure: one content document in one spine item.

The pictures are fetched one after the other through the caller's fetch
and each is added to the zip as soon as it arrives, so only one picture
is held in memory at a time. Each URL is fetched once.

Everything from outside comes in as arguments to build(), so tests pass
fakes: fetch, zip (KOReader's writer through koreader_zip()), fs, progress.
]]

local Epub = {}

-- Defaults for build's limits: pictures in one EPUB, bytes of one picture,
-- bytes of all pictures together.
Epub.LIMITS = {
    max_images = 150,
    max_image_bytes = 5 * 1024 * 1024,
    max_total_bytes = 30 * 1024 * 1024,
}
-- The width in pixels a srcset candidate is picked for (the nearest).
Epub.TARGET_WIDTH = 1200
-- Entry names in the EPUB.
Epub.CONTENT = "content.xhtml"
Epub.STYLE = "style.css"

Epub.STYLESHEET = [[
img { max-width: 100%; height: auto; }
svg { max-width: 100%; }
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

local byte, char, sub, find = string.byte, string.char, string.sub, string.find
local floor = math.floor

local function set(list)
    local s = {}
    for _, v in ipairs(list) do
        s[v] = true
    end
    return s
end

local function failure(kind, err)
    return { ok = false, kind = kind, error = err }
end

-- Elements ------------------------------------------------------------

-- Never have content: written as <name/>.
local VOID = set{ "area", "base", "br", "col", "embed", "hr", "img", "input", "keygen",
    "link", "meta", "param", "source", "track", "wbr", "basefont", "bgsound", "frame" }
-- Raw text in HTML (their content is not markup): removed up to their end tag.
local RAW_DROP = set{ "script", "style", "noscript", "iframe", "textarea", "xmp",
    "noembed", "noframes", "title" }
-- Removed with everything inside, counting nested ones.
local NESTED_DROP = set{ "form", "object", "template", "head", "applet" }
-- Removed, they have no content.
local VOID_DROP = set{ "embed", "link", "meta", "base", "param", "source", "track",
    "frame", "basefont", "bgsound", "keygen" }
-- Their tags go, their content stays.
local UNWRAP = set{ "html", "body", "frameset" }

-- HTML's "special" elements, which an end tag of an inline element does
-- not reach across.
local SPECIAL = set{ "address", "applet", "area", "article", "aside", "base", "basefont",
    "bgsound", "blockquote", "body", "br", "button", "caption", "center", "col", "colgroup",
    "dd", "details", "dir", "div", "dl", "dt", "embed", "fieldset", "figcaption", "figure",
    "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head",
    "header", "hgroup", "hr", "html", "iframe", "img", "input", "keygen", "li", "link",
    "listing", "main", "marquee", "menu", "meta", "nav", "noembed", "noframes", "object",
    "ol", "p", "param", "plaintext", "pre", "script", "search", "section", "select",
    "source", "style", "summary", "table", "tbody", "td", "template", "textarea", "tfoot",
    "th", "thead", "title", "tr", "track", "ul", "wbr", "xmp", "svg", "math" }

-- Scope boundaries: an implied or explicit end does not cross them.
local SCOPE = set{ "applet", "caption", "html", "table", "td", "th", "marquee", "object",
    "template", "svg", "math" }
local BUTTON_SCOPE = set{ "applet", "caption", "html", "table", "td", "th", "marquee",
    "object", "template", "svg", "math", "button" }
local LIST_SCOPE = set{ "applet", "caption", "html", "table", "td", "th", "marquee",
    "object", "template", "svg", "math", "ol", "ul" }
-- Where a new li, dd or dt stops looking for the one it closes.
local ITEM_STOPS = {}
for k in pairs(SPECIAL) do
    ITEM_STOPS[k] = true
end
ITEM_STOPS.address, ITEM_STOPS.div, ITEM_STOPS.p = nil, nil, nil

-- Start tags that close an open p.
local CLOSES_P = set{ "address", "article", "aside", "blockquote", "center", "details",
    "dialog", "dir", "div", "dl", "fieldset", "figcaption", "figure", "footer", "header",
    "hgroup", "main", "menu", "nav", "ol", "p", "search", "section", "summary", "ul",
    "h1", "h2", "h3", "h4", "h5", "h6", "pre", "listing", "table", "hr", "li", "dd", "dt" }
local HEADINGS = set{ "h1", "h2", "h3", "h4", "h5", "h6" }
local TOC_LEVEL = { h1 = 1, h2 = 2, h3 = 3 }

-- Start tags that close an open element of `targets`, looking down the
-- stack until one of `stops`.
local IMPLIED = {
    li = { targets = set{ "li" }, stops = ITEM_STOPS },
    dd = { targets = set{ "dd", "dt" }, stops = ITEM_STOPS },
    dt = { targets = set{ "dd", "dt" }, stops = ITEM_STOPS },
    td = { targets = set{ "td", "th" }, stops = set{ "tr", "table", "tbody", "thead", "tfoot", "html" } },
    th = { targets = set{ "td", "th" }, stops = set{ "tr", "table", "tbody", "thead", "tfoot", "html" } },
    tr = { targets = set{ "tr" }, stops = set{ "table", "tbody", "thead", "tfoot", "html" } },
    tbody = { targets = set{ "thead", "tbody", "tfoot", "tr" }, stops = set{ "table", "html" } },
    thead = { targets = set{ "thead", "tbody", "tfoot", "tr" }, stops = set{ "table", "html" } },
    tfoot = { targets = set{ "thead", "tbody", "tfoot", "tr" }, stops = set{ "table", "html" } },
    option = { targets = set{ "option" }, stops = set{ "select", "optgroup", "datalist", "html" } },
    optgroup = { targets = set{ "optgroup", "option" }, stops = set{ "select", "html" } },
    rt = { targets = set{ "rt", "rp", "rb" }, stops = set{ "ruby", "html" } },
    rp = { targets = set{ "rt", "rp", "rb" }, stops = set{ "ruby", "html" } },
    rb = { targets = set{ "rt", "rp", "rb", "rtc" }, stops = set{ "ruby", "html" } },
    a = { targets = set{ "a" }, stops = SCOPE },
}

-- Where an end tag stops looking for its element.
local TABLE_PART_STOPS = set{ "table", "html", "template" }
local END_STOPS = {
    table = set{ "html", "template" },
    td = TABLE_PART_STOPS, th = TABLE_PART_STOPS, tr = TABLE_PART_STOPS,
    tbody = TABLE_PART_STOPS, thead = TABLE_PART_STOPS, tfoot = TABLE_PART_STOPS,
    caption = TABLE_PART_STOPS,
    li = LIST_SCOPE,
}

-- Strings ---------------------------------------------------------------

-- Plain text (a title, a URL) into XML text or an attribute value.
local XML_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
local function xml_escape(s)
    return (tostring(s):gsub('[&<>"]', XML_ESCAPES))
end
Epub.xml_escape = xml_escape

local function utf8_char(cp)
    if cp < 0x80 then
        return char(cp)
    elseif cp < 0x800 then
        return char(0xC0 + floor(cp / 64), 0x80 + cp % 64)
    elseif cp < 0x10000 then
        return char(0xE0 + floor(cp / 4096), 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
    elseif cp < 0x110000 then
        return char(0xF0 + floor(cp / 262144), 0x80 + floor(cp / 4096) % 64,
            0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return "\239\191\189"
end

local NAMED = {
    amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160",
    ndash = "\226\128\147", hellip = "\226\128\166", lsquo = "\226\128\152",
    rsquo = "\226\128\153", ldquo = "\226\128\156", rdquo = "\226\128\157",
    copy = "\194\169", reg = "\194\174", middot = "\194\183", laquo = "\194\171",
    raquo = "\194\187", shy = "",
}

-- Decodes character references in an attribute value or a heading's
-- text, for the values the plugin uses itself (a picture's URL, a table of
-- contents label). Never applied to the article's text.
local function decode_entities(s)
    if not find(s, "&", 1, true) then
        return s
    end
    return (s:gsub("&(#?)([%w]+);?", function(hash, name)
        if hash == "#" then
            local cp
            if name:match("^[xX]%x+$") then
                cp = tonumber(name:sub(2), 16)
            elseif name:match("^%d+$") then
                cp = tonumber(name)
            end
            if cp then
                return utf8_char(cp)
            end
            return nil
        end
        return NAMED[name]
    end))
end
Epub.decode_entities = decode_entities

-- An attribute value as the source had it (entities and all) into a
-- double quoted value.
local function attr_value(v)
    if find(v, '[<>"]') then
        v = v:gsub('[<>"]', { ['"'] = "&quot;", ["<"] = "&lt;", [">"] = "&gt;" })
    end
    return v
end

-- URLs ------------------------------------------------------------------

local function remove_dots(path)
    if not find(path, "/.", 1, true) then
        return path
    end
    local segs = {}
    for seg in (path .. "/"):gmatch("([^/]*)/") do
        segs[#segs + 1] = seg
    end
    local out = { "" }
    for i = 2, #segs do
        local seg = segs[i]
        if seg == ".." then
            if #out > 1 then
                out[#out] = nil
            end
        elseif seg ~= "." then
            out[#out + 1] = seg
        end
        if (seg == ".." or seg == ".") and i == #segs then
            out[#out + 1] = ""
        end
    end
    if #out == 1 then
        return "/"
    end
    return table.concat(out, "/")
end

-- Resolves `ref` against the article's URL. Returns the absolute URL
-- without its fragment, or nil when there is none to be had.
local function resolve(base, ref)
    ref = ref:match("^%s*(.-)%s*$"):gsub("#.*$", "")
    if ref:match("^[%a][%w+.%-]*:") then
        return ref
    end
    if not base then
        return nil
    end
    local scheme, authority, path, query = base:match("^([%a][%w+.%-]*)://([^/?#]*)([^?#]*)(%??[^#]*)")
    if not scheme then
        return nil
    end
    if path == "" then
        path = "/"
    end
    if ref:sub(1, 2) == "//" then
        return scheme .. ":" .. ref
    end
    local origin = scheme .. "://" .. authority
    if ref == "" then
        return origin .. path .. query
    end
    if ref:sub(1, 1) == "?" then
        return origin .. path .. ref
    end
    local rpath, rquery = ref:match("^([^?]*)(.*)$")
    if rpath:sub(1, 1) ~= "/" then
        rpath = (path:match("^(.*/)") or "/") .. rpath
    end
    return origin .. remove_dots(rpath) .. rquery
end
Epub.resolve = resolve

-- The candidates of a srcset: { url, w, x } each, w or x nil when the
-- candidate has no such descriptor. URLs may hold commas; a candidate
-- ends at the first comma after its URL (the HTML rule).
local function parse_srcset(s)
    local out = {}
    if not s then
        return out
    end
    s = decode_entities(s)
    local pos, n = 1, #s
    while pos <= n do
        local _, e = find(s, "^[%s,]*", pos)
        pos = e + 1
        if pos > n then
            break
        end
        local us, ue = find(s, "^%S+", pos)
        local url = sub(s, us, ue)
        pos = ue + 1
        local desc = ""
        if url:sub(-1) == "," then
            url = url:gsub(",+$", "")
        else
            local comma = find(s, ",", pos, true) or (n + 1)
            desc = sub(s, pos, comma - 1)
            pos = comma + 1
        end
        local c = { url = url }
        for d in desc:gmatch("%S+") do
            local num, unit = d:match("^([%d.]+)([wxh])$")
            if unit == "w" then
                c.w = tonumber(num)
            elseif unit == "x" then
                c.x = tonumber(num)
            end
        end
        if url ~= "" then
            out[#out + 1] = c
        end
    end
    return out
end
Epub.parse_srcset = parse_srcset

-- Pictures --------------------------------------------------------------

-- The type of a picture by its first bytes: extension and media type, or
-- nil for anything else.
local function sniff(b)
    if sub(b, 1, 8) == "\137PNG\r\n\26\n" then
        return "png", "image/png"
    elseif sub(b, 1, 3) == "\255\216\255" then
        return "jpg", "image/jpeg"
    elseif sub(b, 1, 6) == "GIF87a" or sub(b, 1, 6) == "GIF89a" then
        return "gif", "image/gif"
    elseif sub(b, 1, 4) == "RIFF" and sub(b, 9, 12) == "WEBP" then
        return "webp", "image/webp"
    end
    local head = sub(b, 1, 4096):lower()
    if sub(head, 1, 3) == "\239\187\191" then
        head = sub(head, 4)
    end
    if head:match("^%s*<") and find(head, "<svg", 1, true) and not find(head, "<html", 1, true) then
        return "svg", "image/svg+xml"
    end
    return nil
end
Epub.sniff = sniff

local B64 = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do
        B64[byte(alphabet, i)] = i - 1
    end
    B64[byte("-")], B64[byte("_")] = 62, 63
end

local function base64_decode(s)
    s = s:gsub("[^%w%+/%-_]", "")
    local out, n = {}, #s
    local full = n - n % 4
    for i = 1, full, 4 do
        local a, b, c, d = byte(s, i, i + 3)
        local v = B64[a] * 262144 + B64[b] * 4096 + B64[c] * 64 + B64[d]
        out[#out + 1] = char(floor(v / 65536), floor(v / 256) % 256, v % 256)
    end
    local rest = n - full
    if rest >= 2 then
        local a, b, c = byte(s, full + 1, full + 3)
        local v = B64[a] * 262144 + B64[b] * 4096 + (c and B64[c] * 64 or 0)
        out[#out + 1] = char(floor(v / 65536))
        if rest == 3 then
            out[#out + 1] = char(floor(v / 256) % 256)
        end
    end
    return table.concat(out)
end

-- The bytes of a data: URI, or nil and why. `max_bytes` is checked before
-- decoding.
local function data_uri(url, max_bytes)
    local meta, payload = url:match("^[dD][aA][tT][aA]:([^,]*),(.*)$")
    if not meta then
        return nil, "not a data URI"
    end
    local is_base64 = meta:lower():find(";base64", 1, true) ~= nil
    local size = is_base64 and floor(#payload * 3 / 4) or #payload
    if size > max_bytes then
        return nil, "too large"
    end
    if is_base64 then
        return base64_decode(payload:gsub("%%(%x%x)", function(h) return char(tonumber(h, 16)) end))
    end
    return (payload:gsub("%%(%x%x)", function(h) return char(tonumber(h, 16)) end))
end

-- Picture types a <source type="..."> may announce for it to be used.
local SOURCE_TYPES = set{ "image/jpeg", "image/jpg", "image/png", "image/gif", "image/webp", "image/svg+xml" }
-- Attributes that hold a lazy-loaded picture's real URL, before src.
local LAZY_SRC = { "data-src", "data-lazy-src", "data-original", "data-lazy", "data-url",
    "data-hi-res-src", "data-full-src" }
local LAZY_SRCSET = { "data-srcset", "data-lazy-srcset" }
-- Attributes of an img that do not go into the EPUB: its sources, its
-- size (the stylesheet fits it to the page) and every data- attribute.
local IMG_SKIP = set{ "src", "srcset", "sizes", "width", "height", "loading", "decoding" }
local function img_drop(key)
    return IMG_SKIP[key] or key:match("^data%-") ~= nil
end

-- The URLs to try for one picture, best first: the srcset candidate
-- nearest to TARGET_WIDTH, else the img's own (lazy) src, else the
-- largest density candidate; the img's src after it as a fallback.
local function picture_urls(attr, sources, base)
    local candidates = {}
    for _, c in ipairs(sources or {}) do
        candidates[#candidates + 1] = c
    end
    for _, name in ipairs({ "srcset", LAZY_SRCSET[1], LAZY_SRCSET[2] }) do
        for _, c in ipairs(parse_srcset(attr[name])) do
            candidates[#candidates + 1] = c
        end
    end
    local by_width, by_density
    for _, c in ipairs(candidates) do
        if c.w then
            if not by_width or math.abs(c.w - Epub.TARGET_WIDTH) < math.abs(by_width.w - Epub.TARGET_WIDTH)
                or (math.abs(c.w - Epub.TARGET_WIDTH) == math.abs(by_width.w - Epub.TARGET_WIDTH) and c.w > by_width.w) then
                by_width = c
            end
        elseif not by_density or (c.x or 1) > (by_density.x or 1) then
            by_density = c
        end
    end
    local src
    for _, name in ipairs(LAZY_SRC) do
        if attr[name] and attr[name]:match("%S") then
            src = decode_entities(attr[name])
            break
        end
    end
    if not src and attr.src and attr.src:match("%S") then
        src = decode_entities(attr.src)
    end
    local urls, seen = {}, {}
    local function add(u)
        if not u then
            return
        end
        u = resolve(base, u)
        if u and u ~= "" and not seen[u] and not u:match("^about:") then
            seen[u] = true
            urls[#urls + 1] = u
        end
    end
    add(by_width and by_width.url or src or (by_density and by_density.url))
    add(src)
    return urls
end

-- The scanner -----------------------------------------------------------

local function is_letter(c)
    return c and ((c >= 65 and c <= 90) or (c >= 97 and c <= 122))
end

-- Reads the attributes of a tag from `pos` (just after its name) to its
-- ">". Returns the list of { name, value } (value nil for a bare name), true
-- when the tag ends in "/>", and the position of ">", or nil when the
-- input ends first.
local function read_attributes(s, pos, n)
    local attrs = {}
    while true do
        local start = pos
        local _, e = find(s, "^[%s/]*", pos)
        pos = e + 1
        if pos > n then
            return attrs, false, nil
        end
        local c = byte(s, pos)
        if c == 62 then -- ">"
            return attrs, pos > start and byte(s, pos - 1) == 47, pos
        end
        local ns, ne = find(s, "^=?[^%s/>=]*", pos)
        local name = sub(s, ns, ne)
        pos = ne + 1
        local value
        local _, eq = find(s, "^%s*=%s*", pos)
        if eq then
            pos = eq + 1
            local q = byte(s, pos)
            if q == 34 or q == 39 then
                local close = find(s, q == 34 and '"' or "'", pos + 1, true)
                if not close then
                    return attrs, false, nil
                end
                value = sub(s, pos + 1, close - 1)
                pos = close + 1
            else
                local vs, ve = find(s, "^[^%s>]*", pos)
                value = sub(s, vs, ve)
                pos = ve + 1
            end
        end
        attrs[#attrs + 1] = { name = name, value = value }
    end
end

--[[
Rewrites an article's HTML (see the top). Returns
  pieces    the output, a list of strings, with `false` at each picture's
            place (filled in by build)
  pictures  { slot, urls, alt, attrs } for each img, in order: slot is the
            index in pieces, attrs the img's tag without its src
  headings  { id, level, label } for each h1 to h3, label as plain text
]]
function Epub.rewrite(html, base)
    local s, n = html, #html
    local lower -- the lowercase copy, made the first time a raw text element needs it
    local out = {}
    local pictures, headings = {}, {}
    local stack, names = {}, {} -- lowercase names, and names as written
    local foreign = 0 -- open svg and math elements
    local skip, skip_name = 0, nil
    local sources -- srcset candidates of the open picture element
    local heading, heading_depth -- the open h1 to h3 and its stack depth
    local heading_count = 0

    local function emit(x)
        out[#out + 1] = x
    end

    local function pop()
        local depth = #stack
        local lname = stack[depth]
        emit("</" .. names[depth] .. ">")
        stack[depth], names[depth] = nil, nil
        if lname == "svg" or lname == "math" then
            foreign = foreign - 1
        elseif lname == "picture" then
            sources = nil
        end
        if heading and depth == heading_depth then
            local label = decode_entities(table.concat(heading.text)):gsub("%s+", " "):match("^ ?(.-) ?$")
            if label ~= "" then
                headings[#headings + 1] = { id = heading.id, level = heading.level, label = label }
            end
            heading, heading_depth = nil, nil
        end
    end

    local function close_to(index)
        while #stack >= index do
            pop()
        end
    end

    -- The depth of the nearest open element of `targets` above any of
    -- `stops`, or nil.
    local function find_open(targets, stops)
        for i = #stack, 1, -1 do
            local name = stack[i]
            if targets[name] then
                return i
            end
            if stops[name] then
                return nil
            end
        end
        return nil
    end

    local function text(t)
        if skip == 0 then
            emit(t)
            if heading then
                heading.text[#heading.text + 1] = t
            end
        end
    end

    -- The attributes for the output, written once each with valid names;
    -- drop(lowercase name) is true for attributes left out. Returns the string and a table of
    -- the values by lowercase name.
    local function attributes(attrs, keep_case, drop)
        local parts, seen = {}, {}
        for _, a in ipairs(attrs) do
            local name = keep_case and a.name or a.name:lower()
            local key = a.name:lower()
            if not seen[key] and name:match("^[%a_:][%w_:%.%-]*$") then
                seen[key] = a.value or ""
                if not (drop and drop(key)) then
                    parts[#parts + 1] = " " .. name .. '="' .. attr_value(a.value or name) .. '"'
                end
            end
        end
        return table.concat(parts), seen
    end

    local function start_tag(lname, name, attrs, self_closing)
        if skip > 0 then
            if lname == skip_name then
                skip = skip + 1
            end
            return
        end
        if NESTED_DROP[lname] then
            skip, skip_name = 1, lname
            return
        end
        if lname == "source" and sources then
            local _, attr = attributes(attrs)
            local t = attr.type and attr.type:lower():match("^%s*([^;%s]+)")
            if not t or SOURCE_TYPES[t] then
                for _, c in ipairs(parse_srcset(attr.srcset or attr["data-srcset"] or attr.src)) do
                    sources[#sources + 1] = c
                end
            end
            return
        end
        if VOID_DROP[lname] or UNWRAP[lname] then
            return
        end
        if foreign == 0 then
            if CLOSES_P[lname] then
                local i = find_open({ p = true }, BUTTON_SCOPE)
                if i then
                    close_to(i)
                end
            end
            if HEADINGS[lname] and HEADINGS[stack[#stack]] then
                close_to(#stack)
            end
            local rule = IMPLIED[lname]
            if rule then
                local i = find_open(rule.targets, rule.stops)
                if i then
                    close_to(i)
                end
            end
        end
        if lname == "img" and foreign == 0 then
            local kept, attr = attributes(attrs, false, img_drop)
            pictures[#pictures + 1] = {
                slot = #out + 1,
                urls = picture_urls(attr, sources, base),
                alt = attr.alt,
                attrs = kept,
            }
            emit(false)
            return
        end
        local keep_case = foreign > 0 or lname == "svg" or lname == "math"
        local out_name = keep_case and name or lname
        local attr_text, attr = attributes(attrs, keep_case)
        if lname == "a" and attr.href and foreign == 0 then
            local href = decode_entities(attr.href)
            if not href:match("^%s*#") and not href:match("^%s*[%a][%w+.%-]*:") then
                local absolute = resolve(base, href)
                if absolute then
                    local rewritten = {}
                    for _, a in ipairs(attrs) do
                        if a.name:lower() == "href" then
                            rewritten[#rewritten + 1] = { name = "href", value = xml_escape(absolute) }
                        else
                            rewritten[#rewritten + 1] = a
                        end
                    end
                    attr_text = attributes(rewritten)
                end
            end
        end
        local level = foreign == 0 and TOC_LEVEL[lname]
        local id
        if level and not heading then
            id = attr.id
            if not id or id == "" then
                heading_count = heading_count + 1
                id = "rl-h" .. heading_count
                attr_text = attr_text .. ' id="' .. id .. '"'
            end
        end
        if VOID[lname] or (self_closing and foreign > 0) then
            emit("<" .. out_name .. attr_text .. "/>")
            return
        end
        emit("<" .. out_name .. attr_text .. ">")
        stack[#stack + 1], names[#names + 1] = lname, out_name
        if lname == "svg" or lname == "math" then
            foreign = foreign + 1
        elseif lname == "picture" then
            sources = {}
        end
        if level and not heading then
            heading = { id = decode_entities(id), level = level, text = {} }
            heading_depth = #stack
        end
    end

    local function end_tag(lname)
        if skip > 0 then
            if lname == skip_name then
                skip = skip - 1
            end
            return
        end
        if VOID[lname] or VOID_DROP[lname] or UNWRAP[lname] or NESTED_DROP[lname] then
            if lname == "br" then
                emit("<br/>")
            end
            return
        end
        local stops = END_STOPS[lname] or (SPECIAL[lname] and SCOPE) or SPECIAL
        if foreign > 0 then
            stops = {}
        end
        local i = find_open({ [lname] = true }, stops)
        if i then
            close_to(i)
        end
    end

    local pos = 1
    while pos <= n do
        local lt = find(s, "<", pos, true)
        if not lt then
            text(sub(s, pos))
            break
        end
        if lt > pos then
            text(sub(s, pos, lt - 1))
        end
        local c = byte(s, lt + 1)
        if is_letter(c) then
            local _, ne = find(s, "^[^%s/>]+", lt + 1)
            local name = sub(s, lt + 1, ne)
            local lname = name:lower()
            local attrs, self_closing, gt = read_attributes(s, ne + 1, n)
            if not gt then
                break -- a tag cut off at the end: HTML drops it too
            end
            pos = gt + 1
            if RAW_DROP[lname] then
                lower = lower or s:lower()
                local close = find(lower, "</" .. lname, pos, true)
                local close_gt = close and find(s, ">", close, true)
                pos = close_gt and close_gt + 1 or n + 1
            else
                start_tag(lname, name, attrs, self_closing)
            end
        elseif c == 47 then -- "/"
            local c2 = byte(s, lt + 2)
            if is_letter(c2) then
                local _, ne = find(s, "^[^%s/>]+", lt + 2)
                local lname = sub(s, lt + 2, ne):lower()
                local _, _, gt = read_attributes(s, ne + 1, n)
                if not gt then
                    break
                end
                pos = gt + 1
                end_tag(lname)
            else
                local gt = find(s, ">", lt + 2, true)
                pos = gt and gt + 1 or n + 1
            end
        elseif c == 33 then -- "!"
            if sub(s, lt, lt + 3) == "<!--" then
                local close = find(s, "-->", lt + 4, true)
                if sub(s, lt + 4, lt + 4) == ">" then
                    close = lt + 2
                elseif sub(s, lt + 4, lt + 5) == "->" then
                    close = lt + 3
                end
                pos = close and close + 3 or n + 1
            elseif sub(s, lt, lt + 8) == "<![CDATA[" then
                local close = find(s, "]]>", lt + 9, true)
                local stop = close and close + 2 or n
                if close then
                    text(sub(s, lt, stop))
                end
                pos = stop + 1
            else
                local gt = find(s, ">", lt + 2, true)
                pos = gt and gt + 1 or n + 1
            end
        elseif c == 63 then -- "?"
            local gt = find(s, ">", lt + 2, true)
            pos = gt and gt + 1 or n + 1
        else
            text("&lt;")
            pos = lt + 1
        end
    end
    close_to(1)
    return { pieces = out, pictures = pictures, headings = headings }
end

-- The EPUB --------------------------------------------------------------

local CONTAINER = [[<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
]]

local function present(v)
    return type(v) == "string" and v:match("%S") and v or nil
end

-- The block before the article: title, byline, source link. `titled`:
-- the article starts with its own heading that is the title, so the block
-- leaves the title to it instead of showing it twice.
local function head_block(doc, titled)
    local parts = { '<div class="rl-head" id="rl-top">\n' }
    if not titled then
        parts[#parts + 1] = '<h1 class="rl-title">' .. xml_escape(doc.title) .. "</h1>\n"
    end
    local byline = {}
    for _, v in ipairs({ present(doc.author), present(doc.site_name) }) do
        byline[#byline + 1] = xml_escape(v)
    end
    if #byline > 0 then
        parts[#parts + 1] = '<p class="rl-byline">' .. table.concat(byline, " \194\183 ") .. "</p>\n"
    end
    local url = present(doc.source_url)
    if url then
        parts[#parts + 1] = '<p class="rl-source"><a href="' .. xml_escape(url) .. '">' .. xml_escape(url) .. "</a></p>\n"
    end
    parts[#parts + 1] = #parts > 1 and '</div>\n<hr class="rl-sep"/>\n' or "</div>\n"
    return table.concat(parts)
end

-- Where the article is in the built document, as KOReader names places
-- (an xpointer): the second div of the body below, after the title block.
Epub.ARTICLE = "/body/DocFragment/body/div[2]"

local function content_document(doc, body, titled)
    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">\n',
        "<head>\n<title>", xml_escape(doc.title), "</title>\n",
        '<link rel="stylesheet" type="text/css" href="', Epub.STYLE, '"/>\n</head>\n<body>\n',
        head_block(doc, titled),
        '<div class="rl-article">\n', body, "\n</div>\n</body>\n</html>\n",
    })
end

local function opf(doc, files)
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">\n',
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">\n',
        "    <dc:title>", xml_escape(doc.title), "</dc:title>\n",
    }
    local function add(...)
        for _, v in ipairs({ ... }) do
            parts[#parts + 1] = v
        end
    end
    if present(doc.author) then
        add('    <dc:creator opf:role="aut">', xml_escape(doc.author), "</dc:creator>\n")
    end
    add('    <dc:identifier id="bookid">readlater:', xml_escape(doc.id), "</dc:identifier>\n")
    if present(doc.source_url) then
        add("    <dc:source>", xml_escape(doc.source_url), "</dc:source>\n")
    end
    if present(doc.site_name) then
        add("    <dc:publisher>", xml_escape(doc.site_name), "</dc:publisher>\n")
    end
    add("    <dc:language>en</dc:language>\n  </metadata>\n  <manifest>\n",
        '    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>\n',
        '    <item id="content" href="', Epub.CONTENT, '" media-type="application/xhtml+xml"/>\n',
        '    <item id="css" href="', Epub.STYLE, '" media-type="text/css"/>\n')
    for _, f in ipairs(files) do
        add('    <item id="', f.id, '" href="', f.name, '" media-type="', f.media_type, '"/>\n')
    end
    add("  </manifest>\n  <spine toc=\"ncx\">\n    <itemref idref=\"content\"/>\n  </spine>\n</package>\n")
    return table.concat(parts)
end

local function ncx(doc, headings)
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n',
        '  <head>\n    <meta name="dtb:uid" content="readlater:', xml_escape(doc.id), '"/>\n',
        '    <meta name="dtb:depth" content="1"/>\n',
        '    <meta name="dtb:totalPageCount" content="0"/>\n    <meta name="dtb:maxPageNumber" content="0"/>\n  </head>\n',
        "  <docTitle><text>", xml_escape(doc.title), "</text></docTitle>\n  <navMap>\n",
    }
    -- The head block is the title's entry; an article heading that only
    -- repeats the title would be a
    -- second entry for the same place.
    local entries = { { id = "rl-top", label = doc.title } }
    for _, h in ipairs(headings) do
        if h.label ~= doc.title then
            entries[#entries + 1] = h
        end
    end
    for i, e in ipairs(entries) do
        parts[#parts + 1] = string.format(
            '    <navPoint id="nav%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s#%s"/></navPoint>\n',
            i, i, xml_escape(e.label), Epub.CONTENT, xml_escape(e.id))
    end
    parts[#parts + 1] = "  </navMap>\n</ncx>\n"
    return table.concat(parts)
end

local function missing(alt)
    alt = alt and alt:match("^%s*(.-)%s*$") or ""
    return '<span class="rl-missing">[' .. (alt ~= "" and ("Picture: " .. attr_value(alt)) or "Picture") .. "]</span>"
end

-- Builds the EPUB into an open writer. Returns the result of build, or
-- throws only on a bug.
local function write_epub(args, writer, limits)
    local doc = {}
    for k, v in pairs(args) do
        doc[k] = v
    end
    doc.title = present(args.title) or "Untitled"
    doc.id = args.id ~= nil and tostring(args.id) or ""
    local function add(name, bytes, store)
        local ok, err = writer:add(name, bytes, store)
        if not ok then
            error({ write_error = tostring(err or ("cannot write " .. name)) })
        end
    end

    add("mimetype", "application/epub+zip", true)
    add("META-INF/container.xml", CONTAINER)
    add(Epub.STYLE, Epub.STYLESHEET)

    local result = Epub.rewrite(args.html, present(args.source_url))
    local pictures = result.pictures

    -- Each URL fetched once: url -> { file } or { failed = why }.
    local got = {}
    local files, total_bytes, tried = {}, 0, 0
    local function get(url)
        if got[url] then
            return got[url]
        end
        local r
        -- Also the ones that failed: each of those can take half a minute.
        if tried >= limits.max_images then
            r = { failed = "limit" }
        else
            tried = tried + 1
            local body, err
            if url:match("^[dD][aA][tT][aA]:") then
                body, err = data_uri(url, limits.max_image_bytes)
            else
                local ok, res = pcall(args.fetch, url, limits.max_image_bytes)
                if ok and type(res) == "table" and res.ok and type(res.body) == "string" then
                    body = res.body
                else
                    err = ok and type(res) == "table" and (res.error or res.kind) or tostring(res)
                end
            end
            local ext, media_type
            if body then
                ext, media_type = sniff(body)
            end
            if not body then
                r = { failed = err or "fetch" }
            elseif #body > limits.max_image_bytes then
                r = { failed = "too large" }
            elseif total_bytes + #body > limits.max_total_bytes then
                r = { failed = "total limit" }
            elseif not ext then
                r = { failed = "not a picture" }
            else
                local file = { id = string.format("img%03d", #files + 1), media_type = media_type }
                file.name = "images/" .. file.id .. "." .. ext
                add(file.name, body, ext ~= "svg")
                files[#files + 1] = file
                total_bytes = total_bytes + #body
                r = { file = file }
            end
        end
        got[url] = r
        return r
    end

    local total = #pictures
    local done = 0
    local function step()
        if args.progress and args.progress(done, total) == false then
            error({ cancelled = true })
        end
        done = done + 1
    end

    local embedded, skipped = 0, 0
    local pieces = result.pieces
    for _, p in ipairs(pictures) do
        step()
        local file
        for _, url in ipairs(p.urls) do
            file = get(url).file
            if file then
                break
            end
        end
        if file then
            embedded = embedded + 1
            pieces[p.slot] = '<img src="' .. file.name .. '"' .. p.attrs .. "/>"
        else
            skipped = skipped + 1
            pieces[p.slot] = missing(p.alt)
        end
    end
    if args.progress and args.progress(total, total) == false then
        error({ cancelled = true })
    end

    local first = result.headings[1]
    add(Epub.CONTENT, content_document(doc, table.concat(pieces), first ~= nil and first.label == doc.title))
    add("content.opf", opf(doc, files))
    add("toc.ncx", ncx(doc, result.headings))
    return { ok = true, images = embedded, skipped = skipped }
end

--[[
Builds the EPUB of one article. `args`:
  html, id, title, author, source_url, site_name
  out_path     the final path; written to out_path .. ".part", renamed at the end
  fetch(url, max_bytes)  -> { ok = true, body, content_type } or { ok = false, ... }
  zip(path)    -> writer with :add(name, bytes, store) and :close(), each
               returning true or nil and the error (koreader_zip())
  fs           { rename(a, b), remove(path) }
  limits       { max_images, max_image_bytes, max_total_bytes }, defaults in Epub.LIMITS
  progress(done, total)  optional, before each picture; false cancels
Returns { ok = true, images, skipped } (images embedded, pictures shown as
their alt text) or { ok = false, kind, error } with kind "no_content", "write", "cancelled" or "error". On
failure no file is left at out_path or the .part path.
]]
function Epub.build(args)
    if type(args.html) ~= "string" or not args.html:match("%S") then
        return failure("no_content", "the document has no HTML content")
    end
    local limits = {}
    for k, v in pairs(Epub.LIMITS) do
        limits[k] = (args.limits and args.limits[k]) or v
    end
    local part = args.out_path .. ".part"
    local writer, open_err = args.zip(part)
    if not writer then
        args.fs.remove(part)
        return failure("write", "cannot create " .. part .. ": " .. tostring(open_err))
    end
    local ok, res = pcall(write_epub, args, writer, limits)
    if not ok then
        writer:close()
        args.fs.remove(part)
        if type(res) == "table" and res.cancelled then
            return failure("cancelled", "cancelled")
        elseif type(res) == "table" and res.write_error then
            return failure("write", res.write_error)
        end
        return failure("error", tostring(res))
    end
    local closed, close_err = writer:close()
    if not closed then
        args.fs.remove(part)
        return failure("write", "cannot finish " .. part .. ": " .. tostring(close_err))
    end
    local renamed, rename_err = args.fs.rename(part, args.out_path)
    if not renamed then
        args.fs.remove(part)
        return failure("write", "cannot rename " .. part .. ": " .. tostring(rename_err))
    end
    return res
end

-- True when the file at `path` ends with a zip's end of central directory
-- record (this writer adds no zip comment): the archive was written whole.
local function zip_complete(path)
    local f = io.open(path, "rb")
    if not f then
        return nil, "cannot read " .. path
    end
    local ok = f:seek("end", -22) and f:read(4) == "PK\5\6"
    f:close()
    if not ok then
        return nil, "the archive is incomplete"
    end
    return true
end

--[[
The zip(path) function for build, with KOReader's writer: ffi/archiver
(libarchive, KOReader since 2024 and both master and v2026.07.1 here) or,
on an older KOReader, ffi/zipwriter. Returns nil and the reason when
neither is there.
]]
function Epub.koreader_zip()
    local has_archiver, Archiver = pcall(require, "ffi/archiver")
    if has_archiver and type(Archiver) == "table" and Archiver.Writer then
        return function(path)
            local w = Archiver.Writer:new{}
            if not w:open(path, "epub") then
                return nil, w.err or "cannot open"
            end
            -- Always the same time, so an article that comes back is the same
            -- file, and what other plugins keep about it by its checksum
            -- still fits.
            local mtime, mode, failed = 946684800, nil, nil
            return {
                add = function(_, name, bytes, store)
                    local want = store and "store" or "deflate"
                    if want ~= mode then
                        if not w:setZipCompression(want) then
                            failed = w.err or "cannot set compression"
                            return nil, failed
                        end
                        mode = want
                    end
                    if not w:addFileFromMemory(name, bytes, mtime) then
                        failed = w.err or ("cannot add " .. name)
                        return nil, failed
                    end
                    return true
                end,
                close = function()
                    w:close()
                    if failed then
                        return nil, failed
                    end
                    return zip_complete(path)
                end,
            }
        end
    end
    local has_zipwriter, ZipWriter = pcall(require, "ffi/zipwriter")
    if has_zipwriter and type(ZipWriter) == "table" then
        return function(path)
            local z = ZipWriter:new{}
            if not z:open(path) then
                return nil, "cannot open"
            end
            return {
                add = function(_, name, bytes, store)
                    z:add(name, bytes, store and true or false)
                    return true
                end,
                close = function()
                    z:close()
                    return zip_complete(path)
                end,
            }
        end
    end
    return nil, "KOReader has no zip writer (ffi/archiver or ffi/zipwriter)"
end

return Epub
