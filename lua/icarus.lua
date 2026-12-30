-- Icarus chat: ChatGPT.nvim pointed at icarus's local inference.
-- (Formerly the "ChatGPT.nvim" block in plugin/40_plugins.lua; that file now
-- only adds the plugin and calls require('icarus').setup().)
--
-- nvim-model:managed model=dsv4.1017-flare host=live
-- The chat surface is branded "Icarus" because it talks to local inference, not
-- OpenAI. The endpoint is OpenAI-compatible, so only the host + model ids
-- differ from upstream, and both are re-resolved per request (follow_icarus),
-- so neither is spelled into a request path.
--
-- Which model answers:
--   * auto (default): icarus's LIVE web model (lua/icarus_endpoint.lua) -- the
--     chat follows a /swap on its next request.
--   * pinned: a provider/model chosen in the settings panel (<C-o>, Enter on
--     `model`) or with :IcarusModel. The choice comes from a Telescope fuzzy
--     picker over GET /provider -- the same live catalog the icarus TUI and
--     web-ui pickers show -- so a model name can never be typed wrong. Only
--     entries nvim can actually call are listed: `local` providers that
--     settings.json gives a base_url. Cloud providers (claude-code, codex,
--     gemini) run on OAuth/CLI transports that an OpenAI request cannot reach.
--     The pin persists across restarts in stdpath('state').
--
-- Every label that NAMES the model (border title, banner tagline, settings
-- panel) is repainted from the same resolve by refresh_label, so the label can
-- never name a model the editor is not calling. Labels show the display alias
-- (MODEL_ALIAS), never the wire id.
--
-- api_key_cmd is mandatory -- loadRequiredConfig warns and bails without a
-- key -- and the monty proxy ENFORCES it (401 "missing or wrong API key"), so
-- it must be the real lane key. *_cmd is split on whitespace and exec'd with no
-- shell, so it cannot expand $VAR or ~: cat takes the absolute path. The key is
-- read once here, then overridden per request by follow_icarus.
--
-- Reasoning suppression: every request sends chat_template_kwargs
-- `enable_thinking=false` (icarus_endpoint.no_thinking); the vLLM spelling
-- `thinking=false` is ignored by llama.cpp and REJECTED (400) by the flare lane.
--
-- Option keys follow the plugin's CURRENT schema (popup_window / popup_input /
-- chat.*). The older chat_window / chat_input / top-level welcome_message keys
-- are silently ignored by the plugin.

local M = {}

-- Fallback model id and host: used for the labels and for requests only until
-- the first successful resolve, and shared by the three request paths (chat,
-- edit, :ChatGPTRun actions) so they cannot drift apart when icarus serve is
-- unreachable.
local ICARUS_MODEL = 'dsv4.1017-flare'
local ICARUS_FALLBACK_HOST = 'http://monty:8084'

-- Display names for wire model ids: the request must send the id the backend
-- answers to, but that id is not the name anyone says out loud. Only painted
-- labels are shortened -- a display alias in a request body is a 404.
local MODEL_ALIAS = { ['dsv4.1017-flare'] = 'dsv4.1017' }
local function display_model(model)
  return MODEL_ALIAS[model] or model
end

--- The model label every Icarus surface paints, one formatter so the border
--- title and the banner tagline cannot say different things. `host` is a base
--- URL; only the authority is shown.
local function icarus_label(model, host)
  return string.format(' ICARUS · %s @ %s ', display_model(model), (host or ''):gsub('^%a+://', ''))
end

-- Sampling temperature for the paths that write into a BUFFER (edits and every
-- buffer-mutating :ChatGPTRun action), as opposed to the chat pane, which stays
-- at 0. Sent client-side on purpose: a server-side default only applies to
-- requests that omit the field, and these do not.
local ICARUS_EDIT_TEMPERATURE = 0.2

-- Text rendering of icarus.png: amber wing over the white ICARUS wordmark
-- (the same mark the icarus web-ui header wears). Lines 1-7 are the wing,
-- 8-12 the letters; the split drives the two-tone highlight below.
local ICARUS_WING_LINES = 7
local ICARUS_BANNER = [[
                   ▗▄▖   ▟
             ▄▄▄▖  ▝▜▙  ▟▛
        ▄▄▄▖  ▝▜▙   ▜▙ ▟▛
   ▄▄▄▄▖  ▝▜▙  ▜▙  ▜▙▟▛
       ▝▀▜▙  ▜▙ ▜▙ ▜▛
           ▝▀▜▙▜▙▜▙▛
               ▝▀▜▛
 ██  ██████  █████  ██████  ██  ██ ██████
 ██  ██     ██   ██ ██   ██ ██  ██ ██
 ██  ██     ███████ ██████  ██  ██ ██████
 ██  ██     ██   ██ ██  ██  ██  ██     ██
 ██  ██████ ██   ██ ██   ██ ██████ ██████
]]
-- The banner's final line names the live model, so it is appended at setup and
-- repainted by refresh_label -- never written into ICARUS_BANNER.
local ICARUS_TAGLINE = '\n        local inference · %s @ %s\n'

-- Model pin -------------------------------------------------------------------
-- nil = auto (follow icarus's web default); otherwise { provider, model }.
local PIN_PATH = vim.fn.stdpath('state') .. '/icarus_chat_model.json'
local pin = nil

local function load_pin()
  local f = io.open(PIN_PATH, 'r')
  if not f then return nil end
  local raw = f:read('*a')
  f:close()
  local ok, data = pcall(vim.json.decode, raw)
  if ok and type(data) == 'table' and type(data.provider) == 'string' and type(data.model) == 'string' then
    return { provider = data.provider, model = data.model }
  end
  return nil
end

local function save_pin(p)
  if p == nil then
    os.remove(PIN_PATH)
    return
  end
  vim.fn.mkdir(vim.fn.fnamemodify(PIN_PATH, ':h'), 'p')
  local f, err = io.open(PIN_PATH, 'w')
  if not f then
    vim.notify('icarus: cannot save model choice: ' .. tostring(err), vim.log.levels.WARN)
    return
  end
  f:write(vim.json.encode(p))
  f:close()
end

local function fallback_endpoint()
  local endpoint = require('icarus_endpoint')
  return { model = ICARUS_MODEL, base = ICARUS_FALLBACK_HOST, key = endpoint.api_key(ICARUS_FALLBACK_HOST) }
end

--- The endpoint the next chat request goes to: the pin when one is set and
--- its provider still has a base_url, else icarus's live default. Never blocks.
local function current_endpoint()
  local endpoint = require('icarus_endpoint')
  if pin then
    local ep = endpoint.for_provider(pin.provider, pin.model)
    if ep then return ep end
  end
  return endpoint.resolve(fallback_endpoint())
end

M.current_endpoint = current_endpoint

local function current_chat()
  local ok, flow = pcall(require, 'chatgpt.flows.chat')
  if not ok or flow.chat == nil or not flow.chat.active then return nil end
  return flow.chat
end

--- Repaint every label from current_endpoint(). The border title and settings
--- panel are read from the plugin's config tables when a surface OPENS, so the
--- tables are refreshed before each entry point; an already-open chat gets its
--- border retitled in place.
local function refresh_label()
  local Config = require('chatgpt.config')
  local ep = current_endpoint()
  local host = (ep.base or ICARUS_FALLBACK_HOST):gsub('^%a+://', '')
  Config.options.openai_params.model = ep.model
  Config.options.openai_edit_params.model = ep.model
  Config.options.popup_window.border.text.top = icarus_label(ep.model, host)
  Config.options.chat.welcome_message =
    ICARUS_BANNER .. string.format(ICARUS_TAGLINE, display_model(ep.model), host)

  local chat = current_chat()
  local win = chat and chat.chat_window
  if win and win.border and win.winid and vim.api.nvim_win_is_valid(win.winid) then
    pcall(win.border.set_text, win.border, 'top', icarus_label(ep.model, host))
  end
  return ep
end

-- Picker ----------------------------------------------------------------------
local AUTO = 'auto · follow the icarus web default'

--- Fuzzy-pick the chat model from icarus's live catalog.
---@param on_done? fun(ep: table) called with the new endpoint after a choice
function M.pick_model(on_done)
  -- Explicit user action, so waiting for serve is the point; serve's cold
  -- discovery takes ~4-7s, so the default 2s would often miss it.
  local data = require('icarus_models').fetch(8)
  if data == nil then
    vim.notify('icarus: serve unreachable at ' .. require('icarus_models').addr
      .. ' -- cannot list models; the chat keeps its current model', vim.log.levels.WARN)
    return
  end
  local entries = require('icarus_endpoint').routable(data)
  table.insert(entries, 1, AUTO)

  local current = pin and (pin.provider .. '/' .. pin.model) or 'auto'
  require('icarus_model_picker').pick({
    entries = entries,
    prompt_title = 'Icarus chat model  (now: ' .. current .. ')',
    on_select = function(value)
      if value == AUTO then
        pin = nil
      else
        local provider, model = value:match('^([^/]+)/(.+)$')
        if not provider then return end
        pin = { provider = provider, model = model }
      end
      save_pin(pin)
      local ep = refresh_label()
      vim.notify(string.format('icarus chat model: %s%s/%s',
        pin and '' or 'auto → ', ep.provider or '?', ep.model))
      if on_done then on_done(ep) end
    end,
  })
end

-- Settings panel --------------------------------------------------------------
-- Two plugin generations are in the fleet, and neither could change the model:
--   * older (jackMort 5b6d296, monty): every param is a row, `model` edits
--     through a free-text nui Input -- and the value was discarded anyway,
--     because follow_icarus overwrites the request's model.
--   * newer (5c54a7e, lewis): the panel is READ-ONLY and shows only `model`
--     (and the session name); it has render_content() and no Enter mapping.
-- In both, Enter on the model row now opens the fuzzy picker and the row is
-- repainted from the pick; the older panel's other rows keep its own editor.
local PANEL_TITLE = ' Settings  (Enter on model: pick) '

local function hook_settings_panel()
  local Settings = require('chatgpt.settings')
  local Config = require('chatgpt.config')
  local read_only_panel = type(Settings.render_content) == 'function'
  -- Same order the older plugin renders rows in (chatgpt/settings.lua params_order).
  local params_order = { 'model', 'frequency_penalty', 'presence_penalty', 'max_tokens', 'temperature', 'top_p' }

  -- The older plugin persists the whole param table (model included) to
  -- ~/.chatgpt-<type>-params.json whenever any row is edited, and that file
  -- beats the live model on the next open. The model is owned by the pin, so
  -- drop it from what the panel reads back.
  local read_config = Settings.read_config
  if type(read_config) == 'function' then
    Settings.read_config = function(...)
      local cfg = read_config(...)
      if type(cfg) == 'table' then cfg.model = nil end
      return cfg
    end
  end

  local get_panel = Settings.get_settings_panel
  Settings.get_settings_panel = function(kind, params, session_name, ...)
    local panel = get_panel(kind, params, session_name, ...)

    if read_only_panel then
      -- The newer plugin forces its own " Settings (read-only) " title.
      pcall(panel.border.set_text, panel.border, 'top', PANEL_TITLE)
      panel:map('n', '<Enter>', function()
        if vim.api.nvim_win_get_cursor(panel.winid)[1] ~= 1 then return end -- row 1 is model
        M.pick_model(function(ep)
          params.model = display_model(ep.model)
          Settings.render_content(params, session_name)
        end)
      end, {})
      return panel
    end

    local orig_enter
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(panel.bufnr, 'n')) do
      if km.lhs == '<CR>' then orig_enter = km.callback end
    end

    panel:map('n', '<Enter>', function()
      local row = vim.api.nvim_win_get_cursor(panel.winid)[1]
      local present = {}
      for _, key in ipairs(params_order) do
        if Settings.params[key] ~= nil then table.insert(present, key) end
      end
      if present[row] ~= 'model' then
        if orig_enter then orig_enter() end
        return
      end
      M.pick_model(function(ep)
        Settings.params.model = ep.model
        if not vim.api.nvim_buf_is_valid(panel.bufnr) then return end
        local ns = vim.api.nvim_create_namespace('ChatGPTNS') -- the plugin's namespace
        if Settings.vts[row - 1] then
          pcall(vim.api.nvim_buf_del_extmark, panel.bufnr, ns, Settings.vts[row - 1])
        end
        Settings.vts[row - 1] = vim.api.nvim_buf_set_extmark(panel.bufnr, ns, row - 1, 0, {
          virt_text = {
            { Config.options.settings_window.setting_sign .. 'model: ', 'ErrorMsg' },
            { display_model(ep.model), 'Identifier' },
          },
          virt_text_pos = 'overlay',
        })
      end)
    end, {})
    return panel
  end
end

function M.setup()
  pin = load_pin()

  -- Brand colours are literal, not theme tokens: they are lifted from
  -- icarus.png (gold wing, #eeeeee wordmark) and must read the same on any
  -- colorscheme, exactly like the web-ui plate.
  vim.api.nvim_set_hl(0, 'IcarusWing', { fg = '#d9a520' })
  vim.api.nvim_set_hl(0, 'IcarusWord', { fg = '#eeeeee', bold = true })
  vim.api.nvim_set_hl(0, 'IcarusTag',  { link = 'Comment' })
  -- The plugin paints the whole welcome block with ChatGPTWelcome; make that
  -- the wing colour and overlay the letters afterwards (see apply_banner_hl).
  vim.api.nvim_set_hl(0, 'ChatGPTWelcome', { link = 'IcarusWing' })

  -- $OPENAI_API_KEY BEATS api_key_cmd: loadRequiredConfig (chatgpt/api.lua)
  -- checks the environment first. The monty proxy enforces the bearer token,
  -- so an inherited cloud key would 401 -- hide it for the duration of setup()
  -- (api.setup() reads the env synchronously) and restore it, so :terminal and
  -- child jobs keep seeing it.
  local inherited_openai_key = vim.env.OPENAI_API_KEY
  vim.env.OPENAI_API_KEY = nil

  require('chatgpt').setup({
    api_host_cmd = 'echo http://monty:8084',
    api_key_cmd = 'cat /home/n0ko/.config/llama-monty.key',
    yank_register = '+',
    chat = {
      welcome_message = ICARUS_BANNER .. string.format(ICARUS_TAGLINE, display_model(ICARUS_MODEL), ICARUS_FALLBACK_HOST:gsub('^%a+://', '')),
      loading_text = 'icarus is thinking',
      question_sign = '',
      answer_sign = 'ﮧ',
      max_line_length = 120,
      keymaps = {
        close = { '<C-c>', '<Esc>' },
        yank_last = '<C-y>',
        scroll_up = '<C-u>',
        scroll_down = '<C-d>',
        toggle_settings = '<C-o>',
        new_session = '<C-n>',
        cycle_windows = '<Tab>',
      },
    },
    popup_layout = {
      default = 'center',
      center = { width = '80%', height = '80%' },
    },
    popup_window = {
      border = {
        highlight = 'FloatBorder',
        style = 'rounded',
        text = { top = icarus_label(ICARUS_MODEL, ICARUS_FALLBACK_HOST) }, -- nvim-model:title
      },
      buf_options = { filetype = 'markdown' },
    },
    popup_input = {
      prompt = '  ',
      border = {
        highlight = 'FloatBorder',
        style = 'rounded',
        text = { top_align = 'center', top = ' NORMAL ' },
      },
      submit = '<Enter>',
      submit_n = '<C-Enter>',
      placeholder = 'Ask icarus... (Enter to send)',
    },
    settings_window = {
      border = { style = 'rounded', text = { top = PANEL_TITLE } },
    },
    openai_params = {
      model = ICARUS_MODEL,
      frequency_penalty = 0,
      presence_penalty = 0,
      max_tokens = 4096,
      temperature = 0,
      top_p = 1,
      n = 1,
      chat_template_kwargs = { enable_thinking = false },
    },
    openai_edit_params = {
      model = ICARUS_MODEL,
      temperature = ICARUS_EDIT_TEMPERATURE,
      top_p = 1,
      n = 1,
      -- `temperature` and `top_p` DO reach the wire: code_edits.lua merges this
      -- whole table into custom_params (tbl_extend "keep"), and Api.edits copies
      -- exactly model/messages/temperature/top_p out of it. `n` is dropped, and
      -- so is this kwarg -- suppression still applies only because Api.edits
      -- routes through Api.chat_completions, which merges openai_params above.
      chat_template_kwargs = { enable_thinking = false },
    },
  })

  vim.env.OPENAI_API_KEY = inherited_openai_key

  -- setup() binds host and key once, from api_host_cmd/api_key_cmd above --
  -- those are only the fallback. Every request path (chat, edits, :ChatGPTRun
  -- actions) funnels through Api.chat_completions or Api.completions and reads
  -- the URL/header fields at call time, so re-point them there and let the
  -- chosen model id win over openai_params and the per-action ids.
  local Api = require('chatgpt.api')
  local function follow_icarus(custom_params)
    local ep = current_endpoint()
    Api.COMPLETIONS_URL = ep.base .. '/v1/completions'
    Api.CHAT_COMPLETIONS_URL = ep.base .. '/v1/chat/completions'
    Api.AUTHORIZATION_HEADER = 'Authorization: Bearer ' .. ep.key
    custom_params.model = ep.model
    custom_params.chat_template_kwargs = require('icarus_endpoint').no_thinking
    return custom_params
  end
  local chat_completions, completions = Api.chat_completions, Api.completions
  Api.chat_completions = function(custom_params, ...)
    return chat_completions(follow_icarus(custom_params), ...)
  end
  Api.completions = function(custom_params, ...)
    return completions(follow_icarus(custom_params), ...)
  end

  refresh_label()
  local module = require('chatgpt.module')
  for _, name in ipairs({
    'open_chat', 'open_chat_with', 'open_chat_with_awesome_prompt',
    'edit_with_instructions', 'run_action',
  }) do
    local open = module[name]
    module[name] = function(...) refresh_label() return open(...) end
  end

  hook_settings_panel()

  -- :ChatGPTRun actions carry their OWN model id, hardcoded per action in the
  -- plugin's actions.json, and Api.chat_completions merges with
  -- vim.tbl_extend("keep", custom, openai) -- so the action's id would WIN.
  -- follow_icarus overrides it anyway; this keeps the table honest and pins the
  -- edit temperature: most actions REWRITE THE BUFFER (strategy replace/edit/
  -- append/prepend/quick_fix) and want the same sampling as an edit. Only
  -- `display` stays with the chat value. read_actions() re-reads its files on
  -- every invocation, so wrap the reader rather than fixing a table once.
  local BUFFER_STRATEGIES = {
    replace = true, edit = true, append = true, prepend = true, quick_fix = true,
  }
  local actions = require('chatgpt.flows.actions')
  local read_actions = actions.read_actions
  actions.read_actions = function()
    local defs = read_actions()
    for _, def in pairs(defs) do
      local params = def.opts and def.opts.params
      if params then
        params.model = ICARUS_MODEL
        if BUFFER_STRATEGIES[def.opts.strategy] then
          params.temperature = ICARUS_EDIT_TEMPERATURE
        end
      end
    end
    return defs
  end

  -- Vim-mode indicator ---------------------------------------------------------
  -- The prompt popup is a floating window with no statusline and 'showmode' is
  -- off, so mirror the mode into the input border title, coloured with the
  -- mini.statusline groups the rest of the editor uses.
  local mode_labels = {
    n = { 'NORMAL',  'MiniStatuslineModeNormal'  },
    i = { 'INSERT',  'MiniStatuslineModeInsert'  },
    v = { 'VISUAL',  'MiniStatuslineModeVisual'  },
    V = { 'V-LINE',  'MiniStatuslineModeVisual'  },
    ['\22'] = { 'V-BLOCK', 'MiniStatuslineModeVisual' },
    R = { 'REPLACE', 'MiniStatuslineModeReplace' },
    c = { 'COMMAND', 'MiniStatuslineModeCommand' },
  }

  local function render_mode()
    local chat = current_chat()
    if chat == nil or chat.chat_input == nil then return end
    local input = chat.chat_input
    if vim.api.nvim_get_current_buf() ~= input.bufnr then return end
    local m = vim.fn.mode():sub(1, 1)
    local label = mode_labels[m] or { 'OTHER', 'MiniStatuslineModeOther' }
    local NuiText = require('nui.text')
    pcall(input.border.set_text, input.border, 'top', NuiText(' ' .. label[1] .. ' ', label[2]), 'center')
  end

  -- Two-tone banner: the plugin already painted every welcome line amber via
  -- ChatGPTWelcome; re-paint the wordmark rows white and the tagline dim.
  local ns = vim.api.nvim_create_namespace('icarus_banner')
  local function apply_banner_hl()
    local chat = current_chat()
    if chat == nil or chat.chat_window == nil then return end
    local buf = chat.chat_window.bufnr
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, ICARUS_WING_LINES + 8, false)
    -- Only touch a fresh session: the first wordmark row is a full block glyph.
    if not (lines[ICARUS_WING_LINES + 1] or ''):find('██', 1, true) then return end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for i, line in ipairs(lines) do
      local row = i - 1
      if row >= ICARUS_WING_LINES then
        local hl = line:find('██', 1, true) and 'IcarusWord' or 'IcarusTag'
        vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { end_col = #line, hl_group = hl, priority = 200 })
      end
    end
  end

  local group = vim.api.nvim_create_augroup('IcarusChatUI', { clear = true })
  vim.api.nvim_create_autocmd({ 'ModeChanged', 'BufEnter' }, {
    group = group,
    callback = function() vim.schedule(render_mode) end,
  })

  -- `:Icarus` is the branded entry point; it opens the chat and paints the
  -- banner once the popup exists. `:ChatGPT*` commands keep working.
  vim.api.nvim_create_user_command('Icarus', function()
    vim.cmd('ChatGPT')
    vim.defer_fn(function()
      apply_banner_hl()
      render_mode()
    end, 30)
  end, { desc = 'Open the Icarus chat (local inference)' })

  vim.api.nvim_create_user_command('IcarusModel', function()
    M.pick_model()
  end, { desc = 'Fuzzy-pick the Icarus chat model from the live icarus catalog' })
end

return M
