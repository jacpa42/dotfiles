--
-- OPTIONS
-- OPTIONS
-- OPTIONS
--
require("vim._core.ui2").enable({ msg = { targets = "msg" } })
vim.o.background = "dark"
vim.cmd.colorscheme("habamax")
vim.cmd.hi("Normal guibg=clear")
vim.o.shortmess = "aoOstTAIcCq"
vim.o.grepprg = "rg --vimgrep --no-hidden --no-heading"
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1
vim.g.mapleader = " "
vim.g.maplocalleader = "\\"
vim.o.breakindent = true
vim.o.wrap = true
vim.o.confirm = true
vim.o.ignorecase = true
vim.o.smartcase = true
vim.o.mouse = ""
vim.o.number = true
vim.o.relativenumber = true
vim.o.scrolloff = 999
vim.o.scrolloffpad = 1
vim.o.shiftwidth = 4
vim.o.tabstop = 4
vim.o.expandtab = true
vim.o.showmode = false
vim.o.signcolumn = "number"
vim.o.splitbelow = true
vim.o.splitright = true
vim.o.swapfile = false
vim.o.timeoutlen = 500
vim.o.undodir = "~/.cache/undodir/"
vim.o.undofile = true
vim.o.updatetime = 250
vim.o.winborder = "bold"
vim.o.clipboard = "unnamedplus"
vim.opt.cursorline = true
vim.opt.list = true
vim.opt.listchars = { tab = "  ", trail = "·", nbsp = "␣" }
vim.opt.termguicolors = true
vim.o.textwidth = 80
vim.o.formatoptions = "cro"
vim.o.cmdheight = 0

vim.filetype.add({ extension = { manim = "dosini" } })
vim.filetype.add({ extension = { slangh = "shaderslang" } })

--
-- STATUSLINE
-- STATUSLINE
-- STATUSLINE
--

vim.api.nvim_set_hl(0, "StatusMacro", { fg = "#1C1C1C", bold = true })

function Macro()
	local reg = vim.fn.reg_recording()
	if reg == "" then
		return ""
	end
	return " %#StatusMacro#@" .. reg .. "%*"
end

vim.o.statusline = "%<%f%{%v:lua.Macro()%} %h%w%m%r%=%-14.(%l,%c%V%) %P"

--
-- AUTOCMD
-- AUTOCMD
-- AUTOCMD
--

vim.api.nvim_create_autocmd({ "RecordingEnter", "RecordingLeave" }, {
	callback = function()
		vim.schedule(function()
			vim.cmd.redrawstatus()
		end)
	end,
})

-- No [process existed blah blah garbage] please thanks
vim.api.nvim_clear_autocmds({ group = "nvim.terminal", event = "TermClose" })

vim.api.nvim_create_autocmd("BufReadPost", {
	pattern = "*",
	desc = "Open file at the last position it was edited earlier",
	command = 'silent! normal! g`"zv',
})

vim.api.nvim_create_autocmd("FileType", {
	group = vim.api.nvim_create_augroup("manim", { clear = true }),
	pattern = "dosini",
	callback = function(ev)
		if not vim.api.nvim_buf_get_name(ev.buf):match("%.manim$") then
			return
		end
		vim.bo[ev.buf].commentstring = "# %s"
		vim.bo[ev.buf].comments = ":#"
	end,
})

vim.api.nvim_create_autocmd({ "FileType" }, {
	pattern = "rust",
	callback = function(args)
		local compile = "cargo c --tests --all-features"
		local test = 'cargo nextest run --all-features --max-fail="10:immediate"'

		vim.bo.makeprg = compile
		vim.opt_local.errorformat = {
			"%.%# panicked at %f:%l:%c:", -- cargo test
			"%.%# --> %f:%l:%c", -- cargo check/build
			"%.%# --> %f:%l:%c", -- cargo test debug prints
			"%.%# [%f:%l:%c] %.%#", -- cargo test debug prints
		}

		vim.keymap.set("n", "t", function()
			local bo = vim.bo[args.buf]
			bo.makeprg = vim.startswith(bo.makeprg, "cargo c") and test or compile
			vim.notify("makeprg is now " .. bo.makeprg)
		end, { buffer = args.buf, silent = true })
	end,
})

vim.api.nvim_create_autocmd({ "FileType" }, {
	pattern = { "odin", "slang", "shaderslang" },
	callback = function()
		vim.opt_local.errorformat = { "  --> %f:%l:%c", "%f(%l:%c) %m" }

		local command_name = "Odingrep"
		vim.api.nvim_create_user_command(command_name, function(o)
			vim.cmd("silent grep! " .. vim.fn.escape(o.args, "%#") .. " " .. vim.trim(vim.fn.system("odin root")))
			vim.cmd("copen")
		end, { nargs = 1 })

		vim.notify_once("Registered :" .. command_name .. " to search Odin docs!")
	end,
})

vim.api.nvim_create_autocmd("FileType", {
	pattern = "python",
	callback = function()
		vim.opt_local.makeprg = "python3 %"
		vim.opt_local.errorformat = { '%A  File "%f"\\, line %l%.%#', "%C    %.%#", "%Z%[%^ ]%\\@=%m" }
	end,
})

vim.api.nvim_create_autocmd("FileType", {
	pattern = { "go", "gomod", "gosum", "gowork" },
	callback = function()
		vim.opt_local.errorformat = {
			"vet: %f:%l:%c: %m",
			"%f:%l:%c: %m",
			"%f:%l: %m",
			"%-G#%.%#",
			"%-G#%.%#",
		}
	end,
})

vim.api.nvim_create_autocmd("FileType", {
	callback = function(ev)
		local buf = ev.buf
		local name = vim.api.nvim_buf_get_name(buf)
		local st = name ~= "" and vim.uv.fs_stat(name) or nil
		local size = st and st.size
			or vim.api.nvim_buf_get_offset(buf, vim.api.nvim_buf_line_count(buf)) -- bytes in buffer
		if size > 100 * 1024 then
			return
		end
		pcall(vim.treesitter.start, buf)
	end,
})

vim.api.nvim_create_autocmd({ "TextYankPost", "TextPutPost" }, {
	callback = function()
		vim.hl.hl_op({ higroup = "Visual", timeout = 100 })
	end,
})

local open_float = vim.lsp.util.open_floating_preview
---@diagnostic disable-next-line: duplicate-set-field
vim.lsp.util.open_floating_preview = function(lines, ...)
	return open_float(vim.list_slice(lines, 1, 100), ...)
end

vim.api.nvim_create_autocmd("FileType", {
	pattern = "qf",
	callback = function(ev)
		vim.keymap.set("n", "t", "<C-w><CR><C-w>T", { buffer = ev.buf, desc = "open qf entry in new tab" })
	end,
})


--
-- KEYMAPS
-- KEYMAPS
-- KEYMAPS
--

local map = vim.keymap.set

map("n", "gC", function()
	local cmt = vim.bo.commentstring
	if cmt == "" then
		return
	end

	cmt = cmt:gsub(" %%s", "")
	local row = vim.api.nvim_win_get_cursor(0)[1]

	local line = vim.api.nvim_get_current_line()
	local indent = line:match("^%s*") or ""

	vim.api.nvim_buf_set_lines(0, row - 1, row - 1, false, {
		indent .. cmt,
		indent .. cmt .. " ",
		indent .. cmt,
	})

	vim.api.nvim_win_set_cursor(0, { row + 1, #(cmt .. " ") })
	vim.cmd("startinsert!")
end, { noremap = true, silent = true, desc = "triple comment" })

vim.keymap.set("n", "<leader>l", "<cmd>Lazy<cr>")

map("n", "<leader>c", function()
	local loc = vim.fn.expand("%:p"):gsub("^oil://", "")
	vim.fn.setreg("+", loc)
	vim.notify('copied "' .. loc .. '"')
end, {
	noremap = true,
	silent = true,
	desc = "copy current file path",
})

-- terminal stuff
map("t", "<m-esc>", "<c-\\><c-n>", { noremap = true, silent = true, desc = "escape out of terminal mode" })

map("n", "gr", vim.lsp.buf.references, { desc = "find symbol references" })
map("n", "gd", vim.lsp.buf.definition, { desc = "find symbol definition" })
map("n", "gD", vim.lsp.buf.declaration, { desc = "find symbol decl" })

map("n", "<leader>m", "<cmd>silent make <bar> copen<cr>", { desc = "make project", noremap = true })
map("n", "M", function()
	local makecmd = vim.fn.input("edit makeprg=", vim.o.makeprg, "file")
	if makecmd:len() > 0 then
		vim.notify('makecmd = "' .. makecmd .. '"')
		vim.o.makeprg = makecmd
		vim.bo.makeprg = makecmd
	end
end, { desc = "set make cmd", noremap = true })

map(
	"n",
	"<leader>td",
	"<cmd>silent grep '(BUG\\|FAILED\\|FIX\\|FIXME\\|HACK\\|NOTE\\|TODO\\|WARN\\|XXX\\|IMPORTANT):' | copen<cr>",
	{ desc = "grep 'TODO:'s", silent = true, noremap = true }
)

map({ "n", "v" }, "<leader>s", function()
	local name = vim.api.nvim_buf_get_name(0)
	if name == "" then
		pcall(function()
			vim.cmd("saveas " .. vim.fn.input("Save as: ", "", "file"))
		end)
	else
		vim.cmd("silent update")
	end
end, { desc = "Smart Save" })

map("n", "<c-j>", ":move+1<cr>", { noremap = true, silent = true, desc = "move line down" })
map("v", "<c-j>", ":move '>+1<cr> gv", { noremap = true, silent = true, desc = "move line down" })
map("n", "<c-k>", ":move-2<cr>", { noremap = true, silent = true, desc = "move line up" })
map("v", "<c-k>", ":move-2<cr> gv", { noremap = true, silent = true, desc = "move line up" })

map("n", "<esc>", "<cmd>nohl<cr>", { noremap = true, silent = true })
map("n", "<leader>d", function()
	local num_windows = vim.fn.winnr("$")
	local num_tabs = vim.fn.tabpagenr("$")
	vim.cmd((num_windows > 1 and "q") or (num_tabs > 1 and "tabclose") or "bd")
end, { noremap = true, silent = true })

map("n", "<leader>h", "<cmd>split<cr>")
map("n", "<leader>v", "<cmd>vsplit<cr>")
map("n", "<leader>r", vim.lsp.buf.rename, { noremap = true, silent = true })

map("n", "<c-n>", "<cmd>silent cnext<cr>", { noremap = true, silent = true })
map("n", "<c-p>", "<cmd>silent cprev<cr>", { noremap = true, silent = true })

map("n", ";", "q:", { desc = "command history" })

map("t", "<tab>", "<c-\\><c-n><cmd>tabn<cr>", { noremap = true, silent = true, desc = "next tab" })
map("t", "<s-tab>", "<c-\\><c-n><cmd>tabp<cr>", { noremap = true, silent = true, desc = "previous tab" })
map("n", "<tab>", "<cmd>tabn<cr>", { noremap = true, silent = true, desc = "next tab" })
map("n", "<s-tab>", "<cmd>tabp<cr>", { noremap = true, silent = true, desc = "previous tab" })

-- grep selection
map(
	"v",
	"<leader>f",
	"\"zy<cmd>exec 'silent grep ' . shellescape(@z) . ' | copen | wincmd p'<cr>",
	{ desc = "grep current visual selection" }
)

map({ "n", "v" }, "<leader>a", function()
	vim.lsp.buf.code_action({})
end, { desc = "code actions" })

--
-- PACKAGES
-- PACKAGES
-- PACKAGES
--

local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
	local lazyrepo = "https://github.com/folke/lazy.nvim.git"
	local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
	if vim.v.shell_error ~= 0 then
		vim.api.nvim_echo({
			{ "Failed to clone lazy.nvim:\n", "ErrorMsg" },
			{ out, "WarningMsg" },
			{ "\nPress any key to exit..." },
		}, true, {})
		vim.fn.getchar()
		os.exit(1)
	end
end
vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
	checker = { enabled = true },
	spec = {
		{
			"stevearc/oil.nvim",
			dependencies = { { "nvim-tree/nvim-web-devicons", opts = {} } },
			event = "VeryLazy",
			init = function()
				if vim.fn.argc() == 1 then
					local st = vim.uv.fs_stat(vim.fn.argv(0))
					if st and st.type == "directory" then
						require("lazy").load({ plugins = { "oil.nvim" } })
					end
				end
			end,
			keys = {
				{ "<leader>e", "<cmd>Oil<cr>", desc = "File tree" },
			},
			---@module 'oil'
			---@type oil.SetupOpts
			opts = {
				columns = { "icon", "size" },
				delete_to_trash = true,
				skip_confirm_for_simple_edits = true,
				prompt_save_on_select_new_entry = true,
				cleanup_delay_ms = 2000,
				lsp_file_methods = {
					enabled = true,
					timeout_ms = 1000,
					autosave_changes = true,
				},
				constrain_cursor = "editable",
				watch_for_changes = true,
				keymaps = {
					["gh"] = { "actions.show_help", mode = "n" },
					["<CR>"] = "actions.select",
					["<leader>v"] = { "actions.select", opts = { vertical = true } },
					["<leader>h"] = { "actions.select", opts = { horizontal = true } },
					["<leader>p"] = "actions.preview",
					["<C-l>"] = "actions.refresh",
					["<leader>."] = { "actions.toggle_hidden", mode = "n" },
				},
				use_default_keymaps = false,
				view_options = {
					show_hidden = true,
					is_hidden_file = function(name)
						return name:match("^%.") ~= nil
					end,
					-- This function defines what will never be shown, even when `show_hidden` is set
					is_always_hidden = function()
						return false
					end,
					natural_order = "fast",
					case_insensitive = false,
					sort = { { "type", "asc" }, { "name", "asc" } },
					highlight_filename = function()
						return nil
					end,
				},
			},
		},

		{
			"nvim-treesitter/nvim-treesitter",
			lazy = false,
			build = ":TSUpdate",
		},

		{
			"christoomey/vim-tmux-navigator",
			init = function()
				vim.g.tmux_navigator_no_mappings = 1
			end,
			cmd = {
				"TmuxNavigateLeft",
				"TmuxNavigateDown",
				"TmuxNavigateUp",
				"TmuxNavigateRight",
				"TmuxNavigatePrevious",
				"TmuxNavigatorProcessList",
			},
			keys = {
				{ "<m-h>", "<cmd>TmuxNavigateLeft<cr>", silent = true, desc = "tmux/window left" },
				{ "<m-j>", "<cmd>TmuxNavigateDown<cr>", silent = true, desc = "tmux/window down" },
				{ "<m-k>", "<cmd>TmuxNavigateUp<cr>", silent = true, desc = "tmux/window up" },
				{ "<m-l>", "<cmd>TmuxNavigateRight<cr>", silent = true, desc = "tmux/window right" },
			},
		},

		{
			"nvim-telescope/telescope.nvim",
			version = "*",
			dependencies = {
				"nvim-telescope/telescope-ui-select.nvim",
				"nvim-lua/plenary.nvim",
				{ "nvim-telescope/telescope-fzf-native.nvim", build = "make" },
			},
			cmd = { "Telescope" },
			init = function()
				vim.ui.select = function(...)
					require("lazy").load({ plugins = { "telescope.nvim" } })
					return vim.ui.select(...)
				end
			end,
			config = function()
				local telescope = require("telescope")
				local previewers = require("telescope.previewers")

				telescope.setup({
					defaults = {
						file_ignore_patterns = { "^.git/" },
						buffer_previewer_maker = function(filepath, bufnr, opts)
							opts = opts or {}
							local stat = vim.uv.fs_stat(vim.fn.expand(filepath))
							if stat and stat.size > 100 * 1024 then
								opts.use_ft_detect = false
							end
							previewers.buffer_previewer_maker(filepath, bufnr, opts)
						end,
					},
					extensions = {
						["ui-select"] = require("telescope.themes").get_dropdown({}),
					},
				})
				telescope.load_extension("ui-select")
			end,
			keys = {
				{ "<leader><leader>", "<cmd>Telescope find_files hidden=true<cr>", desc = "find files" },
				{ "<leader>tt", "<cmd>Telescope<cr>", desc = "search telescope commands" },
				{ "<leader>fc", "<cmd>Telescope commands<cr>", desc = "search nvim commands" },
				{ "<leader>ff", "<cmd>Telescope live_grep<cr>", desc = "search cwd" },
				{ "<leader>fh", "<cmd>Telescope help_tags<cr>", desc = "search help tags" },
				{ "<leader>fk", "<cmd>Telescope keymaps<cr>", desc = "search keymaps" },
				{ "<leader>fm", "<cmd>Telescope man_pages<cr>", desc = "search man pages" },
				{ "<leader>fb", "<cmd>Telescope buffers<cr>", desc = "search open buffers" },
				{ "<leader>fo", "<cmd>Telescope oldfiles<cr>", desc = "search recent files" },
				{ "<leader>ft", "<cmd>Telescope diagnostics<cr>", desc = "search diagnostics" },
				{ "<leader>t", "<cmd>Telescope lsp_type_definitions<cr>", desc = "search type definition" },
				{
					"<leader>fs",
					"<cmd>Telescope lsp_document_symbols<cr>",
					desc = "search lsp symbols in current file",
				},
				{
					"<leader>fS",
					"<cmd>Telescope lsp_workspace_symbols<cr>",
					desc = "search lsp symbols in current project",
				},
				{ "gi", "<cmd>Telescope lsp_implementations<cr>", desc = "search methods for type" },
			},
		},

		{
			"neovim/nvim-lspconfig",
            event = "VeryLazy",
			config = function()
				vim.lsp.config("lua_ls", {
					settings = {
						Lua = {
							runtime = { version = "LuaJIT" },
							diagnostics = { globals = { "vim", "hl" } },
							workspace = { checkThirdParty = false },
							telemetry = { enable = false },
						},
					},
					before_init = function(_, config)
						config.settings.Lua.workspace.library = vim.api.nvim_get_runtime_file("", true)
					end,
				})
				vim.lsp.config("ols", {
					init_options = { enable_snippets = true, enable_procedure_snippet = true },
				})
				vim.lsp.config("gopls", {
					settings = { gopls = { analyses = { unusedparams = true }, staticcheck = true, gofumpt = true } },
				})

				vim.lsp.enable({ "clangd", "lua_ls", "rust_analyzer", "ols", "zls", "gopls" })
			end,
		},

		{
			"saghen/blink.cmp",
			version = "1.*",
			dependencies = { "rafamadriz/friendly-snippets" },
			build = "cargo build --release",
			event = { "BufReadPre", "BufNewFile", "CmdlineEnter" },
			---@module 'blink.cmp'
			---@type blink.cmp.Config
			opts = {
				keymap = {
					preset = "default",
					["<C-n>"] = { "select_next", "show", "fallback" },
					["<C-p>"] = { "select_prev", "show", "fallback" },
				},
				completion = { documentation = { auto_show = false } },
				sources = { default = { "lsp", "path", "snippets", "buffer" } },
				fuzzy = { implementation = "rust" },
			},
			config = function(_, opts)
				local blink = require("blink.cmp")
				blink.setup(opts)
				vim.lsp.config("*", { capabilities = blink.get_lsp_capabilities() })
			end,
		},

		{
			"stevearc/conform.nvim",
			cmd = { "ConformInfo" },
			keys = {
				{
					"<c-f>",
					function()
						require("conform").format({ lsp_format = "fallback", timeout_ms = 500 })
					end,
					desc = "format buffer",
				},
			},
			opts = {
				notify_on_error = false,
				formatters = {
					["clang-format-custom"] = { command = "clang-format", args = { "--style=Microsoft" }, stdin = true },
					json = { command = "jq", args = { "-S", "--indent", "2" }, stdin = true },
					odinfmt = { command = "odinfmt", args = { "-stdin" }, stdin = true },
				},
				formatters_by_ft = {
					["_"] = { "trim_whitespace" },
					bash = { "shfmt" },
					c = { "clang-format-custom", lsp_format = "fallback" },
					cpp = { "clang-format", lsp_format = "fallback" },
					go = { "gofmt" },
					html = { "superhtml" },
					json = { "json" },
					odin = { "odinfmt" },
					lua = { "stylua" },
					rust = { "rustfmt", lsp_format = "fallback" },
					sh = { "shfmt" },
					toml = { "taplo" },
					python = { "ruff_format" },
					zig = { "zigfmt" },
					zsh = { "shfmt" },
					markdown = { "rumdl" },
					glsl = { "clang-format-custom", lsp_format = "fallback" },
				},
			},
		},

		{
			"brenoprata10/nvim-highlight-colors",
			event = { "BufReadPost", "BufNewFile" },
			opts = {
				render = "background",
				enable_hex = true,
				enable_short_hex = false,
				enable_rgb = true,
				enable_rgba = true,
				enable_hsl = true,
				enable_ansi = false,
				enable_xterm256 = true,
				enable_xtermTrueColor = true,
				enable_hsl_without_function = false,
				enable_var_usage = true,
				enable_named_colors = false,
				enable_tailwind = false,

				exclude_filetypes = {},
				exclude_buftypes = {},
				exclude_buffer = function(bufnr)
					return vim.fn.getfsize(vim.api.nvim_buf_get_name(bufnr)) > 100 * 1024
				end,
			},
		},
	},
})

local ascii = vim.split(
	[[
██ ▄█▀ ██▀███   ▄▄▄        ▄████
██▄█▒ ▓██ ▒ ██▒▒████▄     ██▒ ▀█▒
▓███▄░ ▓██ ░▄█ ▒▒██  ▀█▄  ▒██░▄▄▄░
▓██ █▄ ▒██▀▀█▄  ░██▄▄▄▄██ ░▓█  ██▓
▒██▒ █▄░██▓ ▒██▒ ▓█   ▓██▒░▒▓███▀▒
▒ ▒▒ ▓▒░ ▒▓ ░▒▓░ ▒▒   ▓▒█░ ░▒   ▒
░ ░▒ ▒░  ░▒ ░ ▒░  ▒   ▒▒ ░  ░   ░
░ ░░ ░   ░░   ░   ░   ▒   ░ ░   ░
░  ░      ░           ░  ░      ░
]],
	"\n",
	{ trimempty = true }
)

local group = vim.api.nvim_create_augroup("Greeter", { clear = true })
local ns = vim.api.nvim_create_namespace("greeter")

vim.api.nvim_create_autocmd("VimEnter", {
	desc = "Greeter",
	once = true,
	group = group,
	callback = function()
		-- only on a plain `nvim` (no files, no stdin, not a restored :restart session)
		local buf = vim.api.nvim_get_current_buf()
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		if vim.fn.argc() > 0 or vim.api.nvim_buf_get_name(buf) ~= "" or #lines > 1 or lines[1] ~= "" then
			return
		end

		local footer = ""
		local art_w = 0
		for _, l in ipairs(ascii) do
			art_w = math.max(art_w, vim.fn.strdisplaywidth(l))
		end

		for o, v in pairs({ filetype = "greeter", buflisted = false, bufhidden = "wipe", buftype = "nofile" }) do
			vim.bo[buf][o] = v
		end
		for o, v in pairs({ colorcolumn = "", number = false, relativenumber = false, list = false, signcolumn = "no" }) do
			vim.api.nvim_set_option_value(o, v, { scope = "local" })
		end

		local function draw()
			if not vim.api.nvim_buf_is_valid(buf) then
				return
			end
			vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

			local W, H = vim.o.columns, vim.o.lines
			local h = #ascii + 2 -- art + blank line + footer
			if W < art_w + 2 or H < h + 2 then
				vim.api.nvim_buf_set_lines(buf, 0, -1, false, {}) -- too small: show nothing
				return
			end

			local top = math.floor((H - h) / 2)
			local out = {}
			for _ = 1, top do
				out[#out + 1] = ""
			end
			local left = string.rep(" ", math.floor((W - art_w) / 2))
			for _, l in ipairs(ascii) do
				out[#out + 1] = left .. l
			end
			out[#out + 1] = ""
			out[#out + 1] = string.rep(" ", math.floor((W - vim.fn.strdisplaywidth(footer)) / 2)) .. footer

			vim.api.nvim_buf_set_lines(buf, 0, -1, false, out)
			vim.hl.range(buf, ns, "Constant", { top, 0 }, { top + #ascii - 1, 0 }, { regtype = "V" })
			vim.hl.range(buf, ns, "Comment", { #out - 1, 0 }, { #out - 1, 0 }, { regtype = "V" })
		end

		-- lazy.nvim fires this after UIEnter, once the startup time is final
		vim.api.nvim_create_autocmd("User", {
			pattern = "LazyVimStarted",
			once = true,
			group = group,
			callback = function()
				local st = require("lazy").stats()
				footer = string.format("%d/%d plugins loaded in %.2fms", st.loaded, st.count, st.startuptime)
				draw()
			end,
		})

		vim.api.nvim_create_autocmd("VimResized", { buf = buf, group = group, callback = draw })

		vim.api.nvim_create_autocmd("InsertEnter", {
			buf = buf,
			once = true,
			group = group,
			desc = "Closes greeter and opens a new buffer",
			callback = function()
				vim.cmd.new()
				pcall(vim.api.nvim_buf_delete, buf, { unload = true })
			end,
		})

		vim.keymap.set("n", "p", function()
			vim.schedule(function()
				vim.cmd.enew() -- greeter wipes itself (bufhidden=wipe)
				vim.cmd("norm! p")
			end)
		end, { buffer = buf, silent = true, desc = "Paste into a new buffer" })

		vim.keymap.set("n", "q", "<cmd>q<cr>", { buffer = buf, desc = "Quit nvim" })

		draw()
	end,
})
