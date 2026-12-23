-- Minimal test helper: named cases, assertions and a summary.

local T = { passed = 0, failed = 0, failures = {}, current_file = "" }

function T.file(name)
    T.current_file = name
    io.write(name, "\n")
end

function T.load_error(name, err)
    T.failed = T.failed + 1
    T.failures[#T.failures + 1] = name .. ": failed to load: " .. tostring(err)
    io.write("  LOAD ERROR ", tostring(err), "\n")
end

function T.case(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        T.passed = T.passed + 1
        io.write("  ok   ", name, "\n")
        return
    end
    T.failed = T.failed + 1
    T.failures[#T.failures + 1] = T.current_file .. " / " .. name .. "\n" .. tostring(err)
    io.write("  FAIL ", name, "\n")
end

local function show(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

function T.eq(a, b, msg)
    if a ~= b then
        error((msg or "values differ") .. ": got " .. show(a) .. ", want " .. show(b), 2)
    end
end

function T.near(a, b, eps, msg)
    eps = eps or 1e-9
    if type(a) ~= "number" or math.abs(a - b) > eps then
        error((msg or "numbers differ") .. ": got " .. show(a) .. ", want " .. show(b), 2)
    end
end

function T.truthy(v, msg)
    if not v then
        error(msg or "expected a true value", 2)
    end
end

function T.falsy(v, msg)
    if v then
        error((msg or "expected a false value") .. ": got " .. show(v), 2)
    end
end

-- Deep equality for plain tables.
function T.same(a, b, msg, path)
    path = path or "value"
    if type(a) ~= type(b) then
        error((msg or "tables differ") .. " at " .. path .. ": " .. show(a) .. " vs " .. show(b), 2)
    end
    if type(a) ~= "table" then
        if a ~= b then
            error((msg or "tables differ") .. " at " .. path .. ": " .. show(a) .. " vs " .. show(b), 2)
        end
        return
    end
    for k, v in pairs(a) do
        T.same(v, b[k], msg, path .. "." .. tostring(k))
    end
    for k in pairs(b) do
        if a[k] == nil then
            error((msg or "tables differ") .. " at " .. path .. "." .. tostring(k) .. ": missing", 2)
        end
    end
end

-- Sorted keys of a table, for comparing field lists.
function T.keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

function T.report()
    io.write(string.format("\n%d passed, %d failed\n", T.passed, T.failed))
    for _, f in ipairs(T.failures) do
        io.write("\n", f, "\n")
    end
    return T.failed == 0
end

return T
