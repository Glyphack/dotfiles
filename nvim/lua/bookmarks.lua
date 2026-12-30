local M = {}

local ns = vim.api.nvim_create_namespace("BookmarkExtmarks")
local signs = {}
local current = 0

local function read()
	local root = vim.fs.root(vim.uv.cwd(), ".git")
	if not root then
		return nil, "Not in a git repository"
	end
	local path = root .. "/.nvim-bookmarks"
	local file = io.open(path, "r")
	local content = file and file:read("*a") or ""
	if file then
		file:close()
	end
	local ok, list = pcall(vim.json.decode, content == "" and "[]" or content)
	if not ok then
		return nil, "Failed to parse bookmarks file"
	end
	return { path = path, root = root, list = list }
end

local function write(bookmarks)
	vim.fn.writefile({ vim.json.encode(bookmarks.list) }, bookmarks.path)
end

local function read_or_warn()
	local bookmarks, err = read()
	if err then
		vim.notify(err, vim.log.levels.ERROR)
	elseif #bookmarks.list == 0 then
		vim.notify("No bookmarks found")
		return nil
	end
	return bookmarks
end

local function relative_name(buf, root)
	local name = vim.api.nvim_buf_get_name(buf)
	return vim.fs.relpath(root, name) or name
end

local function remove_sign(name)
	local sign = signs[name]
	if sign then
		pcall(vim.api.nvim_buf_del_extmark, sign.buf, ns, sign.id)
		signs[name] = nil
	end
end

local function place_sign(bookmark, buf)
	remove_sign(bookmark.name)
	local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, ns, bookmark.line - 1, 0, {
		sign_text = "🔖",
		sign_hl_group = "BookmarkSign",
	})
	if ok then
		signs[bookmark.name] = { buf = buf, id = id }
	end
end

-- The sign moves with the text, the saved line does not until the file is written.
local function line_of(bookmark)
	local sign = signs[bookmark.name]
	local ok, position = pcall(vim.api.nvim_buf_get_extmark_by_id, sign and sign.buf, ns, sign and sign.id, {})
	return ok and position[1] and position[1] + 1 or bookmark.line
end

local function add(name)
	if not name or name == "" then
		vim.ui.input({ prompt = "Bookmark name: " }, function(input)
			if input and input ~= "" then
				add(input)
			end
		end)
		return
	end
	local bookmarks, err = read()
	if not bookmarks then
		vim.notify(err, vim.log.levels.ERROR)
		return
	end
	local bookmark = {
		name = name,
		file = relative_name(0, bookmarks.root),
		line = vim.fn.line("."),
		col = vim.fn.col(".") - 1,
	}
	local index = #bookmarks.list + 1
	for i, other in ipairs(bookmarks.list) do
		index = other.name == name and i or index
	end
	bookmarks.list[index] = bookmark
	write(bookmarks)
	place_sign(bookmark, 0)
	vim.notify("Bookmark '" .. name .. "' saved")
end

local function delete(matches, missing)
	local bookmarks = read_or_warn()
	if not bookmarks then
		return
	end
	local kept = vim.tbl_filter(function(bookmark)
		return not matches(bookmark, bookmarks.root)
	end, bookmarks.list)
	if #kept == #bookmarks.list then
		vim.notify(missing, vim.log.levels.WARN)
		return
	end
	for _, bookmark in ipairs(bookmarks.list) do
		if not vim.list_contains(kept, bookmark) then
			remove_sign(bookmark.name)
			vim.notify("Bookmark '" .. bookmark.name .. "' deleted")
		end
	end
	bookmarks.list = kept
	write(bookmarks)
end

local function jump(bookmark, root)
	local path = root .. "/" .. bookmark.file
	if vim.fn.filereadable(path) == 0 then
		vim.notify("File does not exist: " .. bookmark.file, vim.log.levels.ERROR)
		return
	end
	vim.cmd.edit(vim.fn.fnameescape(path))
	vim.fn.cursor(line_of(bookmark), (bookmark.col or 0) + 1)
	vim.cmd("normal! zz")
end

local function pick(title, choose)
	local bookmarks = read_or_warn()
	if not bookmarks then
		return
	end
	MiniPick.start({
		source = {
			name = title,
			items = vim.tbl_map(function(bookmark)
				local text = string.format("%s → %s:%d", bookmark.name, bookmark.file, line_of(bookmark))
				return { text = text, bookmark = bookmark }
			end, bookmarks.list),
			choose = function(item)
				vim.api.nvim_win_call(MiniPick.get_picker_state().windows.target, function()
					choose(item.bookmark, bookmarks.root)
				end)
			end,
		},
	})
end

local function pick_delete()
	pick("Delete Bookmark", function(chosen)
		delete(function(bookmark)
			return bookmark.name == chosen.name
		end, "Bookmark not found")
	end)
end

local function cycle(step)
	local bookmarks = read_or_warn()
	if bookmarks then
		current = (math.max(current, step == 1 and 0 or 1) - 1 + step) % #bookmarks.list + 1
		jump(bookmarks.list[current], bookmarks.root)
	end
end

function M.setup()
	vim.api.nvim_set_hl(0, "BookmarkSign", { fg = "#f7768e", bold = true })

	local function each_in(buf, call)
		local bookmarks = vim.api.nvim_buf_is_valid(buf) and read()
		for _, bookmark in ipairs(bookmarks and bookmarks.list or {}) do
			if bookmark.file == relative_name(buf, bookmarks.root) then
				call(bookmark)
			end
		end
		return bookmarks
	end
	local group = vim.api.nvim_create_augroup("bookmarks", { clear = true })
	vim.api.nvim_create_autocmd("BufReadPost", {
		group = group,
		callback = function(args)
			vim.schedule(function()
				each_in(args.buf, function(bookmark)
					place_sign(bookmark, args.buf)
				end)
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWritePost", {
		group = group,
		callback = function(args)
			local moved = false
			local bookmarks = each_in(args.buf, function(bookmark)
				local line = line_of(bookmark)
				moved = moved or line ~= bookmark.line
				bookmark.line = line
			end)
			if moved then
				write(bookmarks)
			end
		end,
	})

	local function command(name, call, desc, opts)
		vim.api.nvim_create_user_command(name, call, vim.tbl_extend("force", { desc = desc }, opts or {}))
	end
	local function map(lhs, call, desc)
		vim.keymap.set("n", lhs, call, { desc = desc })
	end
	local function show()
		pick("Bookmarks", jump)
	end
	command("BookmarksAdd", function(opts)
		add(opts.args)
	end, "Add bookmark at current location", { nargs = "?" })
	command("BookmarksList", show, "Open bookmarks picker")
	command("BookmarksDelete", pick_delete, "Delete a bookmark")
	command("BookmarksClear", function()
		delete(function()
			return true
		end)
	end, "Clear all bookmarks")
	map("<leader>bb", add, "Add bookmark")
	map("<leader>bc", show, "Show bookmarks")
	map("<leader>bC", pick_delete, "Remove bookmark (picker)")
	map("<leader>bB", function()
		delete(function(bookmark, root)
			return bookmark.file == relative_name(0, root) and line_of(bookmark) == vim.fn.line(".")
		end, "No bookmark found at current line")
	end, "Remove bookmark at line")
	map("<C-n>", function()
		cycle(1)
	end, "Next bookmark")
	map("<C-p>", function()
		cycle(-1)
	end, "Previous bookmark")
end

return M
