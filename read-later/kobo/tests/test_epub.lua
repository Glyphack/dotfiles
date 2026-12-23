local T = require("helper")
local Epub = require("readlater.epub")

local PNG = "\137PNG\r\n\26\n" .. string.rep("p", 100)
local JPEG = "\255\216\255\224" .. string.rep("j", 100)
local GIF = "GIF89a" .. string.rep("g", 50)
local WEBP = "RIFF\0\0\0\0WEBPVP8 " .. string.rep("w", 50)
local SVG = '<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>'

-- A file system: files[path] = the zip writer's entries.
local function fake_fs()
    local fs = { files = {} }
    function fs.rename(a, b)
        if fs.fail_rename then
            return nil, "rename refused"
        end
        if not fs.files[a] then
            return nil, "no such file"
        end
        fs.files[b], fs.files[a] = fs.files[a], nil
        return true
    end
    function fs.remove(path)
        fs.files[path] = nil
        return true
    end
    return fs
end

-- A zip writer that records its entries into fs; opts.fail_open,
-- opts.fail_add (an entry name), opts.fail_close.
local function fake_zip(fs, opts)
    opts = opts or {}
    return function(path)
        if opts.fail_open then
            return nil, "disk full"
        end
        local entries = {}
        fs.files[path] = entries
        local w = {}
        function w:add(name, bytes, store)
            if opts.fail_add and name:find(opts.fail_add, 1, true) then
                return nil, "disk full"
            end
            entries[#entries + 1] = { name = name, bytes = bytes, store = store and true or false }
            entries[name] = bytes
            return true
        end
        function w:close()
            if opts.fail_close then
                return nil, "disk full"
            end
            return true
        end
        return w
    end
end

-- A fetch that serves `web[url]` (a string, or a function returning the
-- result) and counts calls per URL.
local function fake_fetch(web)
    local calls = {}
    local function fetch(url)
        calls[url] = (calls[url] or 0) + 1
        local v = web[url]
        if type(v) == "function" then
            return v()
        elseif v then
            return { ok = true, body = v, content_type = "image/jpeg" }
        end
        return { ok = false, kind = "status", status = 404, error = "not found" }
    end
    return fetch, calls
end

local OUT = "/books/Read later/doc.epub"

local function build(html, opts)
    opts = opts or {}
    local fs = opts.fs or fake_fs()
    local fetch, calls = fake_fetch(opts.web or {})
    local args = {
        html = html,
        id = "01abc",
        title = opts.title or "A title",
        author = "Ann Author",
        source_url = opts.source_url or "https://example.com/posts/one.html",
        site_name = "Example",
        out_path = OUT,
        fetch = fetch,
        zip = fake_zip(fs, opts.zip),
        fs = fs,
        limits = opts.limits,
        progress = opts.progress,
    }
    local r = Epub.build(args)
    return r, fs.files[OUT], calls, fs
end

-- The article part of the content document.
local function article(entries)
    local c = entries[Epub.CONTENT]
    return c:match('<div class="rl%-article">\n(.*)\n</div>\n</body>')
end

-- The text of rewritten markup: everything outside tags, CDATA sections
-- as they are. The output writes > inside attribute values as &gt;, so a
-- tag ends at the first >.
local function text_of(s)
    local out, pos = {}, 1
    while true do
        local lt = s:find("<", pos, true)
        if not lt then
            out[#out + 1] = s:sub(pos)
            break
        end
        out[#out + 1] = s:sub(pos, lt - 1)
        if s:sub(lt, lt + 8) == "<![CDATA[" then
            local close = s:find("]]>", lt, true)
            out[#out + 1] = s:sub(lt, close + 2)
            pos = close + 3
        else
            pos = s:find(">", lt, true) + 1
        end
    end
    return table.concat(out)
end

local VOID = { br = true, img = true, hr = true, meta = true, link = true, input = true, wbr = true }

-- Checks that every tag of `s` is closed in order and void ones are
-- written "/>"; returns the list of start tag names.
local function check_balanced(s)
    local stack, starts, pos = {}, {}, 1
    while true do
        local lt = s:find("<", pos, true)
        if not lt then
            break
        end
        if s:sub(lt, lt + 8) == "<![CDATA[" then
            pos = s:find("]]>", lt, true) + 3
        elseif s:sub(lt, lt + 1) == "<?" then
            pos = s:find("?>", lt, true) + 2
        else
            local gt = s:find(">", lt, true)
            local tag = s:sub(lt, gt)
            pos = gt + 1
            local close = tag:match("^</([%w:%-]+)>$")
            if close then
                T.eq(stack[#stack], close, "end tag matches")
                stack[#stack] = nil
            else
                local name = tag:match("^<([%w:%-]+)")
                T.truthy(name, "a tag: " .. tag)
                starts[#starts + 1] = name
                if tag:sub(-2) ~= "/>" then
                    T.falsy(VOID[name], "void element closed: " .. tag)
                    stack[#stack + 1] = name
                end
                T.falsy(tag:find('="[^"]*<', 1), "no < in attributes: " .. tag)
            end
        end
    end
    T.eq(#stack, 0, "everything closed")
    return starts
end

-- The text pieces of the tricky article, and the article built from them
-- with markup between.
local PIECES = {
    "Use List&lt;T&gt; and write &amp;amp; for an ampersand.",
    "if (a &lt; b &amp;&amp; c &gt; d) { x = y; }\n    indented\tline\n",
    "  two  spaces, &nbsp;&#8230;&#x2026; &copy &unknown; AT&T ",
    "after the break",
    "first unclosed paragraph",
    "second paragraph & stray ampersand",
    "<![CDATA[ x < y && z ]]>",
    "item one",
    "item two",
    " tail text with > sign",
    "cell",
    "deep",
}
local TRICKY = table.concat({
    '<p class="a>b" title=\'x > "y"\' data-x="<b>" hidden>', PIECES[1], "</p>",
    "<pre><code>", PIECES[2], "</code></pre>",
    "<!-- a comment with <p>markup</p> and > signs -->",
    "<div><P CLASS=lead>", PIECES[3], "<br>", PIECES[4],
    "<p>", PIECES[5], "<p>", PIECES[6], "</div>",
    PIECES[7],
    "<ul><li>", PIECES[8], "<li>", PIECES[9], "</ul>",
    "<span>", PIECES[10],
    "<table><tr><td>", PIECES[11], "<td><em>", PIECES[12],
})

T.case("text and entities pass through byte for byte", function()
    local r, entries = build(TRICKY)
    T.truthy(r.ok, r.error)
    local body = article(entries)
    T.eq(text_of(body), table.concat(PIECES))
    for _, piece in ipairs(PIECES) do
        if not piece:find("CDATA", 1, true) then
            T.truthy(body:find(piece, 1, true), "piece kept as is: " .. piece)
        end
    end
end)

T.case("the rewritten markup is balanced and closes what HTML implies", function()
    local r, entries = build(TRICKY)
    T.truthy(r.ok, r.error)
    local body = article(entries)
    check_balanced(entries[Epub.CONTENT])
    T.truthy(body:find('<p class="a&gt;b" title="x &gt; &quot;y&quot;" data-x="&lt;b&gt;" hidden="hidden">', 1, true), body)
    T.truthy(body:find("<br/>", 1, true))
    T.truthy(body:find("first unclosed paragraph</p><p>", 1, true), "a new p closes the open one")
    T.truthy(body:find("item one</li><li>", 1, true), "a new li closes the open one")
    T.truthy(body:find("</p></div>", 1, true), "</div> closes the p inside it")
    T.truthy(body:find('<p class="lead">', 1, true), "names lowercased")
    T.falsy(body:find("comment", 1, true), "comments dropped")
end)

T.case("a < that starts no tag shows the same character", function()
    local r, entries = build("<p>1 < 2 and x<-y</p>")
    T.truthy(r.ok)
    T.eq(article(entries), "<p>1 &lt; 2 and x&lt;-y</p>")
end)

T.case("stray end tags are dropped and inline ends do not cross blocks", function()
    local r, entries = build("<div>a</span>b<span>c<p>d</span>e</p>f</div></div>g")
    T.truthy(r.ok)
    local body = article(entries)
    check_balanced(body)
    T.eq(text_of(body), "abcdefg")
end)

T.case("script, style and the other removed elements go with their content", function()
    local html = table.concat({
        "<html><head><title>T</title><style>p{}</style></head><body>",
        "<p>one</p>",
        "<script>var s = '</p><p>'; if (a<b) {}</script>",
        "<SCRIPT type=x>alert(1)</SCRIPT >",
        "<style>.x > .y { color: red }</style>",
        "<iframe src=x><p>frame</p></iframe>",
        "<noscript><img src=n.png></noscript>",
        "<form><form><input value=v></form><p>in form</p></form>",
        "<object data=x><object>inner</object><p>fallback</p></object>",
        "<embed src=x.swf>",
        "<template><p>tpl</p></template>",
        "<p>two</p></body></html>",
    })
    local r, entries = build(html)
    T.truthy(r.ok, r.error)
    T.eq(article(entries), "<p>one</p><p>two</p>")
end)

T.case("svg keeps its case and self-closing elements", function()
    local r, entries = build('<p>a</p><svg viewBox="0 0 1 1"><linearGradient id="g"/><path d="M0"/></svg><p>b</p>')
    T.truthy(r.ok)
    local body = article(entries)
    T.truthy(body:find('<svg viewBox="0 0 1 1"><linearGradient id="g"/><path d="M0"/></svg>', 1, true), body)
end)

T.case("pictures: src, lazy src, srcset, picture and source", function()
    local web = {
        ["https://example.com/posts/rel.png"] = PNG,
        ["https://cdn.example.com/lazy.jpg"] = JPEG,
        ["https://example.com/w1100.gif"] = GIF,
        ["https://example.com/w1600.gif"] = "never",
        ["https://example.com/plain.webp"] = WEBP,
        ["https://example.com/pic-1200.webp"] = WEBP .. "2",
        ["https://example.com/x2.png"] = PNG .. "x2",
    }
    local html = table.concat({
        '<p><img src="rel.png" alt="relative" width="2000" height="10" class="c"></p>',
        '<p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="//cdn.example.com/lazy.jpg"></p>',
        '<p><img src="/plain-not-used.png" srcset="/w300.gif 300w, /w1100.gif 1100w, /w1600.gif 1600w"></p>',
        '<p><img src="/plain.webp" srcset="/a.png 1x, /b.png 2x"></p>',
        '<picture><source type="image/avif" srcset="/pic.avif 1200w">',
        '<source srcset="/pic-800.webp 800w, /pic-1200.webp 1200w" type="image/webp">',
        '<img src="/fallback.jpg" alt="pic"></picture>',
        '<p><img srcset="/x1.png 1x, /x2.png 2x"></p>',
    })
    local r, entries, calls = build(html, { web = web })
    T.truthy(r.ok, r.error)
    T.eq(r.images, 6)
    T.eq(r.skipped, 0)
    local body = article(entries)
    T.truthy(body:find('<img src="images/img001.png" alt="relative" class="c"/>', 1, true), body)
    T.truthy(body:find('<img src="images/img002.jpg"/>', 1, true), body)
    T.truthy(body:find('<img src="images/img003.gif"/>', 1, true), body)
    T.truthy(body:find('<img src="images/img004.webp"/>', 1, true), body)
    T.truthy(body:find('<picture><img src="images/img005.webp" alt="pic"/></picture>', 1, true), body)
    T.truthy(body:find('<img src="images/img006.png"/>', 1, true), body)
    T.eq(entries["images/img002.jpg"], JPEG)
    T.eq(calls["https://example.com/w1600.gif"], nil)
    T.eq(calls["https://example.com/pic.avif"], nil)
    T.eq(calls["https://example.com/fallback.jpg"], nil)
    local opf = entries["content.opf"]
    T.truthy(opf:find('<item id="img001" href="images/img001.png" media-type="image/png"/>', 1, true))
    T.truthy(opf:find('<item id="img004" href="images/img004.webp" media-type="image/webp"/>', 1, true))
    for _, e in ipairs(entries) do
        if e.name:match("^images/") then
            T.eq(e.store, true, "pictures stored as they are")
        end
    end
end)

T.case("the file name follows the bytes, not the URL; SVG is compressed", function()
    local r, entries = build('<img src="a.jpg"><img src="b.png">', { web = {
        ["https://example.com/posts/a.jpg"] = PNG,
        ["https://example.com/posts/b.png"] = SVG,
    } })
    T.truthy(r.ok)
    T.truthy(entries["images/img001.png"])
    T.truthy(entries["images/img002.svg"])
    for _, e in ipairs(entries) do
        if e.name == "images/img002.svg" then
            T.eq(e.store, false)
        end
    end
end)

T.case("a picture that cannot be had shows its alt text", function()
    local web = {
        ["https://example.com/posts/html.png"] = "<!DOCTYPE html><html><body>error</body></html>",
        ["https://example.com/posts/boom.png"] = function() error("socket exploded") end,
        ["https://example.com/posts/ok.png"] = PNG,
    }
    local html = '<p><img src="gone.png" alt="A &amp; B"></p><p><img src="html.png"></p>'
        .. '<p><img src="boom.png" alt=" "></p><p><img src="ok.png"></p><p><img alt="no src"></p>'
    local r, entries = build(html, { web = web })
    T.truthy(r.ok, r.error)
    T.eq(r.images, 1)
    T.eq(r.skipped, 4)
    local body = article(entries)
    T.truthy(body:find('<p><span class="rl-missing">[Picture: A &amp; B]</span></p>', 1, true), body)
    T.truthy(body:find('<p><span class="rl-missing">[Picture]</span></p><p><span class="rl-missing">[Picture]</span></p>', 1, true), body)
    T.truthy(body:find('[Picture: no src]', 1, true))
    T.truthy(body:find('<img src="images/img001.png"/>', 1, true))
    T.falsy(body:find("gone.png", 1, true))
end)

T.case("a failing srcset candidate falls back to the img src", function()
    local r, entries, calls = build('<img src="/small.png" srcset="/big.png 1200w">', { web = {
        ["https://example.com/small.png"] = PNG,
    } })
    T.truthy(r.ok)
    T.eq(r.images, 1)
    T.eq(calls["https://example.com/big.png"], 1)
    T.truthy(entries["images/img001.png"])
end)

T.case("the same URL is fetched once", function()
    local html = '<img src="/a.png"><img src="https://example.com/a.png" alt="again"><img src="/gone.png"><img src="/gone.png">'
    local r, entries, calls = build(html, { web = { ["https://example.com/a.png"] = PNG } })
    T.truthy(r.ok)
    T.eq(calls["https://example.com/a.png"], 1)
    T.eq(calls["https://example.com/gone.png"], 1)
    T.eq(r.images, 2)
    T.eq(r.skipped, 2)
    local body = article(entries)
    local _, count = body:gsub('src="images/img001.png"', "")
    T.eq(count, 2)
    T.falsy(entries["images/img002.png"])
end)

T.case("data: URIs become files", function()
    local b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    local svg = "data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%2F%3E"
    local r, entries, calls = build('<img src="data:image/png;base64,' .. b64 .. '"><img src="' .. svg .. '">')
    T.truthy(r.ok)
    T.eq(r.images, 2)
    T.eq(next(calls), nil, "nothing fetched")
    T.eq(entries["images/img001.png"]:sub(1, 8), "\137PNG\r\n\26\n")
    T.eq(#entries["images/img001.png"], 70)
    T.eq(entries["images/img002.svg"], '<svg xmlns="http://www.w3.org/2000/svg"/>')
end)

T.case("limits: number, size of one, size of all", function()
    local web = {}
    local html = {}
    for i = 1, 5 do
        web["https://example.com/" .. i .. ".png"] = PNG .. string.rep("x", i * 100)
        html[#html + 1] = '<img src="/' .. i .. '.png">'
    end
    html = table.concat(html)
    local r = build(html, { web = web, limits = { max_images = 2 } })
    T.eq(r.images, 2)
    T.eq(r.skipped, 3)
    local none, __, calls = build(html, { web = {}, limits = { max_images = 2 } })
    T.eq(none.skipped, 5)
    T.eq(calls["https://example.com/3.png"], nil, "pictures that fail count too")
    -- 1.png is 208 bytes, 2.png 308, ... 5.png 608.
    r = build(html, { web = web, limits = { max_image_bytes = 400 } })
    T.eq(r.images, 2)
    r = build(html, { web = web, limits = { max_total_bytes = 208 + 308 + 408 } })
    T.eq(r.images, 3)
    T.eq(r.skipped, 2)
    r = build('<img src="data:image/png;base64,' .. string.rep("A", 4000) .. '">', { limits = { max_image_bytes = 1000 } })
    T.eq(r.skipped, 1)
end)

T.case("cancelling through progress removes everything", function()
    local seen = {}
    local html = '<img src="/1.png"><img src="/2.png"><img src="/3.png">'
    local web = { ["https://example.com/1.png"] = PNG, ["https://example.com/2.png"] = PNG, ["https://example.com/3.png"] = PNG }
    local r, final, calls, fs = build(html, { web = web, progress = function(done, total)
        seen[#seen + 1] = done .. "/" .. total
        return done < 2
    end })
    T.eq(r.ok, false)
    T.eq(r.kind, "cancelled")
    T.eq(final, nil)
    T.eq(fs.files[OUT .. ".part"], nil)
    T.same(seen, { "0/3", "1/3", "2/3" })
    T.eq(calls["https://example.com/3.png"], nil)

    seen = {}
    r = build(html, { web = web, progress = function(done, total)
        seen[#seen + 1] = done .. "/" .. total
    end })
    T.truthy(r.ok)
    T.same(seen, { "0/3", "1/3", "2/3", "3/3" })
end)

T.case("the final file appears only on success, the .part never stays", function()
    local fs = fake_fs()
    local r, final = build("<p>x</p>", { fs = fs })
    T.truthy(r.ok)
    T.truthy(final)
    T.eq(fs.files[OUT .. ".part"], nil)

    for _, zip in ipairs({ { fail_open = true }, { fail_add = "content.opf" }, { fail_add = "images/" }, { fail_close = true } }) do
        fs = fake_fs()
        r = build('<img src="/a.png">', { fs = fs, zip = zip, web = { ["https://example.com/a.png"] = PNG } })
        T.eq(r.ok, false)
        T.eq(r.kind, "write")
        T.eq(next(fs.files), nil, "no file left")
    end

    fs = fake_fs()
    fs.fail_rename = true
    r = build("<p>x</p>", { fs = fs })
    T.eq(r.kind, "write")
    T.eq(next(fs.files), nil)

    r = build("  \n ")
    T.eq(r.kind, "no_content")
end)

T.case("the EPUB's files: mimetype first and stored, metadata, one spine item", function()
    local r, entries = build("<h2>Part one</h2><p>x</p><h3 id=keep>Sub &amp; more</h3><h4>not in toc</h4><h1><b>Big</b>\n title</h1>",
        { title = "Fish & <Chips>" })
    T.truthy(r.ok)
    T.eq(entries[1].name, "mimetype")
    T.eq(entries[1].bytes, "application/epub+zip")
    T.eq(entries[1].store, true)
    T.truthy(entries["META-INF/container.xml"]:find('full-path="content.opf"', 1, true))
    T.truthy(entries[Epub.STYLE])
    local opf = entries["content.opf"]
    T.truthy(opf:find("<dc:title>Fish &amp; &lt;Chips&gt;</dc:title>", 1, true), opf)
    T.truthy(opf:find('<dc:creator opf:role="aut">Ann Author</dc:creator>', 1, true))
    T.truthy(opf:find('<dc:identifier id="bookid">readlater:01abc</dc:identifier>', 1, true))
    T.truthy(opf:find("<dc:source>https://example.com/posts/one.html</dc:source>", 1, true))
    T.truthy(opf:find("<dc:language>en</dc:language>", 1, true))
    local _, itemrefs = opf:gsub("<itemref ", "")
    T.eq(itemrefs, 1)
    local content = entries[Epub.CONTENT]
    T.truthy(content:find('<h1 class="rl-title">Fish &amp; &lt;Chips&gt;</h1>', 1, true))
    T.truthy(content:find('<p class="rl-byline">Ann Author \194\183 Example</p>', 1, true))
    T.truthy(content:find('<a href="https://example.com/posts/one.html">', 1, true))
    local body = article(entries)
    T.truthy(body:find('<h2 id="rl-h1">Part one</h2>', 1, true), body)
    T.truthy(body:find('<h3 id="keep">Sub &amp; more</h3>', 1, true))
    T.truthy(body:find("<h4>not in toc</h4>", 1, true))
    T.truthy(body:find('<h1 id="rl-h2"><b>Big</b>\n title</h1>', 1, true))
    local toc = entries["toc.ncx"]
    local labels = {}
    for label, src in toc:gmatch("<text>([^<]*)</text></navLabel><content src=\"([^\"]*)\"") do
        labels[#labels + 1] = label .. " " .. src
    end
    T.same(labels, {
        "Fish &amp; &lt;Chips&gt; content.xhtml#rl-top",
        "Part one content.xhtml#rl-h1",
        "Sub &amp; more content.xhtml#keep",
        "Big title content.xhtml#rl-h2",
    })
    -- An article heading that repeats the title: the title has one entry.
    local _, again = build("<h1>Same</h1><p>x</p><h2>Next</h2>", { title = "Same" })
    local n = select(2, again["toc.ncx"]:gsub("<navPoint ", ""))
    T.eq(n, 2, "the head block's entry and Next")
    -- And the page shows it once: the head block leaves it to the article,
    -- keeps the byline and the link, and is still where the entry points.
    local page = again[Epub.CONTENT]
    T.falsy(page:find("rl-title", 1, true))
    T.eq(select(2, page:gsub("<h1[^>]*>Same</h1>", "")), 1)
    T.truthy(page:find('<div class="rl-head" id="rl-top">\n<p class="rl-byline">', 1, true))
    -- A heading with the title further down does not take the title away.
    local _, late = build("<p>x</p><h2>Next</h2><h1>Same</h1>", { title = "Same" })
    T.truthy(late[Epub.CONTENT]:find('<h1 class="rl-title">Same</h1>', 1, true))
end)

T.case("relative links become absolute, fragments stay", function()
    local r, entries = build('<a href="../other?a=1&amp;b=2">o</a> <a href="#fn1">1</a> <a href="mailto:x@y">m</a>')
    T.truthy(r.ok)
    T.eq(article(entries), '<a href="https://example.com/other?a=1&amp;b=2">o</a> <a href="#fn1">1</a> <a href="mailto:x@y">m</a>')
end)

T.case("srcset candidates with commas in their URL", function()
    local c = Epub.parse_srcset("https://cdn/x/w_400,h_300/a.jpg 400w, https://cdn/x/w_1200,h_900/a.jpg 1200w,b.jpg")
    T.eq(#c, 3)
    T.eq(c[1].url, "https://cdn/x/w_400,h_300/a.jpg")
    T.eq(c[2].w, 1200)
    T.eq(c[3].url, "b.jpg")
end)

T.case("a 300 KB article builds in well under a second", function()
    local parts, web = {}, {}
    for i = 1, 1200 do
        parts[#parts + 1] = string.format(
            '<p class="para" data-i="%d">Paragraph %d with <a href="/l%d">a link</a>, List&lt;T&gt; and &amp;amp; <em>em</em><br>'
            .. 'and some more words to make it long enough for a realistic article size here.</p>\n'
            .. '<pre><code>if (a &lt; b) { return; }</code></pre><!-- c -->', i, i, i)
        if i % 40 == 0 then
            parts[#parts + 1] = string.format('<figure><img src="/i%d.png" srcset="/i%d-800.png 800w, /i%d-1200.png 1200w"><figcaption>c</figcaption></figure>', i, i, i)
            web[string.format("https://example.com/i%d-1200.png", i)] = PNG
        end
    end
    local html = table.concat(parts)
    T.truthy(#html > 300 * 1024, "size " .. #html)
    local t0 = os.clock()
    local r, entries = build(html, { web = web })
    local took = os.clock() - t0
    T.truthy(r.ok)
    T.eq(r.images, 30)
    T.truthy(took < 1, "took " .. took .. " s")
    check_balanced(entries[Epub.CONTENT])
end)
