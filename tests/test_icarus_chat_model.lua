-- Icarus chat model picker: the chat's model must be choosable from icarus's
-- live catalog, and the choice must reach the wire.
--
-- Run (isolated HOME/state so no real pin or params file is touched):
--   tests/run_icarus_chat_model.sh
--
-- History: the <C-o> settings panel offered `model` as a free-text nui Input,
-- and whatever was typed was overwritten on every request by follow_icarus
-- (which forced icarus's live default) -- so the model could not be changed at
-- all (2026-12-30).

local passed, failed = 0, 0
local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then passed = passed + 1; print('PASS: ' .. name)
  else failed = failed + 1; print('FAIL: ' .. name .. '\n      ' .. tostring(err)) end
end

local tmp = vim.env.ICARUS_TEST_TMP
assert(tmp and tmp ~= '', 'run through tests/run_icarus_chat_model.sh')

-- Fixture: settings.json with one keyed local lane, one keyless local lane,
-- one cloud provider (no base_url) and one local provider with no base_url.
local settings_path = tmp .. '/settings.json'
local f = assert(io.open(settings_path, 'w'))
f:write(vim.json.encode({ providers = {
  ['lane-a'] = { base_url = 'http://10.9.9.1:8084/v1', api_key_env = 'TEST_LANE_KEY' },
  ['lane-b'] = { base_url = 'http://10.9.9.2:8000/v1' },
  ['claude-code'] = {},
  ['dark-local'] = {},
  ['lane-down'] = { base_url = 'http://10.9.9.3:8084/v1' },
} }))
f:close()
vim.env.TEST_LANE_KEY = 'lane-a-secret'

local catalog = {
  default = { ['lane-b'] = 'model-b1' },
  -- lane-down keeps a static model list while its server is down.
  connected = { 'lane-a', 'lane-b', 'claude-code' },
  all = {
    { id = 'lane-down', ['local'] = true, models = { ['model-down'] = {} } },
    { id = 'lane-a', ['local'] = true, models = { ['model-a1'] = {}, ['model-a2'] = {} } },
    { id = 'lane-b', ['local'] = true, models = { ['model-b1'] = {} } },
    { id = 'claude-code', ['local'] = false, models = { ['claude-opus-5-6'] = {} } },
    { id = 'dark-local', ['local'] = true, models = { ['ghost'] = {} } },
  },
}

local endpoint = require('icarus_endpoint')
endpoint.settings_path = settings_path

check('routable lists only connected local providers with a base_url, sorted', function()
  local got = endpoint.routable(catalog)
  assert(vim.deep_equal(got, { 'lane-a/model-a1', 'lane-a/model-a2', 'lane-b/model-b1' }),
    vim.inspect(got))
end)

check('for_provider strips /v1 and resolves the provider key', function()
  local ep = endpoint.for_provider('lane-a', 'model-a2')
  assert(ep.base == 'http://10.9.9.1:8084', ep.base)
  assert(ep.model == 'model-a2' and ep.provider == 'lane-a')
  assert(ep.key == 'lane-a-secret', 'key')
  assert(endpoint.for_provider('claude-code', 'x') == nil, 'cloud must not resolve')
end)

-- Stub the network and the picker UI: fetch returns the fixture; pick records
-- its entries and "selects" whatever the test queued.
require('icarus_models').fetch = function() return catalog end
local picked = { entries = nil, choose = nil }
require('icarus_model_picker').pick = function(opts)
  picked.entries = opts.entries
  if picked.choose then opts.on_select(picked.choose) end
end

-- Record what reaches the wire instead of running curl. Installed BEFORE
-- setup(), so setup's follow_icarus wrapper sits on top of it.
local Api = require('chatgpt.api')
local wire = {}
Api.chat_completions = function(params) wire.model = params.model; wire.url = Api.CHAT_COMPLETIONS_URL end

local icarus = require('icarus')
icarus.setup()

local AUTO_PREFIX = '^auto'

check('picker offers auto + the routable models, nothing else', function()
  picked.choose = nil
  icarus.pick_model()
  assert(picked.entries[1]:match(AUTO_PREFIX), 'first entry is auto')
  assert(#picked.entries == 4, vim.inspect(picked.entries))
end)

check('picking a model pins it and the request carries it', function()
  picked.choose = 'lane-a/model-a2'
  icarus.pick_model()
  Api.chat_completions({ model = 'whatever-the-panel-said' })
  assert(wire.model == 'model-a2', 'wire model ' .. tostring(wire.model))
  assert(wire.url == 'http://10.9.9.1:8084/v1/chat/completions', wire.url)
  local Config = require('chatgpt.config')
  assert(Config.options.popup_window.border.text.top:find('model-a2', 1, true), 'border label')
end)

check('the pin survives a restart (state file)', function()
  local saved = vim.json.decode(table.concat(vim.fn.readfile(vim.fn.stdpath('state') .. '/icarus_chat_model.json'), ''))
  assert(saved.provider == 'lane-a' and saved.model == 'model-a2', vim.inspect(saved))
end)

-- Two plugin generations: the older editable panel (Settings.params, one row
-- per param) and the newer read-only one (Settings.render_content, model only).
local read_only_panel = type(require('chatgpt.settings').render_content) == 'function'
print('settings panel generation: ' .. (read_only_panel and 'read-only (newer)' or 'editable (older)'))

local function mounted_panel(params, session_name)
  local Settings = require('chatgpt.settings')
  local panel = Settings.get_settings_panel('chat_completions', params, session_name)
  -- In the chat the panel is placed by the chat's nui Layout; alone it needs one.
  panel:update_layout({ relative = 'editor', position = 1, size = { width = 40, height = 8 } })
  panel:mount()
  local enter
  for _, km in ipairs(vim.api.nvim_buf_get_keymap(panel.bufnr, 'n')) do
    if km.lhs == '<CR>' then enter = km.callback end
  end
  assert(enter, 'no <CR> mapping on the settings panel')
  return panel, enter
end

local function row_text(panel, row)
  local ns = vim.api.nvim_create_namespace('ChatGPTNS')
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(panel.bufnr, ns, { row, 0 }, { row, -1 }, { details = true })) do
    for _, chunk in ipairs(m[4].virt_text or {}) do table.insert(out, chunk[1]) end
  end
  return table.concat(out)
end

if read_only_panel then
  check('read-only settings panel: Enter on model opens the picker and repaints it', function()
    local params = { model = 'model-a2' }
    local panel, enter = mounted_panel(params, 'my-session')
    vim.api.nvim_exec_autocmds('BufWinEnter', { buffer = panel.bufnr })
    picked.choose = 'lane-a/model-a1'
    vim.api.nvim_win_set_cursor(panel.winid, { 1, 0 })
    enter()
    assert(params.model == 'model-a1', tostring(params.model))
    local text = row_text(panel, 0)
    assert(text:find('model-a1', 1, true), 'row 1 shows ' .. text)
    assert(row_text(panel, 1):find('my-session', 1, true), 'session row kept')

    picked.choose = 'lane-b/model-b1'
    vim.api.nvim_win_set_cursor(panel.winid, { 2, 0 })
    enter()
    assert(params.model == 'model-a1', 'Enter off the model row must not pick')
    panel:unmount()
  end)
else
check('settings panel: Enter on model opens the picker and repaints the row', function()
  local Settings = require('chatgpt.settings')
  local opened_input = false
  Settings.open_edit_property_input = function() opened_input = true end
  local panel, enter = mounted_panel({ model = 'model-a2', temperature = 0 })

  picked.choose = 'lane-a/model-a1'
  vim.api.nvim_win_set_cursor(panel.winid, { 1, 0 })
  enter()
  assert(not opened_input, 'model row must not open the free-text input')
  assert(Settings.params.model == 'model-a1', tostring(Settings.params.model))

  vim.api.nvim_win_set_cursor(panel.winid, { 2, 0 })
  enter()
  assert(opened_input, 'other rows keep the plugin editor')
  panel:unmount()
end)

check('settings panel ignores a model persisted in the params file', function()
  local Settings = require('chatgpt.settings')
  local home = os.getenv('HOME')
  vim.fn.writefile({ vim.json.encode({ model = 'gpt-stale', temperature = 0.5 }) },
    home .. '/.chatgpt-chat_completions-params.json')
  local panel = Settings.get_settings_panel('chat_completions', { model = 'model-a1', temperature = 0 })
  assert(Settings.params.model == 'model-a1', tostring(Settings.params.model))
  assert(Settings.params.temperature == 0.5, 'other persisted params still apply')
  pcall(panel.unmount, panel)
end)
end

check('auto unpins and follows the icarus default again', function()
  picked.choose = picked.entries[1]
  icarus.pick_model()
  assert(vim.fn.filereadable(vim.fn.stdpath('state') .. '/icarus_chat_model.json') == 0, 'pin file removed')
  local ep = icarus.current_endpoint()
  assert(ep.provider ~= 'lane-a' or ep.model ~= 'model-a1', 'still pinned')
end)

print(string.format('\n%d passed, %d failed', passed, failed))
if failed > 0 then vim.cmd('cq 1') end
