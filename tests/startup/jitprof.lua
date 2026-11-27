-- Sampling profile of one start for Makefile.startup.mk (startup-jitprof), run with --cmd before
-- init.vim. Every millisecond it records the Lua call stack; after VeryLazy it writes
-- GENJA_STARTUP_DIR/jitprof.txt and quits. jit.p alone only names the leaf, mostly nvim's loader;
-- here each sample is also charged to the nearest plugin or config frame that caused it.
local SRC = 'tests/startup/jitprof.lua: '

local profile = require('jit.profile')

local DIR = vim.env.GENJA_STARTUP_DIR or '.'
local TOP = tonumber(vim.env.GENJA_STARTUP_TOP) or 25
local MIN = tonumber(vim.env.GENJA_STARTUP_MIN) or 1
local DEPTH = 60
-- full: the line table keeps every frame, nvim's runtime and lazy.nvim too; else plugin and config only
local FULL = vim.env.GENJA_STARTUP_SCOPE == 'full'

local base = (vim.env.LOCALAPPDATA or ''):gsub('\\', '/')
local CONFIG = base .. '/nvim/'
local LAZY = base .. '/nvim-data/lazy/'

local total = 0
local owners = {} -- owner -> samples
local lines = {} -- plugin or config line -> samples at or below it
local selfs = {} -- line -> samples where it is the lowest counted frame (wrappers get ~0)
local leaves = {} -- leaf line -> samples

local function add(t, k, n)
    t[k] = (t[k] or 0) + n
end

local LAZY_CORE = LAZY .. 'lazy.nvim/'

-- lazy.nvim's own frames: nothing to fix there, so the full variant leaves them out and their time
-- goes to the line that called into lazy
local function is_lazy_core(frame)
    return vim.startswith((frame:gsub('\\', '/')), LAZY_CORE)
end

-- owner of a frame: a plugin name or a config file; nvim's runtime and lazy.nvim are nil (skipped),
-- except in the full variant, where nvim's runtime owns its frames like any plugin
local function owner_of(frame)
    local path = frame:gsub('\\', '/')
    if vim.startswith(path, LAZY) then
        local name = path:sub(#LAZY + 1):match('^([^/]+)')
        if name == 'lazy.nvim' then
            return nil
        end
        return name
    end
    if vim.startswith(path, CONFIG .. 'plug-wip/') then
        return path:sub(#CONFIG + 10):match('^([^/]+)')
    end
    if vim.startswith(path, CONFIG) then
        return path:sub(#CONFIG + 1):match('^([^:]+)')
    end
    if FULL then
        return 'nvim runtime'
    end
    return nil
end

local function short(frame)
    local path = frame:gsub('\\', '/')
    path = path:gsub(vim.pesc(LAZY), 'lazy/')
    path = path:gsub(vim.pesc(CONFIG), '')
    return path
end

local function on_sample(thread, samples, _)
    total = total + samples
    local stack = profile.dumpstack(thread, 'plZ;', DEPTH)
    local owner = nil
    local seen = {}
    local first = true
    for frame in stack:gmatch('[^;]+') do
        if not (FULL and is_lazy_core(frame)) then
            if first then
                add(leaves, short(frame), samples)
                first = false
            end
            local o = owner_of(frame)
            if o and not owner then
                owner = o
                add(selfs, short(frame), samples)
            end
            -- count a line once per sample, even when recursion repeats it
            if (o or FULL) and not seen[frame] then
                seen[frame] = true
                add(lines, short(frame), samples)
            end
        end
    end
    if not owner and FULL then
        -- only lazy.nvim on the stack (its own autocmds): left out like its frames
        return
    end
    if not owner then
        if stack:find('lazy.nvim', 1, true) then
            owner = 'lazy.nvim'
        else
            owner = 'nvim runtime'
        end
    end
    add(owners, owner, samples)
end

local function sorted(t)
    local rows = {}
    for k, v in pairs(t) do
        table.insert(rows, { name = k, n = v })
    end
    table.sort(rows, function(a, b)
        return a.n > b.n
    end)
    return rows
end

local function section(out, title, t)
    table.insert(out, '')
    table.insert(out, title)
    table.insert(out, ('%6s %5s  %s'):format('ms', '%', 'where'))
    local rows = sorted(t)
    for i = 1, math.min(TOP, #rows) do
        local r = rows[i]
        if r.n < MIN then
            break
        end
        table.insert(out, ('%6d %4.0f%%  %s'):format(r.n, 100 * r.n / total, r.name))
    end
end

-- lines with their total (at or below) and self time, sorted by total
local function lines_section(out, title)
    table.insert(out, '')
    table.insert(out, title)
    table.insert(out, ('%6s %6s %5s  %s'):format('total', 'self', '%', 'where'))
    local rows = sorted(lines)
    for i = 1, math.min(TOP, #rows) do
        local r = rows[i]
        if r.n < MIN then
            break
        end
        local s = selfs[r.name] or 0
        table.insert(out, ('%6d %6d %4.0f%%  %s'):format(r.n, s, 100 * r.n / total, r.name))
    end
end

local function write_file(path, rows)
    local f, err = io.open(path, 'w')
    if not f then
        io.stderr:write(SRC .. 'cannot write ' .. path .. ': ' .. tostring(err) .. '\n')
        return
    end
    f:write(table.concat(rows, '\n'), '\n')
    f:close()
end

local function write()
    local scope = (FULL and 'full' or 'plugins')
    local out = { ('%s: %d samples, 1 ms each, from before init.vim to VeryLazy'):format(scope, total) }
    if FULL then
        section(out, 'by owner: the plugin, config file or nvim runtime the sample was taken in, lazy.nvim left out', owners)
    else
        section(out, 'by owner: nearest plugin or config frame on the stack', owners)
    end
    if FULL then
        lines_section(out, 'all lines but lazy.nvim: total at or below the line, self in the line itself')
    else
        lines_section(out, 'plugin and config lines: total at or below the line, self in the line or the nvim and lazy code it calls')
    end
    section(out, 'leaves: where the time is spent', leaves)
    write_file(DIR .. '/jitprof.txt', out)

    -- raw rows for startup-jitprof-plugins: section, name, ms
    local raw = { 'total\t\t' .. total }
    for section, t in pairs({ owners = owners, lines = lines, self = selfs, leaves = leaves }) do
        for name, n in pairs(t) do
            table.insert(raw, section .. '\t' .. name .. '\t' .. n)
        end
    end
    write_file(vim.env.GENJA_STARTUP_RAW or (DIR .. '/jitprof.tsv'), raw)
end

profile.start('li1', on_sample)

local done = false
local function finish()
    if done then
        return
    end
    done = true
    profile.stop()
    local ok, err = pcall(write)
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
