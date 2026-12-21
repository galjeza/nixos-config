-- tailwindcss: Tailwind CSS language server.
-- Docs: https://github.com/tailwindlabs/tailwindcss-intellisense
--
-- Only overrides `root_dir`: the same detection as 'nvim-lspconfig' (a
-- tailwind/postcss config, or a `package.json` that depends on `tailwindcss`
-- for v4 projects without a config file), minus its final `.git` fallback.
--
-- Why: with that fallback the server also attaches to every non-Tailwind
-- TS/JS file (e.g. lime-booking's `server/`) at the *repository* root, then
-- sends ~30 `workspace/didChangeWatchedFiles` registrations. Neovim honours
-- them even though it advertises no support on Linux, and without
-- `inotifywait` each one recursively scans the whole tree on the main thread —
-- in lime-booking (with its `.claude/worktrees`) that froze the editor ~2s out
-- of every 2.5s for the first ~40s. `inotify-tools` is no fix: watching that
-- root exhausts `fs.inotify.max_user_watches`.
-- Without a marker the server simply doesn't attach.
local util = require("lspconfig.util")

return {
	root_dir = function(bufnr, on_dir)
		local fname = vim.api.nvim_buf_get_name(bufnr)
		local root_files = {
			"tailwind.config.js",
			"tailwind.config.cjs",
			"tailwind.config.mjs",
			"tailwind.config.ts",
			"postcss.config.js",
			"postcss.config.cjs",
			"postcss.config.mjs",
			"postcss.config.ts",
		}
		root_files = util.insert_package_json(root_files, "tailwindcss", fname)
		local found = vim.fs.find(root_files, { path = fname, upward = true })[1]
		if found then
			on_dir(vim.fs.dirname(found))
		end
	end,
}
