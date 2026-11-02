local M = {}

-- Private OSC code for events from nu. Must match `nu/config.nu`.
local OSC_CODE = 5150
local OSC_PREFIX = '\27]' .. OSC_CODE .. ';'

--- @class nushell.Session
--- @field buf integer Terminal buffer attached to the nushell pty.
--- @field job integer Job ID of the nushell process.

--- @class nushell.StartOpts
--- @field env? table<string, string> Extra environment variables for nu.

--- @type nushell.Session?
local session = nil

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

--- Decode an event from a `TermRequest` sequence and fire it.
--- @param sequence string
local function handle_osc(sequence)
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

  local job = vim.api.nvim_buf_call(buf, function()
    return vim.fn.jobstart(command(), {
      term = true,
      env = opts.env,
      on_exit = function()
        session = nil
        vim.schedule(function()
          if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end)
      end,
    })
  end)

  if job <= 0 then
    vim.api.nvim_buf_delete(buf, { force = true })
    error('nushell: failed to start nu (jobstart returned ' .. job .. ')')
  end

  vim.api.nvim_create_autocmd('TermRequest', {
    buffer = buf,
    desc = 'nushell: receive events from nu',
    callback = function(args)
      handle_osc(args.data.sequence)
    end,
  })

  session = { buf = buf, job = job }
  return session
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
