vim.keymap.set("n", "<leader>cc", function()
	vim.lsp.buf_notify(0, "rust-analyzer/runFlycheck", { textDocument = vim.lsp.util.make_text_document_params() })
end, { buffer = true, desc = "check code" })
