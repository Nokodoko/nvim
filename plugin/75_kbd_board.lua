-- Phone shortcut board (Termux extra-keys on the Pixel).
--
-- While neovim runs in a terminal that was ssh'd in from the phone, the phone
-- shows its vim board instead of the shell one. `kbd-board` (in ~/.local/bin,
-- from icarus_mobile/phone/kbd-autohide) does the switch and is a no-op for
-- any other terminal, so nothing here needs to know where it is running.
--
-- The board's two-step shortcuts are completed here, because a Termux key can
-- only send fixed keys:
--
--   head  <F2>  start a linewise selection; `norm` (<Esc>) then presses
--               <Right>, the tag wrap of lua/xml_surround.lua, instead of
--               dropping the selection
--   inc   <F8>  the same, ending in g<C-a>: number the selected lines upward
--
-- The <Esc> override lasts for that one selection only: it is removed when it
-- fires and when visual mode ends any other way.

-- A command run over ssh (`ssh host nvim`, the icarus TUI's editor) has no
-- ~/.local/bin on PATH, so the installed path is tried too.
local kbd_board = vim.fn.exepath('kbd-board')
if kbd_board == '' then kbd_board = vim.fn.expand('~/.local/bin/kbd-board') end

local function signal(name)
  if vim.env.SSH_CONNECTION == nil or vim.fn.executable(kbd_board) ~= 1 then return end
  vim.fn.jobstart({ kbd_board, name }, { detach = true })
end

local group = vim.api.nvim_create_augroup('kbd_board', { clear = true })
vim.api.nvim_create_autocmd({ 'VimEnter', 'VimResume' }, {
  group = group,
  callback = function() signal('vim') end,
  desc = 'kbd_board: phone shows the vim board',
})
vim.api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, {
  group = group,
  callback = function() signal('default') end,
  desc = 'kbd_board: phone returns to the shell board',
})

local pending = vim.api.nvim_create_augroup('kbd_board_pending', { clear = true })

--- Start a linewise selection whose <Esc> runs `finish` on it.
local function select_then(finish)
  local buf = vim.api.nvim_get_current_buf()
  local keys = vim.api.nvim_replace_termcodes(finish, true, false, true)
  local function disarm()
    vim.api.nvim_clear_autocmds({ group = pending })
    pcall(vim.keymap.del, 'x', '<Esc>', { buffer = buf })
  end
  disarm()
  vim.keymap.set('x', '<Esc>', function()
    disarm()
    -- 'm' remaps: <Right> has to reach the buffer-local tag-wrap mapping.
    vim.api.nvim_feedkeys(keys, 'm', false)
  end, { buffer = buf, nowait = true, desc = 'kbd_board: finish the pending shortcut' })
  vim.api.nvim_create_autocmd('ModeChanged', {
    group = pending,
    callback = function()
      if not vim.v.event.new_mode:match('^[vV\22]') then disarm() end
    end,
  })
  vim.cmd('normal! V')
end

vim.keymap.set('n', '<F2>', function() select_then('<Right>') end, { desc = 'Phone board: head (select lines, Esc wraps in a tag)' })
vim.keymap.set('n', '<F8>', function() select_then('g<C-a>') end, { desc = 'Phone board: inc (select lines, Esc numbers them)' })
