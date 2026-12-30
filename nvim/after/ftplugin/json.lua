local indentscope = require("mini.indentscope")

indentscope.setup({
	mappings = { object_scope = "", object_scope_with_border = "", goto_top = "", goto_bottom = "" },
})

-- setup() draws in every buffer. Its autocommands move to this buffer only.
-- WinScrolled also fires for a window that is not the current one, while the
-- plugin always draws in the current buffer.
local buf = vim.api.nvim_get_current_buf()
local group = vim.api.nvim_create_augroup("indentscope-buffers", { clear = false })
vim.api.nvim_clear_autocmds({ group = group, buffer = 0 })
for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ group = "MiniIndentscope" })) do
	if autocmd.event ~= "ColorScheme" then
		vim.api.nvim_create_autocmd(autocmd.event, {
			group = group,
			buffer = buf,
			callback = function()
				if vim.api.nvim_get_current_buf() == buf then
					autocmd.callback()
				end
			end,
		})
		vim.api.nvim_clear_autocmds({ group = "MiniIndentscope", event = autocmd.event })
	end
end
vim.api.nvim_create_autocmd("BufLeave", { group = group, buffer = 0, callback = indentscope.undraw })

local function map(mode, lhs, call, desc)
	vim.keymap.set(mode, lhs, "<Cmd>lua MiniIndentscope." .. call .. "<CR>", { buffer = true, silent = true, desc = desc })
end
map("n", "[i", "operator('top', true)", "Go to indent scope top")
map("n", "]i", "operator('bottom', true)", "Go to indent scope bottom")
map({ "x", "o" }, "[i", "operator('top')", "Go to indent scope top")
map({ "x", "o" }, "]i", "operator('bottom')", "Go to indent scope bottom")
map({ "x", "o" }, "ii", "textobject(false)", "Object scope")
map({ "x", "o" }, "ai", "textobject(true)", "Object scope with border")
