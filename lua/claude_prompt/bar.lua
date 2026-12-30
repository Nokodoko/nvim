-- The 'browser session' backend of <Leader>ap: the prompt goes to the icarus
-- session of the browser tab this editor was opened from, instead of to a bare
-- model endpoint.
--
-- WHY. The browser opens this editor on a page in two ways: the icarus bar's
-- nvim split (<Ctrl+g>; serve runs nvim on its own host over WS /pty) and
-- qutebrowser's source view (`gf`, <Space>s; nvim on the browser's host). In
-- both, the icarus bar keeps a session on that page:
-- it can read the page, drive the tab, and remembers what was asked there. A
-- prompt sent to a model endpoint has none of that. Sent here, the editor and
-- the bar are one conversation.
--
-- HOW IT FINDS THE SESSION. icarus serve keys a bar conversation by
-- (browser DevTools endpoint, tab target id) -- see cmd/icarus/serve_bar.go,
-- barTurnRequest. Whoever starts the editor exports both, and the serve
-- address, into its environment (serve: internal/web/ptybarenv.go;
-- qutebrowser: qutebrowser/icarus/client.py, editor_env):
--   ICARUS_BAR_URL         the serve, as this host reaches it
--   ICARUS_BAR_CDP         the browser, as serve knows it -- this is what says
--                          WHICH HOST's browser the tab is in
--   ICARUS_BAR_TAB         the page tab's target id -- WHICH SESSION
--   ICARUS_BAR_PAGE_URL / ICARUS_BAR_PAGE_TITLE   the page, for the turn's header
-- No session id is passed: serve looks the conversation up by the key, so the
-- editor follows the tab even after the bar switches it to another session.
--
-- An editor not started by the browser has none of these and `target()` is
-- nil; <Leader>ap then keeps its model-endpoint default.

local M = {}

-- A turn can read the page and run tools, so it gets a tool-sized budget, not
-- a completion-sized one.
M.max_time_s = 600

-- The session is a conversational agent; this editor inserts the reply into
-- the buffer verbatim. Said in the prompt because the session's system prompt
-- is serve's, not ours.
M.preamble = '[Asked from a neovim buffer the browser opened on this tab: the buffer is '
  .. "the page's source or a prompt being drafted, not the page itself. The reply "
  .. 'is inserted into that buffer as-is, so output only what was requested, with '
  .. 'no preamble and no closing remarks; answer a question in as few words as it takes.]'

--- The tab this editor is attached to, or nil when the browser did not start it.
function M.target()
  local url, cdp, tab = vim.env.ICARUS_BAR_URL, vim.env.ICARUS_BAR_CDP, vim.env.ICARUS_BAR_TAB
  if not url or url == '' or not cdp or cdp == '' or not tab or tab == '' then return nil end
  return {
    url = (url:gsub('/+$', '')),
    cdp = cdp,
    tab = tab,
    page_url = vim.env.ICARUS_BAR_PAGE_URL or '',
    page_title = vim.env.ICARUS_BAR_PAGE_TITLE or '',
  }
end

--- The POST /bar/turn body for `prompt` on `target`.
--- The leading '>' is the bar's own override for "a full turn" (omnibar
--- ParsePrefix): without it the gate may score an editor prompt as a web search
--- or a page action and answer by opening a tab instead of replying.
function M.body(target, prompt)
  return {
    cdp = target.cdp,
    tab = target.tab,
    session = '',
    url = target.page_url,
    title = target.page_title,
    text = '> ' .. M.preamble .. '\n\n' .. prompt,
  }
end

--- The answer text out of a /bar/turn event stream (`data: {json}` lines).
--- Returns `text`, or `nil, err`.
function M.parse(raw)
  local parts, err, seen = {}, nil, false
  for line in (raw or ''):gmatch('[^\r\n]+') do
    local data = line:match('^data:%s*(.+)$')
    local ok, ev = pcall(vim.json.decode, data or '')
    if data and ok and type(ev) == 'table' then
      seen = true
      if ev.kind == 'delta' and type(ev.text) == 'string' then
        parts[#parts + 1] = ev.text
      elseif ev.kind == 'error' then
        err = type(ev.text) == 'string' and ev.text or 'turn failed'
      end
    end
  end
  local text = table.concat(parts):gsub('^%s+', ''):gsub('%s+$', '')
  if text ~= '' then return text end
  if err then return nil, 'browser session: ' .. err end
  if not seen then return nil, 'browser session: no turn stream from serve: ' .. (raw or ''):sub(1, 200) end
  return nil, 'browser session: the turn produced no text (it may have acted on the page instead)'
end

return M
