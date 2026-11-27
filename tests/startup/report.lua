-- Startup report for Makefile.startup.mk.
-- In the configured nvim (luafile, GENJA_STARTUP_DIR set): after VeryLazy, dump lazy.nvim's
-- profile tree and stats to DIR, then quit. With `nvim --clean -l report.lua <mode> ...`:
--   rank DIR TOP [PLUGIN MIN]  the logs ranked by self time, or one plugin's tree
--   hints DIR COUNT MIN        startup-tree commands for the slowest plugins
--   jitavg RUNS TOP MIN SCOPE  median and mean over tests/startup/jitprof.lua's raw runs
local SRC = 'tests/startup/report.lua: '

-- an entry still open when we dump holds a start hrtime, not a duration
local OPEN_NS = 60 * 1e9

local function label(data)
    if type(data) ~= 'table' then
        return tostring(data)
    end
    local keys = vim.tbl_keys(data)
    table.sort(keys)
    local parts = {}
    if data.plugin then
        table.insert(parts, 'plugin ' .. tostring(data.plugin))
    end
    for _, k in ipairs(keys) do
        if k ~= 'plugin' then
            table.insert(parts, k .. ' ' .. tostring(data[k]))
        end
    end
    return table.concat(parts, '  ')
end

-- rows: self ns, total ns, depth, label, nearest plugin
local function walk(entry, depth, plugin, rows)
    if entry.time > OPEN_NS then
        return
    end
    -- lazy's marker for the whole startup, not work of its own
    if type(entry.data) == 'table' and entry.data.start == 'startuptime' then
        return
    end
    local kids = 0
    for _, child in ipairs(entry) do
        if child.time <= OPEN_NS then
            kids = kids + child.time
        end
    end
    if type(entry.data) == 'table' and entry.data.plugin then
        plugin = entry.data.plugin
    end
    table.insert(rows, { entry.time - kids, entry.time, depth, label(entry.data), plugin or '' })
    for _, child in ipairs(entry) do
        walk(child, depth + 1, plugin, rows)
    end
end

local function write(path, lines)
    local f, err = io.open(path, 'w')
    if not f then
        vim.notify(SRC .. 'cannot write ' .. path .. ': ' .. tostring(err), vim.log.levels.ERROR)
        return
    end
    f:write(table.concat(lines, '\n'), '\n')
    f:close()
end

local function dump(dir)
    local rows = {}
    local root = require('lazy.core.util')._profiles[1]
    for _, child in ipairs(root) do
        walk(child, 0, nil, rows)
    end
    local lines = {}
    for _, r in ipairs(rows) do
        local name = r[4]:gsub('[\t\n]', ' ')
        table.insert(lines, ('%.3f\t%.3f\t%d\t%s\t%s'):format(r[1] / 1e6, r[2] / 1e6, r[3], name, r[5]))
    end
    write(dir .. '/lazy.tsv', lines)

    local s = require('lazy').stats()
    write(dir .. '/lazy-stats.txt', {
        ('%.1f\t%d\t%d'):format(s.startuptime, s.loaded, s.count),
    })
end

local function collect()
    local dir = vim.env.GENJA_STARTUP_DIR
    if not dir or dir == '' then
        vim.notify(SRC .. 'GENJA_STARTUP_DIR is not set', vim.log.levels.ERROR)
        return
    end
    local done = false
    local function finish()
        if done then
            return
        end
        done = true
        local ok, err = pcall(dump, dir)
        if not ok then
            io.stderr:write(SRC .. tostring(err) .. '\n')
        end
        vim.cmd('qa!')
    end
    vim.api.nvim_create_autocmd('User', {
        pattern = 'VeryLazy',
        once = true,
        callback = function()
            vim.schedule(finish)
        end,
    })
    -- VeryLazy never comes without a UI; don't hang the make run
    vim.defer_fn(finish, 15000)
end

-- rank mode -----------------------------------------------------------------

local function short(name)
    name = name:gsub('\\', '/')
    local base = (vim.env.LOCALAPPDATA or ''):gsub('\\', '/')
    if base ~= '' then
        name = name:gsub(vim.pesc(base .. '/nvim-data/lazy/'), 'lazy/')
        name = name:gsub(vim.pesc(base .. '/nvim/'), '')
    end
    return name
end

local function read_lazy(dir)
    local rows = {}
    local f = io.open(dir .. '/lazy.tsv', 'r')
    if not f then
        return rows
    end
    for line in f:lines() do
        local self, total, depth, name, plugin = line:match('^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$')
        if self then
            table.insert(rows, {
                self = tonumber(self),
                total = tonumber(total),
                depth = tonumber(depth),
                name = short(name),
                plugin = plugin,
            })
        end
    end
    f:close()
    return rows
end

-- three numbers: sourcing or require (self+sourced, self); two: a startup step (elapsed)
local function read_startuptime(dir)
    local rows, last = {}, 0
    local f = io.open(dir .. '/startuptime.log', 'r')
    if not f then
        return rows, last
    end
    for line in f:lines() do
        local clock, total, self, name = line:match('^(%d+%.%d+)%s+(%d+%.%d+)%s+(%d+%.%d+):%s+(.*)$')
        if not clock then
            clock, self, name = line:match('^(%d+%.%d+)%s+(%d+%.%d+):%s+(.*)$')
            total = self
        end
        if clock then
            last = tonumber(clock)
            table.insert(rows, { self = tonumber(self), total = tonumber(total), name = short(name) })
        end
    end
    f:close()
    return rows, last
end

local function by_self(a, b)
    return a.self > b.self
end

local function out(s)
    io.stdout:write(s or '', '\n')
end

-- rows are sorted by self time, so the first one under min ends the table
local function table_of(title, rows, top, min)
    out('')
    out(title)
    out(('%8s %8s  %s'):format('self ms', 'total ms', 'item'))
    for i = 1, math.min(top, #rows) do
        local r = rows[i]
        if r.self < min then
            break
        end
        out(('%8.2f %8.2f  %s'):format(r.self, r.total, r.name))
    end
end

-- the subtree under each `plugin <name>` entry, in load order, items under min ms left out
local function tree(rows, plugin, min)
    local head = 'plugin ' .. plugin
    local found = false
    local i = 1
    while i <= #rows do
        local r = rows[i]
        if r.name == head or vim.startswith(r.name, head .. '  ') then
            found = true
            out('')
            out(('%8s %8s  %s'):format('self ms', 'total ms', 'item'))
            local j = i
            while j <= #rows and (j == i or rows[j].depth > r.depth) do
                local c = rows[j]
                if c.total >= min then
                    local indent = string.rep('  ', c.depth - r.depth)
                    out(('%8.2f %8.2f  %s%s'):format(c.self, c.total, indent, c.name))
                end
                j = j + 1
            end
            i = j
        else
            i = i + 1
        end
    end
    if not found then
        out(SRC .. 'no plugin ' .. plugin .. ' in the lazy profile')
    end
end

-- self time summed per plugin, largest first
local function plugin_sums(lazy)
    local sums, order = {}, {}
    for _, r in ipairs(lazy) do
        if r.plugin ~= '' then
            if not sums[r.plugin] then
                sums[r.plugin] = 0
                table.insert(order, r.plugin)
            end
            sums[r.plugin] = sums[r.plugin] + r.self
        end
    end
    local plugins = {}
    for _, name in ipairs(order) do
        table.insert(plugins, { self = sums[name], total = sums[name], name = name })
    end
    table.sort(plugins, by_self)
    return plugins
end

-- a startup-tree command for each of the slowest plugins that has its own `plugin <name>` entry
local function hints(dir, count, min)
    local lazy = read_lazy(dir)
    local heads = {}
    for _, r in ipairs(lazy) do
        local name = r.name:match('^plugin (%S+)')
        if name then
            heads[name] = true
        end
    end
    local n = 0
    for _, p in ipairs(plugin_sums(lazy)) do
        if n >= count then
            break
        end
        if heads[p.name] then
            out(('make startup-tree PLUGIN=%s MIN=%s'):format(p.name, min))
            n = n + 1
        end
    end
    if n == 0 then
        out(SRC .. 'no plugins in ' .. dir .. '/lazy.tsv; run make startup-trace first')
    end
end

local function rank(dir, top, plugin, min)
    if plugin ~= '' then
        tree(read_lazy(dir), plugin, min)
        return
    end
    local stats = io.open(dir .. '/lazy-stats.txt', 'r')
    if stats then
        local ms, loaded, count = stats:read('*l'):match('^([^\t]*)\t([^\t]*)\t(.*)$')
        stats:close()
        out(('lazy: %s ms to UIEnter, %s of %s plugins loaded'):format(ms, loaded, count))
    end

    local st, last = read_startuptime(dir)
    if #st > 0 then
        out(('startuptime: %.1f ms to the last logged step'):format(last))
    end

    local lazy = read_lazy(dir)
    local plugins = plugin_sums(lazy)
    table.sort(lazy, by_self)
    table.sort(st, by_self)

    if #plugins > 0 then
        table_of('plugins (lazy, self time of everything under the plugin)', plugins, top, min)
    end
    if #lazy > 0 then
        table_of('lazy profile', lazy, top, min)
    end
    if #st > 0 then
        table_of('startuptime', st, top, min)
    end
    if #lazy == 0 and #st == 0 then
        out(SRC .. 'no logs in ' .. dir .. '; run make startup-trace first')
    end
end

-- startup-jitprof-plugins: median and mean per row over the raw files in dir; a row missing from a
-- run counts as 0 ms there, so one-off items don't look like a steady cost
local JIT_SECTIONS = {
    plugins = {
        { 'owners', 'by owner: nearest plugin or config frame on the stack' },
        { 'lines', 'plugin and config lines: total at or below the line, self in the line or the nvim and lazy code it calls' },
        { 'leaves', 'leaves: where the time is spent' },
    },
    full = {
        { 'owners', 'by owner: the plugin, config file or nvim runtime the sample was taken in, lazy.nvim left out' },
        { 'lines', 'all lines but lazy.nvim: total at or below the line, self in the line itself' },
        { 'leaves', 'leaves: where the time is spent' },
    },
}

local function median(values)
    local v = vim.deepcopy(values)
    table.sort(v)
    local n = #v
    if n % 2 == 1 then
        return v[(n + 1) / 2]
    end
    return (v[n / 2] + v[n / 2 + 1]) / 2
end

local function jitavg(dir, top, min, scope)
    local runs = {}
    for name, kind in vim.fs.dir(dir) do
        if kind == 'file' and name:match('%.tsv$') then
            table.insert(runs, dir .. '/' .. name)
        end
    end
    if #runs == 0 then
        out(SRC .. 'no runs in ' .. dir)
        return
    end

    local totals = {}
    local rows = {} -- section -> name -> { run index -> ms }
    for i, path in ipairs(runs) do
        for line in io.lines(path) do
            local section, name, n = line:match('^([^\t]*)\t([^\t]*)\t(.*)$')
            if section == 'total' then
                table.insert(totals, tonumber(n))
            elseif section then
                rows[section] = rows[section] or {}
                rows[section][name] = rows[section][name] or {}
                rows[section][name][i] = tonumber(n)
            end
        end
    end

    local sections = JIT_SECTIONS[scope]
    if not sections then
        scope = 'plugins'
        sections = JIT_SECTIONS.plugins
    end
    out(('%s: %d runs, median %.0f ms sampled per run'):format(scope, #runs, median(totals)))
    -- median over all runs, a run without the row counting as 0
    local function stats(per_run)
        local values = {}
        local sum = 0
        for i = 1, #runs do
            local v = (per_run and per_run[i]) or 0
            table.insert(values, v)
            sum = sum + v
        end
        return median(values), sum / #runs
    end

    local self_rows = rows.self or {}
    for _, s in ipairs(sections) do
        local is_lines = (s[1] == 'lines')
        local list = {}
        for name, per_run in pairs(rows[s[1]] or {}) do
            local med, mean = stats(per_run)
            local self_med = 0
            if is_lines then
                self_med = stats(self_rows[name])
            end
            table.insert(list, { name = name, med = med, mean = mean, self = self_med })
        end
        table.sort(list, function(a, b)
            return a.med > b.med
        end)
        out('')
        out(s[2])
        if is_lines then
            out(('%7s %7s %7s  %s'):format('median', 'self', 'mean', 'where'))
        else
            out(('%7s %7s  %s'):format('median', 'mean', 'where'))
        end
        for i = 1, math.min(top, #list) do
            local r = list[i]
            if r.med < min then
                break
            end
            if is_lines then
                out(('%7.1f %7.1f %7.1f  %s'):format(r.med, r.self, r.mean, r.name))
            else
                out(('%7.1f %7.1f  %s'):format(r.med, r.mean, r.name))
            end
        end
    end
end

if arg and arg[1] == 'jitavg' then
    jitavg(arg[2], tonumber(arg[3]) or 25, tonumber(arg[4]) or 1, arg[5] or 'plugins')
elseif arg and arg[1] == 'hints' then
    hints(arg[2], tonumber(arg[3]) or 5, arg[4] or '3')
elseif arg and arg[1] == 'rank' then
    rank(arg[2], tonumber(arg[3]) or 25, arg[4] or '', tonumber(arg[5]) or 1)
else
    collect()
end
