-- Runs programs in the background.

---@class tasks.Program
---@field path string full path of the executable
---@field args string[]?
---@field directory string? folder the program is started in

---@class tasks.Result
---@field ok boolean true when the program ran and exited with 0
---@field exitCode integer? nil when the program did not start
---@field output string standard output
---@field message string standard error, or why the program did not start

local Tasks = {
	-- Running tasks, kept here so they are not garbage collected before they finish.
	running = {},
}

-- Runs program and calls done once with a tasks.Result.
---@param program tasks.Program
---@param done fun(result: tasks.Result)
function Tasks.run(program, done)
	local task
	task = hs.task.new(program.path, function(exitCode, output, message)
		Tasks.running[task] = nil
		done({ ok = exitCode == 0, exitCode = exitCode, output = output or "", message = message or "" })
	end, program.args or {})
	if task and program.directory then
		task:setWorkingDirectory(program.directory)
	end
	if not task or not task:start() then
		done({ ok = false, output = "", message = "could not start " .. program.path })
		return
	end
	Tasks.running[task] = true
end

return Tasks
