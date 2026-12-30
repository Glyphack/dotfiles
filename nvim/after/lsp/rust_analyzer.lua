return {
	settings = {
		["rust-analyzer"] = {
			cargo = { targetDir = "target/rust-analyzer" },
			check = { command = "check" },
			checkOnSave = not vim.fn.fnamemodify(vim.fn.getcwd(), ":t"):find("ruff"),
			runnables = { extraTestBinaryArgs = { "--nocapture" } },
		},
	},
}
