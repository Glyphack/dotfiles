local T = require("helper")
local Store = require("readlater.store")
local codec = require("readlater.jsoncodec")

-- A file system in memory. fs.full = true makes writes fail at the flush
-- (as a full disk does); fs.broken_rename[from] makes that rename fail;
-- fs.unreadable[path] makes reading it fail.
local function fake_fs()
    local fs = { files = {}, dirs = { ["/data"] = true }, full = false, broken_rename = {}, unreadable = {}, log = {} }
    function fs.mode(path)
        if fs.files[path] then return "file" end
        if fs.dirs[path] then return "directory" end
        return nil
    end
    function fs.read(path)
        if fs.unreadable[path] then return nil, "Input/output error" end
        local data = fs.files[path]
        if not data then return nil, path .. ": No such file or directory" end
        return data
    end
    function fs.write_open(path)
        local parts = {}
        local f = {}
        function f.write(_, s) parts[#parts + 1] = s return f end
        function f.flush()
            if fs.full then return nil, "No space left on device" end
            return f
        end
        function f.close()
            -- Even a failed write leaves a partial file behind.
            local data = table.concat(parts)
            fs.files[path] = fs.full and data:sub(1, math.floor(#data / 2)) or data
            if fs.full then return nil, "No space left on device" end
            return true
        end
        return f
    end
    function fs.fsync() fs.log[#fs.log + 1] = "fsync" end
    function fs.sync_dir(path) fs.log[#fs.log + 1] = "sync_dir " .. path end
    function fs.rename(from, to)
        if fs.broken_rename[from] then return nil, "rename failed" end
        if not fs.files[from] then return nil, "no such file" end
        fs.files[to] = fs.files[from]
        fs.files[from] = nil
        fs.log[#fs.log + 1] = "rename " .. from .. " " .. to
        return true
    end
    function fs.remove(path)
        fs.files[path] = nil
        return true
    end
    function fs.mkdir(path)
        fs.dirs[path] = true
        return true
    end
    return fs
end

local n = 0
-- A fresh path each time: open() shares one store per path.
local function new_path()
    n = n + 1
    return "/data/readlater" .. n .. "/library.json"
end

local function record(id, extra)
    local r = {
        id = id, file = "/books/" .. id .. ".epub", title = "T " .. id, note = "",
        highlights = { h1 = { text = "passage", note = "n", state = "placed" } },
    }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end

T.case("a missing file is an empty library", function()
    local fs = fake_fs()
    local s = assert(Store.open({ path = new_path(), fs = fs, codec = codec }))
    T.eq(s:get("x"), nil)
    T.eq(s:each()(), nil)
    T.same(s:links(), {})
end)

T.case("put, save and open again: the records are there", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    T.truthy(s:put(record("d1")))
    T.eq(s:save(), true)
    T.truthy(fs.files[path])
    T.eq(fs.files[path .. ".tmp"], nil, "the temporary file is gone")
    T.eq(fs.dirs["/data/readlater" .. n], true, "the folder was made")
    local s2 = assert(Store.open({ path = path .. "x", fs = fs, codec = codec }))
    T.eq(s2:get("d1"), nil)
    -- Read the file as another process would.
    fs.files[path .. "y"] = fs.files[path]
    local s3 = assert(Store.open({ path = path .. "y", fs = fs, codec = codec }))
    T.same(s3:get("d1"), record("d1"))
end)

T.case("save writes a temporary file, syncs it, then renames; the old file is the backup", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    s:put(record("d1"))
    assert(s:save())
    local first = fs.files[path]
    fs.log = {}
    s:put(record("d2"))
    assert(s:save())
    T.same(fs.log, {
        "fsync",
        "rename " .. path .. " " .. path .. ".bak",
        "rename " .. path .. ".tmp " .. path,
        "sync_dir /data/readlater" .. n,
    })
    T.eq(fs.files[path .. ".bak"], first)
    T.truthy(fs.files[path]:find('"d2"', 1, true))
end)

T.case("a full disk: save fails, the file on disk stays as it was", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    s:put(record("d1"))
    assert(s:save())
    local before = fs.files[path]
    fs.full = true
    s:put(record("d2"))
    local ok, err = s:save()
    T.eq(ok, nil)
    T.truthy(err:find("No space left", 1, true), err)
    T.eq(fs.files[path], before)
    T.eq(fs.files[path .. ".tmp"], nil)
    -- Once there is room again the change is saved.
    fs.full = false
    assert(s:save())
    T.truthy(fs.files[path]:find('"d2"', 1, true))
end)

T.case("a failed rename into place puts the old file back", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    s:put(record("d1"))
    assert(s:save())
    local before = fs.files[path]
    fs.broken_rename[path .. ".tmp"] = true
    s:put(record("d2"))
    T.eq(s:save(), nil)
    T.eq(fs.files[path], before)
    T.eq(fs.files[path .. ".tmp"], nil)
end)

T.case("a damaged file falls back to the backup", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    s:put(record("d1"))
    assert(s:save())
    s:put(record("d2"))
    assert(s:save())
    -- Copy as another path: the main file cut short, the backup good.
    local other = path .. "2"
    fs.files[other] = fs.files[path]:sub(1, 30)
    fs.files[other .. ".bak"] = fs.files[path .. ".bak"]
    local s2 = assert(Store.open({ path = other, fs = fs, codec = codec }))
    T.truthy(s2:get("d1"))
    T.eq(s2:get("d2"), nil, "the backup is one save older")
    -- Saving replaces the damaged file and keeps the good backup.
    local bak = fs.files[other .. ".bak"]
    s2:put(record("d3"))
    assert(s2:save())
    T.eq(fs.files[other .. ".bak"], bak)
    T.truthy(fs.files[other]:find('"d3"', 1, true))
end)

T.case("an unreadable file falls back to the backup", function()
    local fs = fake_fs()
    local path = new_path()
    fs.files[path] = "{}"
    fs.unreadable[path] = true
    fs.files[path .. ".bak"] = codec.encode({ version = 1, records = { d1 = record("d1") } })
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    T.truthy(s:get("d1"))
end)

T.case("a missing file with a backup loads the backup (a crash between the renames)", function()
    local fs = fake_fs()
    local path = new_path()
    fs.files[path .. ".bak"] = codec.encode({ version = 1, records = { d1 = record("d1") } })
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    T.truthy(s:get("d1"))
end)

T.case("damaged file and damaged or missing backup: open refuses, never an empty library", function()
    local cases = {
        { main = "{not json", bak = nil },
        { main = "{not json", bak = "also bad" },
        { main = '{"records": 5}', bak = nil },
        { main = '{"records": {"d1": "text"}}', bak = nil },
        { main = "", bak = nil },
        { main = nil, bak = "bad backup" },
    }
    for i, c in ipairs(cases) do
        local fs = fake_fs()
        local path = new_path()
        fs.files[path] = c.main
        fs.files[path .. ".bak"] = c.bak
        local s, err = Store.open({ path = path, fs = fs, codec = codec })
        T.eq(s, nil, "case " .. i)
        T.truthy(type(err) == "string" and err ~= "", "case " .. i)
        -- Nothing on disk was touched.
        T.eq(fs.files[path], c.main, "case " .. i)
        T.eq(fs.files[path .. ".bak"], c.bak, "case " .. i)
    end
end)

T.case("a refused open is not remembered: it loads once the file is good", function()
    local fs = fake_fs()
    local path = new_path()
    fs.files[path] = "{bad"
    T.eq(Store.open({ path = path, fs = fs, codec = codec }), nil)
    fs.files[path] = codec.encode({ records = { d1 = record("d1") } })
    T.truthy(assert(Store.open({ path = path, fs = fs, codec = codec })):get("d1"))
end)

T.case("fields this version does not know are kept, in records and at the top", function()
    local fs = fake_fs()
    local path = new_path()
    local r = record("d1", { future_field = { nested = true, list = { 1, 2 } } })
    r.highlights.h1.color = "yellow"
    fs.files[path] = codec.encode({ version = 7, made_by = "v9", records = { d1 = r } })
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    s:get("d1").progress = 0.5
    assert(s:save())
    local doc = codec.decode(fs.files[path])
    T.eq(doc.made_by, "v9")
    T.same(doc.records.d1.future_field, { nested = true, list = { 1, 2 } })
    T.eq(doc.records.d1.highlights.h1.color, "yellow")
    T.eq(doc.records.d1.progress, 0.5)
end)

T.case("one store per path however often it is opened (two plugin instances)", function()
    local fs = fake_fs()
    local path = new_path()
    local a = assert(Store.open({ path = path, fs = fs, codec = codec }))
    local b = assert(Store.open({ path = path, fs = fs, codec = codec }))
    T.eq(a, b)
    a:put(record("d1"))
    b:put(record("d2"))
    assert(b:save())
    local doc = codec.decode(fs.files[path])
    T.truthy(doc.records.d1 and doc.records.d2, "neither change was lost")
end)

T.case("get, put, forget, by_file, each in id order", function()
    local s = assert(Store.open({ path = new_path(), fs = fake_fs(), codec = codec }))
    for _, id in ipairs({ "c", "a", "b" }) do s:put(record(id)) end
    T.eq(s:put({ title = "no id" }), nil)
    T.eq(s:put({ id = "" }), nil)
    local ids = {}
    for id, r in s:each() do
        ids[#ids + 1] = id
        T.eq(r.id, id)
        if id == "a" then s:forget("b") end
    end
    T.same(ids, { "a", "c" })
    T.eq(s:by_file("/books/c.epub").id, "c")
    T.eq(s:by_file("/books/none.epub"), nil)
    s:forget("c")
    T.eq(s:get("c"), nil)
end)

T.case("an empty library saves and loads", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    assert(s:save())
    T.truthy(fs.files[path]:find('"records":{}', 1, true), fs.files[path])
    fs.files[path .. "z"] = fs.files[path]
    assert(Store.open({ path = path .. "z", fs = fs, codec = codec }))
end)

T.case("real_fs: save and load a file on disk", function()
    local base = os.tmpname()
    local path = base .. ".library.json"
    local s = assert(Store.open({ path = path, codec = codec }))
    s:put(record("d1"))
    assert(s:save())
    s:put(record("d2"))
    assert(s:save())
    local f = assert(io.open(path, "rb"))
    local doc = codec.decode(f:read("*a"))
    f:close()
    T.truthy(doc.records.d1 and doc.records.d2)
    f = assert(io.open(path .. ".bak", "rb"))
    T.truthy(codec.decode(f:read("*a")).records.d1)
    f:close()
    T.eq(io.open(path .. ".tmp", "rb"), nil)
    os.remove(path)
    os.remove(path .. ".bak")
    os.remove(base)
end)

T.case("links that wait: added once, kept in order, saved and loaded, removed", function()
    local fs = fake_fs()
    local path = new_path()
    local s = assert(Store.open({ path = path, fs = fs, codec = codec }))
    T.same(s:links(), {})
    T.eq(s:add_link("https://example.org/a"), true)
    T.eq(s:add_link("https://example.org/b"), true)
    T.eq(s:add_link("https://example.org/a"), false, "it already waits")
    T.eq(s:save(), true)
    fs.files[path .. "y"] = fs.files[path]
    local s2 = assert(Store.open({ path = path .. "y", fs = fs, codec = codec }))
    T.same(s2:links(), { "https://example.org/a", "https://example.org/b" })
    T.eq(s2:remove_link("https://example.org/a"), true)
    T.eq(s2:remove_link("https://example.org/a"), false)
    T.same(s2:links(), { "https://example.org/b" })
    s2:remove_link("https://example.org/b")
    T.eq(s2:save(), true)
    T.truthy(fs.files[path .. "y"]:find('"links":[]', 1, true), "an empty list is written as a list")
    fs.files[path .. "w"] = '{"version":1,"records":{},"links":"x"}'
    T.eq(Store.open({ path = path .. "w", fs = fs, codec = codec }), nil, "links that are not a list: not a library")
end)
