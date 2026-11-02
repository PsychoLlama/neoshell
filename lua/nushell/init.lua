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

--- @class nushell.RunOpts
--- @field render? integer Render the result as text at this width.
--- @field on_done? fun(result: nushell.Result)

--- @class nushell.Result
--- @field id integer
--- @field exit_code? integer `nil` if the session exited mid-request.
--- @field output? string Rendered result, if `render` was set and the
--- code produced a value.
--- @field terminal? string What the request printed to the terminal
--- (`print`, external commands, errors), as plain text.

--- @class nushell.Request
--- @field id integer
--- @field code string
--- @field opts nushell.RunOpts
--- @field output? string
--- @field start_row? integer Terminal row where the request started.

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
  local header = ('$env.NEOSHELL_REQUEST = {id: %d, render: %s}; print ""\n'):format(
    request.id,
    request.opts.render and tostring(request.opts.render) or 'null'
  )

  vim.fn.writefile(
    vim.split(header .. request.code, '\n', { plain = true }),
    vim.fs.joinpath(s.dir, 'request.nu')
  )

  s.active = request
  s.idle = false
  vim.fn.chansend(s.job, REQUEST_KEY)
end

--- Terminal text between two rows (1-indexed, exclusive), or `nil` if
--- empty or scrolled out of the buffer.
--- @param buf integer
--- @param from integer
--- @param to integer
--- @return string?
local function terminal_text(buf, from, to)
  if from <= 0 or to <= from + 1 then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(buf, from, to - 1, false)
  local text = vim.trim(table.concat(lines, '\n'))
  return text ~= '' and text or nil
end

--- Call `fn` once the terminal buffer has caught up with nu's output.
---
--- Terminal buffers refresh on a timer, so lines printed just before an
--- event may not be in the buffer yet. nu redraws its prompt right after
--- the `prompt` event, so the next buffer change includes everything
--- before it. Gives up waiting after 200ms.
--- @param buf integer
--- @param fn fun()
local function after_refresh(buf, fn)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local deadline = vim.uv.now() + 200
  local timer = assert(vim.uv.new_timer())
  timer:start(
    0,
    5,
    vim.schedule_wrap(function()
      if timer:is_closing() then
        return
      end
      local changed = not vim.api.nvim_buf_is_valid(buf)
        or vim.api.nvim_buf_get_changedtick(buf) ~= tick
      if changed or vim.uv.now() >= deadline then
        timer:close()
        if vim.api.nvim_buf_is_valid(buf) then
          fn()
        end
      end
    end)
  )
end

--- Track the session's lifecycle from its own events.
--- @param s nushell.Session
--- @param event string
--- @param data any
--- @param row integer Terminal cursor row when the event arrived.
local function track(s, event, data, row)
  if event == 'exec' then
    s.idle = false
    if s.active then
      s.active.start_row = row
    end
  elseif event == 'prompt' then
    s.idle = true
    local request = s.active
    if not request then
      pump(s)
      return
    end

    -- Keep `active` set until the result is in, so the next request can't
    -- start (and finish) first.
    after_refresh(s.buf, function()
      s.active = nil
      finish(request, {
        id = request.id,
        exit_code = data.exit_code,
        output = request.output,
        terminal = request.start_row
          and terminal_text(s.buf, request.start_row, row),
      })
      pump(s)
    end)
  elseif event == 'output' and s.active and data.id == s.active.id then
    s.active.output = data.text
  end
end

--- Decode an event from a `TermRequest` sequence and fire it.
--- @param s nushell.Session
--- @param sequence string
--- @param row integer
local function handle_osc(s, sequence, row)
  if sequence:sub(1, #OSC_PREFIX) ~= OSC_PREFIX then
    return
  end

  local ok, msg = pcall(function()
    return vim.mpack.decode(vim.base64.decode(sequence:sub(#OSC_PREFIX + 1)))
  end)

  if not ok or type(msg) ~= 'table' or type(msg.event) ~= 'string' then
    vim.notify('nushell: malformed event from nu', vim.log.levels.WARN)
    return
  end

  local data = msg.data
  if data == vim.NIL then
    data = nil
  end

  track(s, msg.event, data, row)

  -- Run handlers outside the terminal's `TermRequest` processing.
  vim.schedule(function()
    vim.api.nvim_exec_autocmds('User', {
      pattern = 'Nushell:' .. msg.event,
      data = data,
      modeline = false,
    })
  end)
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

  s = { buf = buf, job = job, dir = dir, idle = false, queue = {} }

  vim.api.nvim_create_autocmd('TermRequest', {
    buffer = buf,
    desc = 'nushell: receive events from nu',
    callback = function(args)
      handle_osc(s, args.data.sequence, args.data.cursor[1])
    end,
  })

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
