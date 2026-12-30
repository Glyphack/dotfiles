vim.keymap.set("n", "<leader>v", ":silent !clang-tidy -fix-errors -p=build %<CR>", { buffer = true, silent = true })
