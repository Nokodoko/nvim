-- Run: nvim --headless -u NONE --cmd "set rtp+=." -l tests/test_claude_prompt_bar.lua
-- The 'browser session' backend of <Leader>ap (lua/claude_prompt/bar.lua).

local failed = 0
local function check(name, cond)
  if cond then
    print('ok   ' .. name)
  else
    failed = failed + 1
    print('FAIL ' .. name)
  end
end

local function fresh()
  package.loaded['claude_prompt.bar'] = nil
  package.loaded['claude_prompt.api'] = nil
  return require('claude_prompt.bar')
end

local names = { 'ICARUS_BAR_URL', 'ICARUS_BAR_CDP', 'ICARUS_BAR_TAB', 'ICARUS_BAR_PAGE_URL', 'ICARUS_BAR_PAGE_TITLE' }
local function setenv(values)
  for _, n in ipairs(names) do vim.env[n] = values[n] end
end

setenv({})
local bar = fresh()
check('no target outside the browser', bar.target() == nil)
check('default model stays icarus outside the browser', require('claude_prompt.api').config.model == 'icarus')

setenv({ ICARUS_BAR_URL = 'http://10.0.0.1:7654/', ICARUS_BAR_CDP = 'http://127.0.0.1:9222', ICARUS_BAR_TAB = 'T1',
  ICARUS_BAR_PAGE_URL = 'https://example.com/', ICARUS_BAR_PAGE_TITLE = 'Example' })
bar = fresh()
local t = bar.target()
check('target read from the environment', t and t.url == 'http://10.0.0.1:7654' and t.cdp == 'http://127.0.0.1:9222' and t.tab == 'T1')
check('default model is the browser session inside the browser', require('claude_prompt.api').config.model == 'bar')

local body = bar.body(t, 'what is this page?')
check('body carries the bar key', body.cdp == t.cdp and body.tab == 'T1' and body.session == '')
check('body carries the page', body.url == 'https://example.com/' and body.title == 'Example')
check('body forces a full turn', body.text:sub(1, 2) == '> ')
check('body ends with the prompt', body.text:sub(-#'what is this page?') == 'what is this page?')

setenv({ ICARUS_BAR_URL = 'http://10.0.0.1:7654', ICARUS_BAR_CDP = 'http://127.0.0.1:9222' })
check('no target without a tab', fresh().target() == nil)

local stream = table.concat({
  'data: {"kind":"session","session":"s1"}', '',
  'data: {"kind":"lane","lane":"full"}', '',
  'data: {"kind":"reasoning","text":"thinking"}', '',
  'data: {"kind":"delta","text":"  Hello"}', '',
  'data: {"kind":"delta","text":", world\\n"}', '',
  'data: {"kind":"done"}', '',
}, '\n')
local text, err = bar.parse(stream)
check('parse joins the deltas only', text == 'Hello, world' and err == nil)

text, err = bar.parse('data: {"kind":"error","text":"session start failed"}\n\ndata: {"kind":"done"}\n')
check('parse reports a turn error', text == nil and err == 'browser session: session start failed')

text, err = bar.parse('loopback only\n')
check('parse reports a refusal that is not a stream', text == nil and err:find('loopback only', 1, true) ~= nil)

text, err = bar.parse('data: {"kind":"open","url":"https://x"}\n\ndata: {"kind":"done"}\n')
check('parse reports a turn without text', text == nil and err:find('no text', 1, true) ~= nil)

if failed > 0 then
  print(failed .. ' failed')
  os.exit(1)
end
print('all passed')
