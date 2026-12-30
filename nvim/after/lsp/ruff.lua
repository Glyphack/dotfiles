return {
	cmd = { "ruff", "server", "--preview" },
	on_attach = function(client)
		client.server_capabilities.hoverProvider = false
	end,
}
