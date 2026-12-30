-- ┌────────────────────┐
-- │ Welcome to MiniMax │
-- └────────────────────┘
--
-- This is a config designed to mostly use MINI. It provides out of the box
-- a stable, polished, and feature rich Neovim experience. Its structure:
--
-- ├ init.lua          Initial (this) file executed during startup
-- ├ plugin/           Files automatically sourced during startup
-- ├── 10_options.lua  Built-in Neovim behavior
-- ├── 20_keymaps.lua  Custom mappings
-- ├── 30_mini.lua     MINI configuration
-- ├── 40_plugins.lua  Plugins outside of MINI
-- ├ snippets/         User defined snippets (has demo file)
-- ├ after/            Files to override behavior added by plugins
-- ├── ftplugin/       Files for filetype behavior (has demo file)
-- ├── lsp/            Language server configurations (has demo file)
-- ├── snippets/       Higher priority snippet files (has demo file)
--
-- Config files are meant to be read, preferably inside a Neovim instance running
-- this config and opened at its root. This will help you better understand your
-- setup. Start with this file. Any order is possible, prefer the one listed above.
-- Ways of navigating your config:
-- - `<Space>` + `e` + (one of) `iokmp` - edit 'init.lua' or 'plugin/' files.
-- - Inside config directory: `<Space>ff` (picker) or `<Space>ed` (explorer)
-- - Navigate existing buffers with `[b`, `]b`, or `<Space>fb`.
--
-- Config files are also meant to be customized. Initially it is a baseline of
-- a working config based on MINI. Modify it to make it yours. Some approaches:
-- - Modify already existing files in a way that keeps them consistent.
-- - Add new files in a way that keeps config consistent.
--   Usually inside 'plugin/' or 'after/'.
--
-- Documentation comments like this can be found throughout the config.
-- Common conventions:
--
-- - See `:h key-notation` for key notation used.
-- - `:h xxx` means "documentation of helptag xxx". Either type text directly
--   followed by Enter or type `<Space>fh` to open a helptag fuzzy picker.
-- - "Type `<Space>fh`" means "press <Space>, followed by f, followed by h".
--   Unless said otherwise, it assumes that Normal mode is current.
-- - "See 'path/to/file'" means see open file at described path and read it.
-- - `:SomeCommand ...` or `:lua ...` means execute mentioned command.

-- Cache compiled Lua bytecode for every module and plugin/ file.
if vim.loader then vim.loader.enable() end

-- Start language servers right after the first screen is drawn instead of
-- inside startup's FileType event, so spawning gopls & co. never delays the
-- first paint. Calls made during startup are queued; later calls run directly,
-- and enable() after startup attaches already-open buffers itself.
do
  local enable, pending = vim.lsp.enable, {}
  vim.lsp.enable = function(name, flag)
    if vim.v.vim_did_enter == 1 then return enable(name, flag) end
    pending[#pending + 1] = { name, flag }
  end
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
    vim.schedule(function()
      vim.lsp.enable = enable
      for _, p in ipairs(pending) do enable(p[1], p[2]) end
    end)
  end })
end

local uv = vim.uv or vim.loop
vim.g.__startup_hrtime = uv and uv.hrtime and uv.hrtime() or nil

-- Disable unused language providers BEFORE anything else runs.
-- `require('vim._core.defaults')` probes these (and clipboard) during startup;
-- skipping them shaves real wall-clock time off every interactive launch.
vim.g.loaded_python3_provider = 0
vim.g.loaded_node_provider    = 0
vim.g.loaded_perl_provider    = 0
vim.g.loaded_ruby_provider    = 0

-- Bootstrap 'mini.nvim' manually in a way that it gets managed by 'mini.deps'
local mini_path = vim.fn.stdpath('data') .. '/site/pack/deps/start/mini.nvim'
if not vim.loop.fs_stat(mini_path) then
  vim.cmd('echo "Installing `mini.nvim`" | redraw')
  local origin = 'https://github.com/nvim-mini/mini.nvim'
  local clone_cmd = { 'git', 'clone', '--filter=blob:none', origin, mini_path }
  vim.fn.system(clone_cmd)
  vim.cmd('packadd mini.nvim | helptags ALL')
  vim.cmd('echo "Installed `mini.nvim`" | redraw')
end


-- Plugin manager. Set up immediately for `now()`/`later()` helpers.
-- Example usage:
-- - `MiniDeps.add('...')` - use inside config to add a plugin
-- - `:DepsUpdate` - update all plugins
-- - `:DepsSnapSave` - save a snapshot of currently active plugins
--
-- See also:
-- - `:h MiniDeps-overview` - how to use it
-- - `:h MiniDeps-commands` - all available commands
-- - 'plugin/30_mini.lua' - more details about 'mini.nvim' in general
require('mini.deps').setup()
-- require('n0ko.config.autocommands')

-- Define config table to be able to pass data between scripts
_G.Config = {}

-- Define custom autocommand group and helper to create an autocommand.
-- Autocommands are Neovim's way to define actions that are executed on events
-- (like creating a buffer, setting an option, etc.).
--
-- See also:
-- - `:h autocommand`
-- - `:h nvim_create_augroup()`
-- - `:h nvim_create_autocmd()`
local gr = vim.api.nvim_create_augroup('custom-config', {})
_G.Config.new_autocmd = function(event, pattern, callback, desc)
  local opts = { group = gr, pattern = pattern, callback = callback, desc = desc }
  vim.api.nvim_create_autocmd(event, opts)
end

-- Some plugins and 'mini.nvim' modules only need setup during startup if Neovim
-- is started like `nvim -- path/to/file`, otherwise delaying setup is fine
_G.Config.now_if_args = vim.fn.argc(-1) > 0 and MiniDeps.now or MiniDeps.later


-- LSP buffer-local keymaps applied to every attached server.
-- In Neovim 0.11+ bare `gd` is no longer an LSP default (replaced by `grd`),
-- so without this autocmd `gd` falls through to vim's built-in goto-local-declaration,
-- which only searches the current function and never jumps to library/module source.
vim.api.nvim_create_autocmd('LspAttach', {
  group = vim.api.nvim_create_augroup('user-lsp-attach', { clear = true }),
  callback = function(ev)
    local opts = { buffer = ev.buf, silent = true }
    vim.keymap.set('n', 'gd', vim.lsp.buf.definition,        vim.tbl_extend('force', opts, { desc = 'LSP: Goto definition' }))
    vim.keymap.set('n', 'gD', vim.lsp.buf.declaration,       vim.tbl_extend('force', opts, { desc = 'LSP: Goto declaration' }))
    vim.keymap.set('n', 'gi', vim.lsp.buf.implementation,    vim.tbl_extend('force', opts, { desc = 'LSP: Goto implementation' }))
    vim.keymap.set('n', 'gy', vim.lsp.buf.type_definition,   vim.tbl_extend('force', opts, { desc = 'LSP: Goto type definition' }))
    vim.keymap.set('n', 'K',  vim.lsp.buf.hover,             vim.tbl_extend('force', opts, { desc = 'LSP: Hover' }))
    -- Remove Neovim 0.11+ default `gr*` mappings so bare `gr` fires without `timeoutlen` lag.
    pcall(vim.keymap.del, 'n', 'grr')
    pcall(vim.keymap.del, 'n', 'gri')
    pcall(vim.keymap.del, 'n', 'grn')
    pcall(vim.keymap.del, 'n', 'gra')
    pcall(vim.keymap.del, 'n', 'grd')
    vim.keymap.set('n', 'gr', function()
      local ok, _ = pcall(require, 'telescope.builtin')
      if ok then vim.cmd('Telescope lsp_references theme=ivy') else vim.lsp.buf.references() end
    end, vim.tbl_extend('force', opts, { desc = 'LSP: References' }))
  end,
})

-- NOTE: GET LSP WORKING
vim.lsp.enable('terraform-ls')
vim.lsp.config('terraform-ls', {
  cmd = { 'terraform-ls', 'serve' },
  settings = {
    terraform = {
      runtime = {
        version = '0.38.3'
      }
    }
  },
  ignore = { 'ignoreSingleFileWarning' },
  filetypes = { 'terraform', 'terraform-vars' },
})

-- Keep your existing lua_ls configuration
vim.lsp.enable('lua_ls')
vim.lsp.config('lua_ls', {
  settings = {
    Lua = {
      runtime = {
        version = 'LuaJIT',
      }
    },
  filetypes = { 'lua' },
  }
})

-- 3. BASH LANGUAGE SERVER (bashls)
vim.lsp.enable('bashls')
vim.lsp.config('bashls', {
  cmd = { 'bash-language-server', 'start' },
  settings = {
    bashIde = {
      globPattern = vim.env.GLOB_PATTERN or '*@(.sh|.inc|.bash|.command)',
    },
  },
  filetypes = { 'sh', 'bash' },
  root_markers = { '.git' },
})

-- 4. PYTHON LANGUAGE SERVER (basedpyright)
vim.lsp.enable('basedpyright')
vim.lsp.config('basedpyright', {
  cmd = { 'basedpyright-langserver', '--stdio' },
  filetypes = { 'python' },
  root_markers = {
    'pyrightconfig.json',
    'pyproject.toml',
    'setup.py',
    'setup.cfg',
    'requirements.txt',
    'Pipfile',
    '.git',
  },
  settings = {
    basedpyright = {
      analysis = {
        autoSearchPaths = true,
        useLibraryCodeForTypes = true,
        diagnosticMode = 'openFilesOnly',
      },
    },
  },
  on_attach = function(client, bufnr)
    vim.api.nvim_buf_create_user_command(bufnr, 'LspPyrightOrganizeImports', function()
      local params = {
        command = 'basedpyright.organizeimports',
        arguments = { vim.uri_from_bufnr(bufnr) },
      }

      -- Using client.request() directly because "basedpyright.organizeimports" is private
      -- (not advertised via capabilities), which client:exec_cmd() refuses to call.
      -- https://github.com/neovim/neovim/blob/c333d64663d3b6e0dd9aa440e433d346af4a3d81/runtime/lua/vim/lsp/client.lua#L1024-L1030
      ---@diagnostic disable-next-line: param-type-mismatch
      client.request('workspace/executeCommand', params, nil, bufnr)
    end, {
      desc = 'Organize Imports',
    })

--------------------------------------------------
    -- A buffer-local user command (these opts are user-command opts; the old
    -- nvim_buf_set_keymap call was missing its mode argument and errored).
    vim.api.nvim_buf_create_user_command(bufnr, 'LspPyrightSetPythonPath', function(opts)
      for _, c in ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = 'basedpyright' })) do
        c.settings = vim.tbl_deep_extend('force', c.settings or {}, { python = { pythonPath = opts.args } })
        c:notify('workspace/didChangeConfiguration', { settings = c.settings })
      end
    end, {
      desc = 'Reconfigure basedpyright with the provided python path',
      nargs = 1,
      complete = 'file',
    })
  end,
})

-- GO LANGUAGE SERVER (gopls)
-- ~/go/bin is not always on the PATH nvim inherits (e.g. launched from dmenu), so fall back to it.
vim.lsp.enable('gopls')
vim.lsp.config('gopls', {
  cmd = { vim.fn.exepath('gopls') ~= '' and 'gopls' or vim.fn.expand('~/go/bin/gopls') },
  filetypes = { 'go', 'gomod', 'gowork', 'gotmpl' },
  root_markers = { 'go.work', 'go.mod', '.git' },
  settings = {
    gopls = {
      gofumpt = true,
      staticcheck = true,
      analyses = { unusedparams = true, shadow = true },
    },
  },
})

-- 5. JAVASCRIPT/TYPESCRIPT LANGUAGE SERVER (ts_ls)
vim.lsp.enable('ts_ls')
vim.lsp.config('ts_ls', {
  cmd = { 'typescript-language-server', '--stdio' },
  filetypes = { 'javascript', 'javascriptreact', 'typescript', 'typescriptreact' },
  root_markers = { 'tsconfig.json', 'jsconfig.json', 'package.json', '.git' },
  settings = {
    typescript = {
      inlayHints = {
        includeInlayParameterNameHints = 'all',
        includeInlayFunctionParameterTypeHints = true,
        includeInlayVariableTypeHints = true,
      },
    },
    javascript = {
      inlayHints = {
        includeInlayParameterNameHints = 'all',
        includeInlayFunctionParameterTypeHints = true,
        includeInlayVariableTypeHints = true,
      },
    },
  },
})

-- 6. C / C++ / CUDA LANGUAGE SERVER (clangd)
-- clangd handles c, cpp and cuda (.cu). For CUDA it needs the toolkit's
-- include dir so cuda_runtime.h & friends resolve; we probe the usual
-- locations and only add the flag when the header actually exists, so hosts
-- without a CUDA toolkit still get working C/C++ clangd. Include flags go in
-- init_options.fallbackFlags (clangd's mechanism), NOT as bare CLI args.
local function cuda_fallback_flags()
  local candidates = { '/opt/cuda/include', '/usr/local/cuda/include', '/usr/cuda/include' }
  local env = vim.env.CONDA_PREFIX or vim.env.CUDA_HOME
  if env then table.insert(candidates, env .. '/include') end
  for _, dir in ipairs(candidates) do
    if vim.fn.isdirectory(dir) == 1 and vim.fn.filereadable(dir .. '/cuda_runtime.h') == 1 then
      return { '-I' .. dir, '--cuda-gpu-arch=sm_52' }
    end
  end
  return { '--cuda-gpu-arch=sm_52' }
end

vim.lsp.enable('clangd')
vim.lsp.config('clangd', {
  cmd = { 'clangd', '--background-index', '--clang-tidy', '--header-insertion=never' },
  filetypes = { 'c', 'cpp', 'cuda', 'objc', 'objcpp' },
  root_markers = { 'compile_commands.json', 'compile_flags.txt', '.git', '.clangd' },
  init_options = {
    clangdFileStatus = true,
    fallbackFlags = cuda_fallback_flags(),
  },
  single_file_support = true,
})
