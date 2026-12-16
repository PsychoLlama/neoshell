local ansi = require('nushell.ansi')

local M = {}

-- Private OSC code for events from nu. Must match `nu/config.nu`.
local OSC_CODE = 5150
local OSC_PREFIX = '\27]' .. OSC_CODE .. ';'

-- Keypress that makes nu run the request file. Must match `nu/config.nu`.
local REQUEST_KEY = '\u{E000}'

--- @class nushell.Session
--- @field buf integer Terminal buffer attached to the nushell pty.
--- @field job integer Job ID of the nushell process.
--- @field dir string Private directory for request files.
--- @field idle boolean Whether nu is sitting at a prompt.
--- @field queue nushell.Request[] Requests waiting to be sent.
--- @field active? nushell.Request The request nu is running.
--- @field pending string[] Unparsed end of nu's output (a split event), in
--- the chunks it arrived in.

--- @class nushell.RunOpts
--- @field render? integer Render the result as text at this width.
--- @field value? boolean Send the result back as data. It travels as
--- msgpack, so it must be serializable (no closures).
--- @field on_done? fun(result: nushell.Result)

--- @class nushell.Result
--- @field id integer
--- @field exit_code? integer `nil` if the session exited mid-request.
--- @field output? string Rendered result, if `render` was set and the
--- code produced a value.
--- @field value? any The result as data, if `value` was set and the code
--- produced a value.
--- @field terminal? string What the request printed to the terminal
--- (`print`, external commands, errors).
---
--- Text fields keep nu's ANSI colors. See `require('nushell.ansi')` to
--- strip them or turn them into highlight chunks.

--- @class nushell.Request
--- @field id integer
--- @field code string
--- @field opts nushell.RunOpts
--- @field output? string
--- @field value? any
--- @field captured? string[] Terminal output since nu started running it.

--- @class nushell.StartOpts
--- @field env? table<string, string> Extra environment variables for nu.

--- @type nushell.Session?
local session = nil

local next_request_id = 1

local function plugin_root()
  local source = debug.getinfo(1, 'S').source:sub(2)
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source)))
end

local function command()
  local root = plugin_root()
  return {
    'nu',
    '--config',
    vim.fs.joinpath(root, 'nu', 'config.nu'),
    '--env-config',
    vim.fs.joinpath(root, 'nu', 'env.nu'),
  }
end

--- @param request nushell.Request
--- @param result nushell.Result
local function finish(request, result)
  if request.opts.on_done then
    vim.schedule(function()
      request.opts.on_done(result)
    end)
  end
end

--- Send the next queued request if nu is idle.
--- @param s nushell.Session
local function pump(s)
  if not s.idle or s.active or #s.queue == 0 then
    return
  end

  local request = table.remove(s.queue, 1)
  -- The newline moves output off the prompt row, so it can be captured.
  local header = ('$env.NEOSHELL_REQUEST = {id: %d, render: %s, value: %s}; print ""\n'):format(
    request.id,
    request.opts.render and tostring(request.opts.render) or 'null',
    tostring(request.opts.value == true)
  )

  vim.fn.writefile(
    vim.split(header .. request.code, '\n', { plain = true }),
    vim.fs.joinpath(s.dir, 'request.nu')
  )

  s.active = request
  s.idle = false
  vim.fn.chansend(s.job, REQUEST_KEY)
end

--- Track the session's lifecycle from its own events.
--- @param s nushell.Session
--- @param event string
--- @param data any
local function track(s, event, data)
  if event == 'exec' then
    s.idle = false
    if s.active then
      s.active.captured = {}
    end
  elseif event == 'prompt' then
    s.idle = true
    local request = s.active
    if request then
      s.active = nil
      local terminal = ansi
        .sanitize(table.concat(request.captured or {}))
        :gsub('^\n+', '')
        :gsub('%s+$', '')
      finish(request, {
        id = request.id,
        exit_code = data.exit_code,
        output = request.output,
        value = request.value,
        terminal = terminal ~= '' and terminal or nil,
      })
    end
    pump(s)
  elseif event == 'output' and s.active and data.id == s.active.id then
    s.active.output = data.text
    s.active.value = data.value
  end
end

--- Decode an event and fire it.
--- @param s nushell.Session
--- @param payload string Base64 msgpack from the OSC sequence.
local function handle_event(s, payload)
  local ok, msg = pcall(function()
    return vim.mpack.decode(vim.base64.decode(payload))
  end)

  if not ok or type(msg) ~= 'table' or type(msg.event) ~= 'string' then
    vim.notify('nushell: malformed event from nu', vim.log.levels.WARN)
    return
  end

  local data = msg.data
  if data == vim.NIL then
    data = nil
  end

  track(s, msg.event, data)

  vim.schedule(function()
    vim.api.nvim_exec_autocmds('User', {
      pattern = 'Nushell:' .. msg.event,
      data = data,
      modeline = false,
    })
  end)
end

--- Feed a chunk of nu's raw terminal output: pull out events, and capture
--- everything else for the active request.
---
--- This reads the pty stream directly instead of the terminal buffer
--- (which refreshes on a timer and drops colors) or `TermRequest` (which
--- drops OSC sequences over ~133KB).
--- @param s nushell.Session
--- @param chunk string
local function feed(s, chunk)
  -- Large events span thousands of chunks. Only join them once the event
  -- ends: rescanning the whole event for every chunk is quadratic.
  local in_event = #s.pending > 0 and #s.pending[1] >= #OSC_PREFIX
  table.insert(s.pending, chunk)
  if in_event and not chunk:find('\7', 1, true) then
    return
  end

  local text = table.concat(s.pending)
  s.pending = {}
  local pos = 1

  local function capture(stop)
    if s.active and s.active.captured and stop >= pos then
      table.insert(s.active.captured, text:sub(pos, stop))
    end
  end

  while true do
    local start = text:find(OSC_PREFIX, pos, true)
    local stop = start and text:find('\7', start, true)

    if not stop then
      -- Hold back an event (or the start of one) split across chunks.
      local hold = start or #text + 1
      for i = math.max(pos, #text - #OSC_PREFIX + 2), #text do
        if OSC_PREFIX:sub(1, #text - i + 1) == text:sub(i) then
          hold = math.min(hold, i)
          break
        end
      end
      capture(hold - 1)
      if hold <= #text then
        s.pending = { text:sub(hold) }
      end
      return
    end

    capture(start - 1)
    handle_event(s, text:sub(start + #OSC_PREFIX, stop - 1))
    pos = stop + 1
  end
end

--- Subscribe to an event sent by `neoshell notify <event> [data]` in nu.
--- Sugar over a `User` autocmd with pattern `Nushell:<event>`.
--- @param event string
--- @param fn fun(data: any)
--- @return fun() unsubscribe
function M.on(event, fn)
  local id = vim.api.nvim_create_autocmd('User', {
    pattern = 'Nushell:' .. event,
    desc = 'nushell event: ' .. event,
    callback = function(args)
      fn(args.data)
    end,
  })

  return function()
    pcall(vim.api.nvim_del_autocmd, id)
  end
end

--- Whether the nushell session is running.
--- @return boolean
function M.is_running()
  return session ~= nil
end

--- Start the nushell session in a hidden terminal buffer. No-op if it's
--- already running (`opts` is ignored in that case).
--- @param opts? nushell.StartOpts
--- @return nushell.Session
function M.start(opts)
  opts = opts or {}
  if session then
    return session
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'hide'

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')

  --- @type nushell.Session
  local s

  local job = vim.api.nvim_buf_call(buf, function()
    return vim.fn.jobstart(command(), {
      term = true,
      env = vim.tbl_extend('force', opts.env or {}, { NEOSHELL_DIR = dir }),
      on_stdout = function(_, data)
        if s then
          feed(s, table.concat(data, '\n'))
        end
      end,
      on_exit = function()
        session = nil
        local pending = s and s.queue or {}
        if s and s.active then
          table.insert(pending, 1, s.active)
        end
        for _, request in ipairs(pending) do
          finish(request, { id = request.id })
        end
        vim.schedule(function()
          vim.fn.delete(dir, 'rf')
          if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end)
      end,
    })
  end)

  if job <= 0 then
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.fn.delete(dir, 'rf')
    error('nushell: failed to start nu (jobstart returned ' .. job .. ')')
  end

  s = {
    buf = buf,
    job = job,
    dir = dir,
    idle = false,
    queue = {},
    pending = {},
  }

  session = s
  return session
end

--- Run nushell code in the session, starting it if needed. The code runs
--- in the REPL's own scope, so `let`, `def`, `cd`, and `$env` changes
--- persist. Requests run one at a time, whenever nu is at a prompt: they
--- wait for the first prompt and for interactive commands to finish.
---
--- Errors print to the session's terminal; `exit_code` reports them.
--- @param code string
--- @param opts? nushell.RunOpts
--- @return integer id
function M.run(code, opts)
  local s = M.start()
  local id = next_request_id
  next_request_id = next_request_id + 1

  table.insert(s.queue, { id = id, code = code, opts = opts or {} })
  pump(s)
  return id
end

--- Stop the nushell session, if running.
function M.stop()
  if session then
    vim.fn.jobstop(session.job)
  end
end

--- Open the session's terminal buffer in a window, starting the session if
--- needed.
--- @param config? vim.api.keyset.win_config Passed to `nvim_open_win`.
--- Defaults to a split below the current window.
--- @return integer win
function M.open(config)
  local buf = M.start().buf
  local win =
    vim.api.nvim_open_win(buf, true, config or { split = 'below', win = 0 })
  vim.cmd.startinsert()
  return win
end

return M
