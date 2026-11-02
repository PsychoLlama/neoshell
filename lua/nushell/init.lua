local M = {}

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
