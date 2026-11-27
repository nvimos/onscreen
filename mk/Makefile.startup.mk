# Startup benchmark, trace and ranked report (lazy.nvim profile + nvim --startuptime).
# Included from Makefile; alone: make -f mk/Makefile.startup.mk help (from the config root)
# The root Makefile's recipes run in sh, so pwsh is set per target, not globally.

# this file, wherever it is included from; help reads its ## lines
STARTUP_MK := $(lastword $(MAKEFILE_LIST))

STARTUP_TARGETS := help startup startup-cold startup-bench startup-trace startup-rank startup-tree startup-hints startup-jitprof-plugins startup-jitprof-plugins-cat startup-jitprof-full startup-jitp \
                   startup-clean startup-flush-luac startup-flush-files startup-get-rammap
$(STARTUP_TARGETS): SHELL := pwsh.exe
$(STARTUP_TARGETS): .SHELLFLAGS := -NoProfile -NoLogo -Command

NVIM ?= nvim
N    ?= 10
TOP  ?= 25
PLUGIN ?=
MIN  ?= 1
SLOW ?= 5
# MIN that startup-hints writes into its commands
TREE_MIN ?= 3
# jit.p modes: F function with file:line, l line, a number adds that many stack levels, i1 samples every ms
# PROF=Fi1  : functions with file:line, one sample per ms. (default) 
# PROF=F3i1 : shows 3 levels of callers per line, so you can see which genja function a hot line came from.
# PROF=li1  : one entry per source line, not per function.
PROF ?= Fi1
DIR  ?= $(subst \,/,$(LOCALAPPDATA))/nvim-data/genja-startup
# vim.loader's bytecode cache: stdpath('cache')/luac
LUAC ?= $(subst \,/,$(LOCALAPPDATA))/Temp/nvim/luac
# Sysinternals RAMMap empties the standby list (the file cache); winget puts it in its Links folder
RAMMAP ?= $(subst \,/,$(LOCALAPPDATA))/Microsoft/WinGet/Links/rammap.exe

REPORT := $(CURDIR)/tests/startup/report.lua
JITPROF := $(CURDIR)/tests/startup/jitprof.lua
# quit once VeryLazy's plugins have loaded, so the run covers the whole startup
QUIT   := 'au User VeryLazy ++once lua vim.schedule(function() vim.cmd([[qa!]]) end)'

.PHONY: $(STARTUP_TARGETS)

# the root Makefile sets its own goal after the include; this one counts when run alone
.DEFAULT_GOAL ?= help

##@ startup

startup: startup-trace startup-rank ## trace one start and print the ranked report

startup-cold: startup-flush-luac startup-flush-files startup-trace startup-rank ## same, after emptying the lua and file caches

startup-bench: ## time N starts to VeryLazy, min avg max
	@$$t = [Collections.Generic.List[double]]::new(); foreach ($$i in 1..$(N)) { $$w = [Diagnostics.Stopwatch]::StartNew(); $(NVIM) -c $(QUIT); $$t.Add($$w.Elapsed.TotalMilliseconds) }; $$m = $$t | Measure-Object -Minimum -Average -Maximum; '{0,3} {1:F0} ms' -f 'min', $$m.Minimum; '{0,3} {1:F0} ms' -f 'avg', $$m.Average; '{0,3} {1:F0} ms' -f 'max', $$m.Maximum

startup-trace: ## one start with --startuptime and the lazy profile, logs to DIR
	@New-Item -ItemType Directory -Force '$(DIR)' | Out-Null
	@Remove-Item '$(DIR)/startuptime.log', '$(DIR)/lazy.tsv', '$(DIR)/lazy-stats.txt' -ErrorAction SilentlyContinue; exit 0
	@$$env:GENJA_STARTUP_DIR = '$(DIR)'; $(NVIM) --startuptime '$(DIR)/startuptime.log' -c 'luafile $(REPORT)'

startup-rank: ## rank the logged items by time, TOP per table, items under MIN ms left out
	@$(NVIM) --clean -l '$(REPORT)' rank '$(DIR)' $(TOP) '' $(MIN) | Tee-Object '$(DIR)/report.txt'

startup-tree: ## one plugin's lazy profile as a tree, items under MIN ms left out
	@$(NVIM) --clean -l '$(REPORT)' rank '$(DIR)' $(TOP) '$(PLUGIN)' $(MIN)

# --cmd starts the sampler before init.vim; it stops and writes once VeryLazy's plugins have loaded,
# the last startup event (lazy fires it after UIEnter). Each run also leaves DIR/jitprof.txt (last run, with %).
startup-jitprof-plugins: ## sample N starts, median and mean per plugin and config line, items under MIN ms left out
	@Remove-Item -Recurse -Force '$(DIR)/jitprof-runs' -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force '$(DIR)/jitprof-runs' | Out-Null
	@$$env:GENJA_STARTUP_DIR = '$(DIR)'; $$env:GENJA_STARTUP_SCOPE = 'plugins'; foreach ($$i in 1..$(N)) { $$env:GENJA_STARTUP_RAW = '$(DIR)/jitprof-runs/run-{0:D3}.tsv' -f $$i; $(NVIM) --cmd 'luafile $(JITPROF)' }
	@$(NVIM) --clean -l '$(REPORT)' jitavg '$(DIR)/jitprof-runs' $(TOP) $(MIN) plugins | Tee-Object '$(DIR)/jitprof-plugins.txt'

startup-jitprof-plugins-cat: ## print the last jitprof-plugins.txt and jitprof.txt from DIR
	@foreach ($$f in '$(DIR)/jitprof-plugins.txt', '$(DIR)/jitprof.txt') { if (Test-Path $$f) { "== $$f"; Get-Content $$f; '' } }

startup-jitprof-full: ## sample N starts, median and mean per line including nvim runtime, not lazy, items under MIN ms left out
	@Remove-Item -Recurse -Force '$(DIR)/jitprof-full-runs' -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force '$(DIR)/jitprof-full-runs' | Out-Null
	@$$env:GENJA_STARTUP_DIR = '$(DIR)'; $$env:GENJA_STARTUP_SCOPE = 'full'; foreach ($$i in 1..$(N)) { $$env:GENJA_STARTUP_RAW = '$(DIR)/jitprof-full-runs/run-{0:D3}.tsv' -f $$i; $(NVIM) --cmd 'luafile $(JITPROF)' }
	@$(NVIM) --clean -l '$(REPORT)' jitavg '$(DIR)/jitprof-full-runs' $(TOP) $(MIN) full | Tee-Object '$(DIR)/jitprof-full.txt'

startup-jitp: ## sample one start with plain jit.p, PROF picks the mode
	@New-Item -ItemType Directory -Force '$(DIR)' | Out-Null
	@$(NVIM) --cmd 'lua require([[jit.p]]).start([[$(PROF)]], [[$(DIR)/jitp.txt]])' -c 'au User VeryLazy ++once lua vim.schedule(function() require([[jit.p]]).stop(); vim.cmd([[qa!]]) end)'
	@Get-Content '$(DIR)/jitp.txt'

startup-hints: ## startup-tree commands for the SLOW slowest plugins
	@$(NVIM) --clean -l '$(REPORT)' hints '$(DIR)' $(SLOW) $(TREE_MIN)

##@ other

help: ## this list
	@Select-String -Path '$(STARTUP_MK)' -Pattern '^##@ (.*)', '^([a-z-]+):.*## (.*)' | ForEach-Object { $$g = $$_.Matches[0].Groups; if ($$_.Line.StartsWith('##@')) { ''; $$g[1].Value } else { '  {0,-24} {1}' -f $$g[1].Value, $$g[2].Value } }

startup-clean: ## delete the logs in DIR
	@Remove-Item -Recurse -Force '$(DIR)' -ErrorAction SilentlyContinue; exit 0

startup-flush-luac: ## delete the lua bytecode cache, the next start recompiles
	@if (Test-Path '$(LUAC)') { Remove-Item -Recurse -Force '$(LUAC)'; 'removed $(LUAC)' }

startup-get-rammap: ## install sysinternals rammap with winget, for startup-flush-files
	@if (Test-Path '$(RAMMAP)') { exit 0 }; winget install --id Microsoft.Sysinternals.RAMMap --exact --silent --accept-package-agreements --accept-source-agreements; if ($$LASTEXITCODE -ne 0) { exit $$LASTEXITCODE }; 'installed $(RAMMAP)'

# one sudo (one UAC prompt) for all three; RAMMap shows its EULA on the first run
startup-flush-files: ## empty the windows file cache with rammap, asks for admin
	@if (-not (Test-Path '$(RAMMAP)')) { Write-Error '$(RAMMAP) not found: make startup-get-rammap'; exit 1 }
	sudo pwsh.exe -NoProfile -Command "& '$(RAMMAP)' -Ew; & '$(RAMMAP)' -Es; & '$(RAMMAP)' -Et"
