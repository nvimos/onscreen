
local function GenjaColors()
        vim.cmd [[
        highlight Normal guibg=#0D1117  guifg=#C0CAF5 ctermbg=233 ctermfg=153 " Tokyo Night GitHub Dark
        highlight TabLine      guibg=#0D1117 guifg=#485c73 
        highlight TabLineFill  guibg=#0D1117 guifg=#485c73 
        highlight TabLineSel   guibg=#0D1117 guifg=#C0CAF5 
        highlight StatusLineNC guibg=#191317 guifg=#485c73   gui=none  cterm=none
        highlight StatusLine   guibg=#191317 guifg=#C0CaF5   gui=none  cterm=none
        ]]
        vim.cmd('source ' ..  vim.fn.stdpath('config') .. '/lua/genja/hilite.vim')
        require('genja.api').Safeload('genja.hilite', function(m) m.setup() end)
end
vim.api.nvim_create_autocmd('ColorScheme', {
    group = vim.api.nvim_create_augroup('GenjaHilite', { clear = true }),
    callback = GenjaColors,
})
vim.cmd [[colorscheme lunaperche]]
GenjaColors()
