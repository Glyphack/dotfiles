return {
	settings = {
		Lua = {
			workspace = {
				checkThirdParty = false,
				library = { vim.env.VIMRUNTIME },
			},
			completion = {
				callSnippet = "Replace",
			},
		},
	},
}
