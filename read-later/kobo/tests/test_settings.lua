local T = require("helper")
local Settings = require("readlater.settings")
local Sides = require("readlater.sides")

local TOKEN = "made-up-token-for-the-tests-0123456789"

-- A stand-in for KOReader's LuaSettings.
local function fake_store(data)
    local s = { data = data or {}, flushed = 0 }
    function s:readSetting(k) return self.data[k] end
    function s:saveSetting(k, v) self.data[k] = v return self end
    function s:delSetting(k) self.data[k] = nil return self end
    function s:flush() self.flushed = self.flushed + 1 end
    return s
end

local function fake_fs(files)
    local fs = { files = files or {}, cannot_remove = false }
    function fs.mode(p) return fs.files[p] and "file" or nil end
    function fs.read(p) return fs.files[p] end
    function fs.remove(p)
        if fs.cannot_remove then return nil, "read-only" end
        fs.files[p] = nil
        return true
    end
    return fs
end

local HOME = "/mnt/onboard"

T.case("defaults: the computer, nothing set, a folder under home", function()
    local s = Settings.new(fake_store(), HOME .. "/")
    T.eq(s:side(), Sides.computer)
    T.eq(s:get("token"), "")
    T.falsy(s:has_token())
    T.eq(s:get("folder"), "/mnt/onboard/Read later")
    T.eq(s:get("folder", Sides.api), "/mnt/onboard/Read later API")
    T.eq(s:get("api_base"), nil)
    T.eq(s:get("cafile"), nil)
    T.eq(s:get("sleep_sync"), true)
    T.same(s:get("last_sync"), {})
end)

T.case("a table comes out as a copy: changing it changes nothing", function()
    local s = Settings.new(fake_store(), HOME)
    s:get("last_sync").text = "x"
    T.same(s:get("last_sync"), {})
    T.same(Settings.DEFAULTS.last_sync, {})
end)

T.case("set stores checked values and flushes; nil goes back to the default", function()
    local store = fake_store()
    local s = Settings.new(store, HOME)
    T.eq(s:set("token", "  " .. TOKEN .. "\n"), true)
    T.eq(s:get("token"), TOKEN, "trimmed")
    T.eq(s:set("folder", "/mnt/onboard/Articles/"), true)
    T.eq(s:get("folder"), "/mnt/onboard/Articles")
    T.eq(s:set("api_base", "https://localhost:8443/"), true)
    T.eq(s:get("api_base"), "https://localhost:8443")
    T.eq(s:set("cafile", "/tmp/ca.pem"), true)
    T.eq(s:get("cafile"), "/tmp/ca.pem")
    T.eq(s:set("cafile", nil), true)
    T.eq(s:get("cafile"), nil)
    T.eq(store.flushed, 5)
end)

T.case("set refuses bad values and changes nothing", function()
    local store = fake_store()
    local s = Settings.new(store, HOME)
    for _, c in ipairs({
        { "token", "" }, { "token", "   " }, { "token", "has space inside" }, { "token", 42 },
        { "token", string.rep("a", 201) },
        { "folder", "relative/path" }, { "folder", "" }, { "folder", 1 },
        { "api_base", "http://api.example" }, { "api_base", "https://api.example/path" },
        { "pin", "nonsense" }, { "cafile", "ca.pem" }, { "sleep_sync", "yes" }, { "last_sync", "never" },
        { "side", "calibre" }, { "side", "LIST" }, { "side", true },
    }) do
        local ok, why = s:set(c[1], c[2])
        T.eq(ok, nil, c[1] .. " " .. tostring(c[2]))
        T.truthy(type(why) == "string", c[1])
    end
    T.same(store.data, {})
    T.eq(store.flushed, 0)
end)

T.case("a stored value its check refuses reads as the default", function()
    local s = Settings.new(fake_store({
        side = "gone", computer_token = "with space", computer_folder = "nope", sleep_sync = "yes",
        computer_api_base = "ftp://x", cafile = 3,
    }), HOME)
    T.eq(s:side(), Sides.computer)
    T.eq(s:get("token"), "")
    T.eq(s:get("folder"), "/mnt/onboard/Read later")
    T.eq(s:get("sleep_sync"), true)
    T.eq(s:get("api_base"), nil)
    T.eq(s:get("cafile"), nil)
end)

T.case("an unknown setting is a bug", function()
    local s = Settings.new(fake_store(), HOME)
    T.falsy(pcall(s.get, s, "nope"))
    T.falsy(pcall(s.set, s, "nope", 1))
end)

T.case("each side has its own token, address, folder, last sync and pin; the rest is shared", function()
    local s = Settings.new(fake_store({ side = "api" }), HOME)
    T.truthy(s:set("token", TOKEN))
    T.falsy(s:has_token(), "not without the address")
    T.truthy(s:set("api_base", "https://api.example"))
    T.truthy(s:has_token())
    s:set("last_sync", { text = "the API's" })
    s:set("sleep_sync", false)
    s:set("side", "computer")
    T.eq(s:get("token"), "")
    T.eq(s:get("api_base"), nil)
    T.same(s:get("last_sync"), {})
    T.eq(s:get("sleep_sync"), false)
    s:set("token", "secret")
    s:set("api_base", "https://10.0.0.5:7323")
    T.falsy(s:has_token(), "not without the certificate of the computer")
    s:set("pin", ("ab"):rep(32))
    T.truthy(s:has_token())
    T.eq(s:get("token", Sides.api), TOKEN)
    T.eq(s:get("pin", Sides.api), nil)
    s:set("side", "api")
    T.eq(s:get("token"), TOKEN)
    T.eq(s:get("last_sync").text, "the API's")
end)

T.case("address: https may be left out, nothing else than https is taken", function()
    local s = Settings.new(fake_store({ side = "api" }), HOME)
    for _, text in ipairs({ "api.example", " https://api.example\n", "https://api.example/" }) do
        s:set("api_base", nil)
        T.truthy(s:set("api_base", Settings.address(text)), text)
        T.eq(s:get("api_base"), "https://api.example")
    end
    for _, text in ipairs({ "http://api.example", "ftp://api.example", "https://api.example/path",
        "https://user:secret@api.example", "https://", "", "two words",
        TOKEN }) do
        T.falsy(s:set("api_base", Settings.address(text)), text)
    end
end)

local TOKEN_FILE = HOME .. "/" .. Sides.api.token_file

T.case("token file: address, then token; stored for that side and deleted", function()
    for _, text in ipairs({
        "https://api.example\n" .. TOKEN,
        "\239\187\191https://api.example/\r\n\r\n" .. TOKEN .. "\r\n",
        "\n\n  https://api.example  \n  " .. TOKEN .. "  \nanother line\n",
    }) do
        local s = Settings.new(fake_store(), HOME)
        local fs = fake_fs({ [TOKEN_FILE] = text })
        local taken, note = s:take_token_file(TOKEN_FILE, fs, Sides.api)
        T.eq(taken, true)
        T.eq(note, nil)
        T.eq(fs.files[TOKEN_FILE], nil)
        T.eq(s:get("api_base", Sides.api), "https://api.example")
        T.eq(s:get("token", Sides.api), TOKEN)
        T.eq(s:get("token"), "", "the computer's is left alone")
        T.eq(s:side(), Sides.computer, "the file does not choose a side")
    end
end)

T.case("token file: a wrong one stays, changes nothing, and its text is not repeated", function()
    for text, reason in pairs({
        [TOKEN] = "https address",
        [TOKEN .. "\nhttps://api.example"] = "https address",
        ["http://api.example\n" .. TOKEN] = "https address",
        ["https://api.example"] = "access token",
        ["https://api.example\nnot a token"] = "access token",
        ["\n  \n"] = "empty",
        [""] = "empty",
    }) do
        local s = Settings.new(fake_store({ api_token = "the-old-one" }), HOME)
        local fs = fake_fs({ [TOKEN_FILE] = text })
        local ok, why = s:take_token_file(TOKEN_FILE, fs, Sides.api)
        T.eq(ok, false)
        T.truthy(why:find(reason, 1, true), why)
        T.falsy(why:find(TOKEN, 1, true))
        T.falsy(why:find("not a token", 1, true))
        T.eq(fs.files[TOKEN_FILE], text)
        T.eq(s:get("api_base", Sides.api), nil)
        T.eq(s:get("token", Sides.api), "the-old-one")
    end
end)

T.case("token file: taken even when it cannot be removed, and says so without the token", function()
    local s = Settings.new(fake_store(), HOME)
    local fs = fake_fs({ [TOKEN_FILE] = "https://api.example\n" .. TOKEN })
    fs.cannot_remove = true
    local taken, note = s:take_token_file(TOKEN_FILE, fs, Sides.api)
    T.eq(taken, true)
    T.truthy(note)
    T.falsy(note:find(TOKEN, 1, true))
    T.eq(s:get("token", Sides.api), TOKEN)
end)
