-- Adds my rules to the Karabiner of a computer without my full setup, as a
-- profile next to the ones that are there, or takes them out again:
--   nvim -l karabiner/guest.lua add|remove

local CLI = "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli"
local PROFILE = "glyphack"
local TARGET = vim.env.HOME .. "/.config/karabiner/karabiner.json"
local PREVIOUS = vim.env.HOME .. "/.glyphack/karabiner-previous-profile"
local SOURCE = vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/config/karabiner.json"

local function read(path)
	return vim.fn.readblob(path)
end

local function write(path, text)
	local file = assert(io.open(path, "w"))
	file:write(text)
	file:close()
end

local function stop(message)
	print(message)
	os.exit(0)
end

-- The named rules of my own profile. The device settings stay behind, they are
-- for my keyboards.
local function my_profile()
	local mine = vim.json.decode(read(SOURCE)).profiles[1]
	return {
		name = PROFILE,
		selected = true,
		virtual_hid_keyboard = mine.virtual_hid_keyboard,
		complex_modifications = {
			rules = vim.tbl_filter(function(rule)
				return rule.description ~= nil
			end, mine.complex_modifications.rules),
		},
	}
end

local function lint(profile)
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")
	for i, rule in ipairs(profile.complex_modifications.rules) do
		write(("%s/%d.js"):format(dir, i), rule.eval_js)
	end
	local result = vim.system({ CLI, "--lint-complex-modifications", dir .. "/*.js" }, { text = true }):wait()
	if result.code ~= 0 then
		stop("Skipped Karabiner, it does not accept my rules:\n" .. result.stdout .. result.stderr)
	end
end

local function save(config)
	local stat = vim.uv.fs_stat(TARGET)
	write(TARGET .. ".new", vim.json.encode(config))
	vim.uv.fs_chmod(TARGET .. ".new", stat and stat.mode % 512 or tonumber("600", 8))
	assert(vim.uv.fs_rename(TARGET .. ".new", TARGET))
	vim.system({ CLI, "--format-json", TARGET }):wait()
end

local function select_profile(config, name)
	for _, profile in ipairs(config.profiles) do
		profile.selected = profile.name == name
	end
end

local function without_mine(config)
	config.profiles = vim.tbl_filter(function(profile)
		return profile.name ~= PROFILE
	end, config.profiles or {})
	return config
end

local function add()
	if vim.fn.executable(CLI) == 0 then
		stop("Skipped the Karabiner rules. Install or update Karabiner-Elements and run this again to get them.")
	end
	if vim.uv.fs_readlink(vim.fs.dirname(TARGET)) or vim.uv.fs_readlink(TARGET) then
		stop("Kept the Karabiner config, it is a link to a dotfiles repo.")
	end
	local profile = my_profile()
	lint(profile)

	local config = { profiles = {} }
	if vim.uv.fs_stat(TARGET) then
		config = vim.json.decode(read(TARGET))
	else
		vim.fn.mkdir(vim.fs.dirname(TARGET), "p")
	end
	for _, other in ipairs(config.profiles or {}) do
		if other.selected and other.name ~= PROFILE then
			write(PREVIOUS, other.name)
		end
	end
	without_mine(config)
	select_profile(config, PROFILE)
	table.insert(config.profiles, profile)
	save(config)
	print("Karabiner uses the profile " .. PROFILE)
end

local function remove()
	if not vim.uv.fs_stat(TARGET) then
		return
	end
	local config = vim.json.decode(read(TARGET))
	local mine = vim.iter(config.profiles or {}):find(function(profile)
		return profile.name == PROFILE
	end)
	if not mine then
		return
	end
	without_mine(config)
	if #config.profiles == 0 then
		os.remove(TARGET)
		return
	end
	if mine.selected then
		select_profile(config, vim.uv.fs_stat(PREVIOUS) and read(PREVIOUS) or config.profiles[1].name)
	end
	save(config)
end

local commands = { add = add, remove = remove }
commands[arg[1]]()
