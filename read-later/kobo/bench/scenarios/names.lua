-- File names on the real file system: "{title} From {author}" for a new
-- download, long Persian texts cut inside their own limits, the title alone
-- without an author; a file that was already there keeps its old name, with
-- its highlight, through a sync and a new title in Obsidian.
-- bench: worker=real timeout=120
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local ffiUtil = require("ffi/util")

L.setup_api()
local url = {}
local function add(id, title, author)
    url[id] = L.html(id, "<p>The first line of " .. id .. ".</p>", { title = title, author = author })
end
local function name(id)
    return L.record(url[id]).file:match("([^/]*)%.epub$")
end

add("plain", "Slow Water: part 1/2", "Ann Lee")
add("nobody", "Slow Water", "")
add("persian", string.rep("آب آهسته ", 20), string.rep("نویسنده ", 20))
local r = L.sync("1-new")
B.eq(L.problems(r), "")
B.eq(r.taken.articles, 3)
B.eq(name("plain"), "Slow Water part 1 2 From Ann Lee")
B.eq(name("nobody"), "Slow Water")
local title, author = name("persian"):match("^(.*) From (.*)$")
B.check(title and #title <= 80 and #title > 70, "the title has its 80 bytes: " .. tostring(title and #title))
B.check(#author <= 40 and #author > 30, "the author its 40: " .. #author)
B.check(L.exists(L.record(url.persian).file), "the file system took it")
B.fact("persian", name("persian"))

-- As a file with another name.
local record = L.record(url.plain)
local old = record.file:gsub(" From Ann Lee", "")
assert(os.rename(ffiUtil.realpath(record.file), old))
record.file = old
assert(L.store():save())
local ui = L.open(url.plain)
local mine = L.owner_highlight(ui, "The first line")
L.vault[url.plain].title = "A new title"
L.put()
r = L.sync("2-open")
B.eq(L.problems(r), "")
B.check(mine.readlater_id, "its highlight went to the server")
B.close()
B.eq(L.sync("3-closed").ok, true)
B.eq(L.record(url.plain).file, old, "the file keeps its name")
B.check(L.exists(old), "and is there")
B.eq(#B.sidecar_data(old).annotations, 1)
