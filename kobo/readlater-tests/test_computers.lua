-- Which of the paired computers is asked.

local T = require("helper")

package.loaded["datastorage"] = { getSettingsDir = function() return "" end }
package.loaded["luasettings"] = { open = function()
    local data = {}
    return { readSetting = function(_, key) return data[key] end, flush = function() end,
        saveSetting = function(_, key, value) data[key] = value end }
end }
for _, name in ipairs({ "socket", "ffi/sha2", "readlater.https" }) do package.loaded[name] = {} end
local Pair = require("readlater.pair")
local settings = require("readlater.settings").open("")

-- What the computers that answer say, in this order.
local function answers(list)
    Pair.find = function(good)
        for _, answer in ipairs(list) do
            if good(answer) then return answer end
        end
    end
end

local function pair(name, base)
    settings:replace_computer(name, { name = name, pin = name, secret = "of " .. name, base = base })
end

T.case("the first paired computer that answers, else where one answered last", function()
    T.eq(settings:is_paired(), false)
    pair("laptop", "home 1")
    pair("mini", "home 2")
    answers{ { fingerprint = "a stranger", base = "x" }, { fingerprint = "laptop", base = "home 3" }, { fingerprint = "mini", base = "y" } }
    T.same(Pair.computer(settings), { name = "laptop", pin = "laptop", secret = "of laptop", base = "home 3" })
    answers{ { fingerprint = "a stranger", base = "x" } }
    T.eq(Pair.computer(settings).base, "home 3")
    -- Paired again: there once, with the new secret.
    pair("mini", "home 4")
    T.eq(#settings:get("computers"), 2)
    T.eq(Pair.computer(settings).base, "home 4")
    settings:replace_computer("mini")
    T.eq(Pair.computer(settings).name, "laptop")
    settings:replace_computer("laptop")
    T.eq(settings:is_paired(), false)
end)
