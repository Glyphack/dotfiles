-- Lists and runs the scripts in a folder that describe themselves in Raycast's
-- header format, with lines such as "# @raycast.title Hue On" or
-- "// @raycast.argument1 { ... }".

---@class launcher.Argument
---@field type string? "text" or "dropdown", text when missing
---@field title string? name of the field, shown when there is no placeholder
---@field placeholder string? shown in the empty field
---@field optional boolean? true when the script also runs without it
---@field default string? value the field starts with
---@field data { title: string, value: string }[]? the choices of a dropdown

local Tasks = require("tasks")

local FISH = "/opt/homebrew/bin/fish"
local LABEL = "Script"
local MAX_ARGUMENTS = 3
local MESSAGE_SECONDS = 3
local FAILURE_SECONDS = 6
-- What fish reports for a program that was stopped by the abort signal.
local ABORT_EXIT_CODE = 134

local log = hs.logger.new("launcher.scripts", "info")

-- Returns the values in the header of a script by key.
local function readHeader(path)
	local header = {}
	local file = io.open(path, "r")
	if not file then
		return header
	end
	for line in file:lines() do
		local key, value = line:match("^[^%w]*@raycast%.(%w+)%s+(.-)%s*$")
		if key and not header[key] then
			header[key] = value
		end
	end
	file:close()
	return header
end

-- Returns the described arguments in order, or nil when one cannot be read.
---@return launcher.Argument[]?
local function argumentsOf(header, path)
	local arguments = {}
	for index = 1, MAX_ARGUMENTS do
		local value = header["argument" .. index]
		if value then
			local ok, argument = pcall(hs.json.decode, value)
			if not ok or type(argument) ~= "table" then
				log.wf("%s is not in the list, its argument%d is not valid JSON", path, index)
				return nil
			end
			table.insert(arguments, argument)
		end
	end
	return arguments
end

local function lastLine(text)
	return text:match("([^\r\n]+)%s*$")
end

-- Returns the last line of text when it has a word in it.
local function lastWords(text)
	local line = lastLine(text)
	return line and line:match("%a") and line
end

-- macOS stops a program with this signal when it uses something that the app
-- it was started from has no permission text for. The program prints no reason.
local function wasAborted(result)
	return result.exitCode == ABORT_EXIT_CODE or result.message:find("Abort trap", 1, true) ~= nil
end

local function failureReason(result)
	if wasAborted(result) then
		return "macOS stopped it, probably because Hammerspoon may not use something it needs, such as Bluetooth"
	end
	return lastWords(result.message)
		or lastWords(result.output)
		or ("it ended with code " .. tostring(result.exitCode))
end

local function showResult(choice, result)
	if not result.ok then
		log.ef("%s failed (exit %s): %s", choice.text, tostring(result.exitCode), result.message)
		hs.alert.show(choice.text .. " failed: " .. failureReason(result), FAILURE_SECONDS)
		return
	end
	local line = lastLine(result.output)
	if line then
		hs.alert.show(line, MESSAGE_SECONDS)
	end
end

local function percentEncode(text)
	return (text:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

-- Decodes the arguments of fish into $values. Line breaks at the end of a value
-- are dropped.
local DECODE_VALUES = [[
set -l values
for value in $argv
	set -a values "$(string unescape --style=url -- $value)"
end
]]

local ScriptSource = {}
ScriptSource.__index = ScriptSource

function ScriptSource.new(folder)
	return setmetatable({ folder = folder }, ScriptSource)
end

-- Returns nil when the file has no title in its header, or an argument that
-- cannot be read.
local function choiceFor(path)
	local header = readHeader(path)
	local arguments = header.title and argumentsOf(header, path)
	if not arguments then
		return nil
	end
	local detail = header.description or header.packageName
	return {
		id = "script:" .. path,
		kind = "script",
		label = LABEL,
		text = header.title,
		detail = detail or "",
		matchDetail = detail or LABEL,
		emoji = header.icon,
		command = "'" .. path:gsub("[\\']", "\\%0") .. "'",
		arguments = #arguments > 0 and arguments or nil,
	}
end

-- Lists the folder anew each time. The choices are in the order of their titles.
function ScriptSource:load(done)
	local choices = {}
	for name in hs.fs.dir(self.folder) do
		local path = self.folder .. "/" .. name
		if hs.fs.attributes(path, "mode") == "file" then
			table.insert(choices, choiceFor(path))
		end
	end
	table.sort(choices, function(a, b)
		return a.text < b.text
	end)
	done(choices)
end

-- Runs the script in fish, in its own folder. values holds a value for every
-- argument, in order, with an empty text for each one left out. They are passed
-- next to the command and not in it, so fish never reads them as part of the
-- command. They are encoded because macOS splits letters such as an accented e
-- in the arguments of a program it starts.
function ScriptSource:pick(choice, values)
	local args = { "-lc", DECODE_VALUES .. choice.command .. " $values", "--" }
	for _, value in ipairs(values) do
		table.insert(args, percentEncode(value))
	end
	Tasks.run({ path = FISH, args = args, directory = self.folder }, function(result)
		showResult(choice, result)
	end)
end

return ScriptSource
