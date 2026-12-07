require("catppuccin").setup({
	flavour = "frappe", -- latte, frappe, macchiato, mocha
	lsp_styles = {
		virtual_text = {
			errors = { "italic" },
			hints = { "italic" },
			warnings = { "italic" },
			information = { "italic" },
			ok = { "italic" },
		},
		underlines = {
			errors = { "underline" },
			hints = { "underline" },
			warnings = { "underline" },
			information = { "underline" },
			ok = { "underline" },
		},
		inlay_hints = {
			background = true,
		},
	},
	integrations = {
		alpha = true,
		blink_cmp = true,
		dap = true,
		dap_ui = true,
		dropbar = true,
		fidget = true,
		flash = true,
		gitsigns = true,
		indent_blankline = {
			enabled = true,
			colored_indent_levels = true,
		},
		lsp_trouble = true,
		notify = true,
		nvimtree = true,
		nvim_surround = true,
		rainbow_delimiters = true,
		semantic_tokens = true,
		telescope = {
			enabled = true,
		},
		treesitter = true,
		treesitter_context = true,
		which_key = true,
	},
})

-- Shared with later plugin configs (heirline, lightbulb, ...) in the generated init.lua
local colors = require("catppuccin.palettes").get_palette("frappe")
