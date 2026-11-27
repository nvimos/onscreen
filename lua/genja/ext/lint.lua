-- Linters with no language server (todo-ideas 14e), run through nvim-lint.
-- Spec: lua/lazyp/new/nvim-lint.lua. Mason installs them: :MasonToolsInstall
-- (lua/lazyp/langs-comps/mason-tool-installer.lua reads M.mason).
--
-- A linter runs only when its command is found (mason's bin is on PATH once mason is set up),
-- so a missing tool stays quiet. File-based linters (stdin = false) skip InsertLeave.
-- genja-commit lints gitcommit with its own gitlint linter; typos runs there too.

local SRC = 'lua/genja/ext/lint.lua: '

local M = {}

---Filetype parts -> nvim-lint linter names; a compound filetype (yaml.ansible) gets every part.
---@type table<string, string[]>
M.by_ft = {
	markdown = { 'markdownlint-cli2', 'typos', 'vale' },
	gitcommit = { 'typos' },
	yaml = { 'yamllint', 'actionlint' },
	ansible = { 'ansible_lint_wsl' },
	lua = { 'selene' },
	-- make = { 'checkmake' }, -- off by choice (2026-11-05): works, but unwanted; config and parser below stay
	php = { 'phpcs', 'drupal_check' },
	go = { 'golangcilint' },
	javascript = { 'eslint' },
	javascriptreact = { 'eslint' },
	typescript = { 'eslint' },
	typescriptreact = { 'eslint' },
	vue = { 'eslint' },
	svelte = { 'eslint' },
	astro = { 'eslint' },
	css = { 'stylelint' },
	scss = { 'stylelint' },
	less = { 'stylelint' },
	dockerfile = { 'hadolint' },
	python = { 'ruff' },
	-- vim = { 'vint' }, -- disabled: crashes on Windows (Vimjas/vint#378, #394); todo-ideas.md 14e
}

---Linters for every filetype (after the by_ft ones).
---@type string[]
M.any = { 'editorconfig-checker', 'gitleaks' }

---Mason packages for the linters above; ansible-lint runs inside WSL instead.
---@type string[]
M.mason = {
	'markdownlint-cli2', 'typos', 'yamllint', 'actionlint', 'selene', 'phpcs',
	'hadolint', 'ruff', 'editorconfig-checker', 'gitleaks', 'vale', 'golangci-lint', 'stylelint',
	-- eslint has no Mason package: only the project's node_modules/.bin copy runs
	-- 'vint', -- disabled, see by_ft.vim
	-- 'checkmake', -- off by choice, see by_ft.make
}

---Config files that switch a linter on; the linter runs in the dir that has one.
---@type table<string, string[]>
local ROOT_MARKERS = {
	selene = { 'selene.toml' },
	phpcs = { 'phpcs.xml', '.phpcs.xml', 'phpcs.xml.dist', '.phpcs.xml.dist' },
	['editorconfig-checker'] = { '.editorconfig' },
	golangcilint = { '.golangci.yml', '.golangci.yaml', '.golangci.toml', '.golangci.json' },
	eslint = {
		'eslint.config.js', 'eslint.config.mjs', 'eslint.config.cjs', 'eslint.config.ts',
		'.eslintrc', '.eslintrc.js', '.eslintrc.cjs', '.eslintrc.json', '.eslintrc.yml', '.eslintrc.yaml',
	},
	stylelint = {
		'.stylelintrc', '.stylelintrc.json', '.stylelintrc.yml', '.stylelintrc.yaml', '.stylelintrc.js',
		'.stylelintrc.cjs', '.stylelintrc.mjs', 'stylelint.config.js', 'stylelint.config.cjs', 'stylelint.config.mjs',
	},
}

---drupal-check (phpstan with Drupal rules): only where the project has it in vendor/bin.
---@param buf integer
---@return string|nil root, string|nil cmd
local function drupal_check_bin(buf)
	local name = (vim.fn.has('win32') == 1 and 'drupal-check.bat' or 'drupal-check')
	for dir in vim.fs.parents(vim.api.nvim_buf_get_name(buf)) do
		local cmd = vim.fs.joinpath(dir, 'vendor', 'bin', name)
		if vim.uv.fs_stat(cmd) then
			return dir, cmd
		end
	end
	return nil, nil
end

---drupal-check --format=json, phpstan's report: { files = { [path] = { messages = { { message, line } } } } }.
---@param output string
---@return vim.Diagnostic[]
local function parse_drupal_check(output)
	local ok, data = pcall(vim.json.decode, output)
	local diagnostics = {}
	if not ok or type(data) ~= 'table' or type(data.files) ~= 'table' then
		return diagnostics
	end
	for _, file in pairs(data.files) do
		for _, msg in ipairs(file.messages or {}) do
			table.insert(diagnostics, {
				lnum = math.max((msg.line or 1) - 1, 0),
				col = 0,
				message = msg.message,
				source = 'drupal-check',
				severity = vim.diagnostic.severity.WARN,
			})
		end
	end
	return diagnostics
end

---npm linters: the project's own copy (node_modules/.bin next to its config) matches its config
---version; else the one on PATH (Mason). nvim-lint's own lookup uses nvim's cwd, not the project.
local NODE_LOCAL = { eslint = true, stylelint = true }

---Point an npm linter at the project's node_modules/.bin copy when there is one.
---@param name string
---@param linter table nvim-lint's linter (changed in place before each run)
---@param root string the dir with the linter's config
local function prepare_node(name, linter, root)
	local bin = vim.fs.joinpath(root, 'node_modules', '.bin', name)
	if vim.uv.fs_stat(bin) then
		linter.cmd = bin
	else
		linter.cmd = name
	end
end

---Shared checkmake rules (minphony off), used when the project has no checkmake.ini.
local CHECKMAKE_CONFIG = vim.fs.joinpath(vim.fn.stdpath('config'), 'lint', 'checkmake.ini')
---checkmake's args as set up in M.setup(), before the shared --config is put in front.
---@type string[]|nil
local checkmake_args = nil

---Point checkmake at the project's checkmake.ini, else at the shared one.
---@param linter table nvim-lint's checkmake linter (changed in place before each run)
---@param buf integer
---@return string|nil cwd # the project's dir, where checkmake finds its checkmake.ini
local function prepare_checkmake(linter, buf)
	if checkmake_args == nil then
		checkmake_args = vim.deepcopy(linter.args or {})
	end
	local project = vim.fs.root(buf, { 'checkmake.ini' })
	if project then
		linter.args = vim.deepcopy(checkmake_args)
		return project
	end
	linter.args = vim.list_extend({ '--config', CHECKMAKE_CONFIG }, vim.deepcopy(checkmake_args))
	return nil
end

---checkmake output in one line per record, `@@` ends one: nvim-lint passes --format='…\n'
---with shell quotes; on Windows no shell strips them (and a newline can't pass through
---cmd.exe), so nothing parsed.
local CHECKMAKE_FORMAT = '--format={{.LineNumber}}:{{.Rule}}:{{.Violation}}@@'

---@param output string
---@return vim.Diagnostic[]
local function parse_checkmake(output)
	local diagnostics = {}
	for record in output:gmatch('(.-)@@') do
		local lnum, rule, message = vim.trim(record):match('^(%d+):([^:]+):(.*)$')
		if lnum then
			table.insert(diagnostics, {
				lnum = math.max(tonumber(lnum) - 1, 0),
				col = 0,
				message = message,
				code = rule,
				source = 'checkmake',
				severity = vim.diagnostic.severity.WARN,
			})
		end
	end
	return diagnostics
end

---Shared markdownlint rules (line length off), used when the project has none of its own.
local MARKDOWNLINT_CONFIG = vim.fs.joinpath(vim.fn.stdpath('config'), 'lint', '.markdownlint.jsonc')

-- {{{ vale

---Shared vale config (Microsoft, write-good), used when the project has no .vale.ini.
local VALE_CONFIG = vim.fs.joinpath(vim.fn.stdpath('config'), 'lint', '.vale.ini')
---Styles for the shared config, downloaded by :ValeSync; not in the repo.
local VALE_STYLES = vim.fs.joinpath(vim.fn.stdpath('data'), 'vale', 'styles')
local VALE_PROJECT = { '.vale.ini', '_vale.ini' }

---nvim-lint's own vale args, before the shared --config is put in front.
---@type table|nil
local vale_args = nil
---The automatic :ValeSync was started (once per session, also when it failed).
local vale_auto_synced = false

---Lint every loaded buffer again, e.g. once vale has its styles.
local function relint_all()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			M.lint(buf, 'BufWritePost')
		end
	end
end

---:ValeSync: download the shared config's styles into stdpath('data')/vale/styles.
---@param on_done fun()|nil called after a successful sync
local function vale_sync(on_done)
	if vim.fn.executable('vale') == 0 then
		vim.notify(SRC .. 'no vale in PATH; :MasonToolsInstall first', vim.log.levels.WARN)
		return
	end
	vim.fn.mkdir(VALE_STYLES, 'p')
	vim.notify(SRC .. 'vale sync into ' .. VALE_STYLES .. ' …')
	local env = { VALE_STYLES_PATH = VALE_STYLES }
	vim.system({ 'vale', '--config', VALE_CONFIG, 'sync' }, { env = env, text = true }, vim.schedule_wrap(function(res)
		if res.code == 0 then
			vim.notify(SRC .. 'vale styles synced')
			if on_done then
				on_done()
			end
		else
			vim.notify(SRC .. 'vale sync failed: ' .. vim.trim((res.stderr or '') .. (res.stdout or '')), vim.log.levels.ERROR)
		end
	end))
end

---The vale config `buf` lints with: the project's .vale.ini (or _vale.ini), else the shared one.
---@param buf integer
---@return string
function M.vale_config(buf)
	local project = vim.fs.root(buf, VALE_PROJECT)
	if project then
		for _, name in ipairs(VALE_PROJECT) do
			local path = vim.fs.joinpath(project, name)
			if vim.uv.fs_stat(path) then
				return path
			end
		end
	end
	return VALE_CONFIG
end

---The markdownlint config: always the shared one (setup() passes it with --config).
M.MARKDOWNLINT_CONFIG = MARKDOWNLINT_CONFIG

---Point vale at the project's config, else at the shared one.
---@param linter table nvim-lint's vale linter (changed in place before each run)
---@param buf integer
---@return string|false|nil cwd # the project's dir; nil: shared config; false: skip the run
local function prepare_vale(linter, buf)
	if vale_args == nil then
		vale_args = vim.deepcopy(linter.args)
	end
	local project = vim.fs.root(buf, VALE_PROJECT)
	if project then
		-- vale finds the project's config from the cwd up
		linter.args = vim.deepcopy(vale_args)
		linter.env = nil
		return project
	end
	-- the shared config needs its styles; without them vale prints an error, not JSON.
	-- Sync them once, then lint again; until then vale skips.
	if not vim.uv.fs_stat(vim.fs.joinpath(VALE_STYLES, 'Microsoft')) then
		if not vale_auto_synced then
			vale_auto_synced = true
			vim.schedule(function() vale_sync(relint_all) end)
		end
		return false
	end
	linter.args = vim.list_extend({ '--config', VALE_CONFIG }, vim.deepcopy(vale_args))
	-- VALE_STYLES_PATH overrides StylesPath, so the ini needs no machine-specific path
	linter.env = { VALE_STYLES_PATH = VALE_STYLES }
	return nil
end

-- }}}

---True for GitHub workflow files (.github/workflows/*.yml).
---@param buf integer
---@return boolean
local function is_workflow(buf)
	local name = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
	return name:find('/%.github/workflows/[^/]+%.ya?ml$') ~= nil
end

---Extra conditions per linter.
---@type table<string, fun(buf: integer): boolean>
local COND = {
	actionlint = is_workflow,
	-- workflows are .yml too, and .yml is yaml.ansible here (lua/genja/ft/yaml.lua)
	ansible_lint_wsl = function(buf) return not is_workflow(buf) end,
	-- the ruff language server (genja-completion011, lang python) lints already
	ruff = function(buf) return #vim.lsp.get_clients({ bufnr = buf, name = 'ruff' }) == 0 end,
}

-- {{{ ansible-lint in WSL

---Windows path as seen from WSL: C:/x -> /mnt/c/x.
---@param path string
---@return string
local function to_wsl(path)
	path = vim.fs.normalize(path)
	local drive, rest = path:match('^(%a):/(.*)$')
	if drive then
		return '/mnt/' .. drive:lower() .. '/' .. rest
	end
	return path
end

---WSL distro from lua/genja/lsp/local.lua (`phpactor_wsl.distro`), nil: the default one.
---@return string|nil
local function wsl_distro()
	local ok, lsp = pcall(require, 'genja.lsp')
	if not ok then
		return nil
	end
	return (lsp.get().phpactor_wsl or {}).distro
end

---ansible-lint run by wsl.exe on the saved file; output lines `path:line[:col]: rule: message`.
---@return table nvim-lint linter
local function ansible_lint_wsl()
	local args = {}
	local distro = wsl_distro()
	if distro then
		vim.list_extend(args, { '-d', distro })
	end
	vim.list_extend(args, {
		'--', 'ansible-lint', '-p', '--nocolor',
		function() return to_wsl(vim.api.nvim_buf_get_name(0)) end,
	})
	return {
		cmd = 'wsl.exe',
		args = args,
		stdin = false,
		append_fname = false,
		ignore_exitcode = true,
		env = { WSL_UTF8 = '1' },
		-- own parser: the paths are WSL paths, errorformat would put them in other buffers
		parser = function(output)
			local diagnostics = {}
			for line in output:gmatch('[^\r\n]+') do
				local lnum, col, message = line:match('^[^:]+:(%d+):(%d+):%s*(.*)$')
				if not lnum then
					lnum, message = line:match('^[^:]+:(%d+):%s*(.*)$')
					col = '1'
				end
				if lnum then
					table.insert(diagnostics, {
						lnum = tonumber(lnum) - 1,
						col = tonumber(col) - 1,
						message = message,
						source = 'ansible-lint',
						severity = vim.diagnostic.severity.INFO,
					})
				end
			end
			return diagnostics
		end,
	}
end
-- }}}

---Linter names for `buf`'s filetype, from M.by_ft and M.any, each name once.
---@param buf integer
---@return string[]
local function names_for(buf)
	local names = {}
	for _, part in ipairs(vim.split(vim.bo[buf].filetype, '.', { plain = true })) do
		vim.list_extend(names, M.by_ft[part] or {})
	end
	vim.list_extend(names, M.any)
	-- vim.list.unique is 0.12+
	local seen = {}
	return vim.tbl_filter(function(name)
		local first = not seen[name]
		seen[name] = true
		return first
	end, names)
end

---Is the linter's command on PATH?
---@param linter table
---@return boolean
local function available(linter)
	local cmd = linter.cmd
	if type(cmd) == 'function' then
		cmd = cmd()
	end
	return type(cmd) == 'string' and vim.fn.executable(cmd) == 1
end

---On Windows nvim-lint runs every linter as `cmd.exe /C <cmd>`, so its exit-code warning
---names cmd.exe. Wrap lint.lint: uv.spawn is swapped during the (synchronous) spawn, the exit
---code is reported here with the linter's name, and nvim-lint's callback gets 0.
---A run that nvim-lint cancelled (the buffer was linted again before it finished) is killed and
---exits 1 on Windows; that is not a failure and is not reported.
---@param lint table require('lint')
local function name_failed_linters(lint)
	local lint_orig = lint.lint
	lint.lint = function(linter, opts)
		if linter.ignore_exitcode then
			return lint_orig(linter, opts)
		end
		local uv = vim.uv
		local spawn = uv.spawn
		local proc = nil ---@type table|nil nvim-lint's LintProc, set once lint_orig returns
		uv.spawn = function(cmd, spawn_opts, on_exit)
			return spawn(cmd, spawn_opts, function(code, signal)
				if code ~= 0 then
					local name = linter.name or tostring(linter.cmd)
					vim.schedule(function()
						if proc and proc.cancelled then
							return
						end
						vim.notify(SRC .. 'linter ' .. name .. ' exited with code: ' .. code, vim.log.levels.WARN)
					end)
				end
				on_exit(0, signal)
			end)
		end
		local ok, result = pcall(lint_orig, linter, opts)
		if ok and type(result) == 'table' then
			proc = result
		end
		uv.spawn = spawn
		if not ok then
			error(result, 0)
		end
		return result
	end
end

---Should linter `name` run on `buf` now, and in which dir?
---@param name string
---@param linter table|nil
---@param buf integer
---@param event string
---@return boolean run
---@return string|nil cwd
local function should_run(name, linter, buf, event)
	if linter and name == 'drupal_check' then
		if event == 'InsertLeave' then
			return false -- reads the saved file
		end
		local root, cmd = drupal_check_bin(buf)
		if not root then
			return false
		end
		linter.cmd = cmd
		return true, root
	end
	if linter and NODE_LOCAL[name] then
		-- the cmd depends on the project, so it is set before the availability check
		local root = vim.fs.root(buf, ROOT_MARKERS[name])
		if not root then
			return false
		end
		prepare_node(name, linter, root)
	end
	if not linter or not available(linter) then
		return false
	end
	if event == 'InsertLeave' and not linter.stdin then
		return false
	end
	if COND[name] and not COND[name](buf) then
		return false
	end
	if ROOT_MARKERS[name] then
		local cwd = vim.fs.root(buf, ROOT_MARKERS[name])
		return cwd ~= nil, cwd
	end
	if name == 'checkmake' then
		return true, prepare_checkmake(linter, buf)
	end
	if name == 'vale' then
		local cwd = prepare_vale(linter, buf)
		return cwd ~= false, cwd or nil
	end
	return true, nil
end

---Lint `buf` with its linters that are installed and apply here.
---@param buf integer
---@param event string autocmd event; InsertLeave runs only stdin linters (the file isn't saved)
function M.lint(buf, event)
	if vim.bo[buf].buftype ~= '' or vim.api.nvim_buf_get_name(buf) == '' then
		return
	end
	local lint = require('lint')
	for _, name in ipairs(names_for(buf)) do
		local linter = lint.linters[name]
		if type(linter) == 'function' then
			linter = linter()
		end
		local run, cwd = should_run(name, linter, buf, event)
		if run then
			vim.api.nvim_buf_call(buf, function()
				lint.try_lint(name, { cwd = cwd })
			end)
		end
	end
end

---Register the WSL linter, the markdownlint config and the autocmds.
function M.setup()
	local lint = require('lint')
	-- a function: nvim-lint builds it when it first runs, so the WSL distro lookup (genja.lsp, the
	-- whole LSP plugin) stays out of startup
	lint.linters.ansible_lint_wsl = ansible_lint_wsl
	lint.linters.drupal_check = {
		name = 'drupal_check',
		cmd = 'drupal-check', -- set per project in should_run()
		args = { '--format=json', '--no-progress' },
		stdin = false,
		append_fname = true,
		stream = 'stdout',
		ignore_exitcode = true,
		parser = parse_drupal_check,
	}
	if vim.fn.has('win32') == 1 then
		name_failed_linters(lint)
	end

	-- markdownlint: shared rules unless the project brings its own (cwd is :pwd)
	local mdl = lint.linters['markdownlint-cli2']
	if type(mdl) == 'table' and vim.uv.fs_stat(MARKDOWNLINT_CONFIG) then
		mdl.args = { '--config', MARKDOWNLINT_CONFIG, '-' }
	elseif not vim.uv.fs_stat(MARKDOWNLINT_CONFIG) then
		vim.notify(SRC .. 'no ' .. MARKDOWNLINT_CONFIG .. '; markdownlint uses its defaults', vim.log.levels.WARN)
	end

	vim.api.nvim_create_user_command('ValeSync', function() vale_sync(relint_all) end, { desc = 'Lint: download the shared vale styles' })

	local checkmake = lint.linters.checkmake
	if vim.fn.has('win32') == 1 and type(checkmake) == 'table' then
		checkmake.args = { CHECKMAKE_FORMAT }
		checkmake.parser = parse_checkmake
	end

	local group = vim.api.nvim_create_augroup('genja_lint', { clear = true })
	vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufWritePost', 'InsertLeave' }, {
		group = group,
		callback = function(ev) M.lint(ev.buf, ev.event) end,
	})
	-- buffers opened before the spec loaded (VeryLazy)
	M.lint(vim.api.nvim_get_current_buf(), 'BufReadPost')
end

return M
