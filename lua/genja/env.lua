
local function add_win_path(e)
    if not string.find(vim.env.PATH, e, 1, true) then
        vim.env.PATH = e .. ';' .. vim.env.PATH
    end
end

vim.env['HOME'] = (vim.env.HOME or vim.env.Userprofile or vim.uv.os_homedir())


if vim.fn.has('win32') == 1 then
    vim.env.GIT_SSH_COMMAND = 'C:/Windows/System32/OpenSSH/ssh.exe'

    add_win_path [[a:\bin]]
    add_win_path(vim.env.home .. [[\.local\bin]])
    add_win_path(vim.env.home .. [[\.cargo\bin]])


    -- {{{ detect if bash is the shell and pass it «-c» instead of «/s /c» that works for cmd.exe
    --[[ {{{
    Started from a bash (Shuttlecraft, Git Bash), 'shell' comes from $SHELL;
    nvim 0.12 keeps cmd.exe's flags with it, so `bash /s /c cmd` fails.
    nvim 0.13 sets these bash values itself.
    }}} --]]
    local shell = vim.fn.fnamemodify(vim.o.shell:gsub('"', ''), ':t:r'):lower()
    if (shell == 'bash' or shell == 'sh') and vim.o.shellcmdflag:find('/c', 1, true) then
        vim.o.shellcmdflag = '-c'
        vim.o.shellquote = ''
        vim.o.shellxquote = ''
        vim.o.shellpipe = '2>&1| tee'
        vim.o.shellredir = '>%s 2>&1'
    end
    -- }}}
else
    -- vim.env.SSH_AUTH_SOCK = vim.fn.expand("~/.ssh/agent.sock")
end
