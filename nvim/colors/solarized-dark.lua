-- Solarized dark (https://ethanschoonover.com/solarized/), built with
-- 'mini.base16' from mini.nvim, which is already installed, so the scheme
-- needs no plugin of its own. The palette is the standard base16
-- solarized-dark mapping of Solarized's 16 colours. Matches the
-- `solarized-dark` palette in 'modules/home/theme.nix'.
vim.o.background = "dark"
require("mini.base16").setup({
	palette = {
		base00 = "#002b36", -- base03
		base01 = "#073642", -- base02
		base02 = "#586e75", -- base01
		base03 = "#657b83", -- base00
		base04 = "#839496", -- base0
		base05 = "#93a1a1", -- base1
		base06 = "#eee8d5", -- base2
		base07 = "#fdf6e3", -- base3
		base08 = "#dc322f", -- red
		base09 = "#cb4b16", -- orange
		base0A = "#b58900", -- yellow
		base0B = "#859900", -- green
		base0C = "#2aa198", -- cyan
		base0D = "#268bd2", -- blue
		base0E = "#6c71c4", -- violet
		base0F = "#d33682", -- magenta
	},
})
vim.g.colors_name = "solarized-dark"
