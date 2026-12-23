--[[
Bench driver: when KOReader starts with BENCH_SCENARIO set, runs that
scenario once the file manager is up (see bench.lua), writes the result to
BENCH_RESULT and quits KOReader with the scenario's exit code.
Does nothing without BENCH_SCENARIO. Only the bench installs it.
]]
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

-- main.lua may be run more than once per KOReader start (smoke.lua says
-- whether it is); the shared state lives in package.loaded so the scenario
-- starts exactly once either way.
package.loaded["benchdriver.state"] = package.loaded["benchdriver.state"] or { main_runs = 0, instances = 0 }
local state = package.loaded["benchdriver.state"]
state.main_runs = state.main_runs + 1

local BenchDriver = WidgetContainer:extend{
    name = "benchdriver",
    is_doc_only = false,
}

function BenchDriver:init()
    state.instances = state.instances + 1
    local scenario = os.getenv("BENCH_SCENARIO")
    if not scenario or scenario == "" or state.started then return end
    state.started = true
    local Bench = dofile(dir .. "/bench.lua")
    state.bench = Bench
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(tonumber(os.getenv("BENCH_START_DELAY")) or 0.5, function()
        Bench.start(scenario, state)
    end)
end

return BenchDriver
