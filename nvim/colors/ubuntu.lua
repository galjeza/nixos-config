-- Ubuntu's classic terminal look — Tango on aubergine — built with
-- 'mini.base16' from mini.nvim, like 'solarized-dark.lua'. Matches the
-- `ubuntu` palette in 'modules/home/theme.nix' (see the sources there): the
-- aubergine bg and white text from Ubuntu's Yaru theme, the rest Tango.
vim.o.background = "dark"
require("mini.base16").setup({
	palette = {
		base00 = "#300a24", -- aubergine (Yaru terminal bg)
		base01 = "#450e34", -- Yaru terminal base: lighten(bg, 5%)
		base02 = "#5a1344", -- lighten(bg, 10%): selection
		base03 = "#888a85", -- Aluminium 4: comments
		base04 = "#babdb6", -- Aluminium 3
		base05 = "#eeeeec", -- Aluminium 1: text
		base06 = "#f3f3f1",
		base07 = "#ffffff", -- Yaru terminal fg
		base08 = "#ef2929", -- Scarlet Red 1
		base09 = "#fcaf3e", -- Orange 1
		base0A = "#fce94f", -- Butter 1
		base0B = "#8ae234", -- Chameleon 1
		base0C = "#34e2e2", -- bright cyan
		base0D = "#729fcf", -- Sky Blue 1
		base0E = "#ad7fa8", -- Plum 1
		base0F = "#e9b96e", -- Chocolate 1
	},
})
vim.g.colors_name = "ubuntu"
