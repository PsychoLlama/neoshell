--- Run nushell from the command line: `:<nu code><CR>` runs the code in the
--- session and echoes the result. `::<ex command>` runs a regular ex
--- command.
local ansi = require('nushell.ansi')

local M = {}

--- @class nushell.cmdline.Completion
--- @field value string Replacement text.
--- @field span { start: integer, end: integer } 0-based byte range of
--- `line` to replace, end-exclusive.
--- @field kind? string e.g. `command`, `flag`, `file`, `directory`.
--- @field description? string
--- @field append_whitespace? boolean Whether nu would add a space after.

--- @class nushell.cmdline.Opts
--- @field key? string Normal-mode key that opens the nushell cmdline.
--- Defaults to `:`.

--- @class nushell.cmdline.State
--- @field key string
--- @field augroup integer
--- @field unsubscribe fun()

--- @type nushell.cmdline.State?
local state = nil

-- Set when the user types the key, so only interactive cmdlines are
-- hijacked. Mappings that use `:` (with `noremap`, the default for
-- `vim.keymap.set`) bypass the key mapping and run as ex commands.
local pending = false

-- Prepended to cmdline code to raise the vim-style commands (`q`, `e`).
-- `--reload` is needed for them to resolve below it (see `nu/config.nu`).
-- Re-raising `zero` keeps new definitions in the user's overlay. nu hides
-- the overlay again before the next prompt.
local PRELUDE = 'overlay use --reload neoshell-cmdline; overlay use zero\n'

--- Run an `nvim_cmd()` dict sent by `neoshell ex`.
--- @param cmd vim.api.keyset.cmd
local function run_ex(cmd)
  local ok, err = pcall(vim.api.nvim_cmd, cmd, {})
  if not ok then
    vim.api.nvim_echo({ { tostring(err) } }, true, { err = true })
  end
end

--- Run a line of nushell and echo what it printed and returned.
--- @param line string
function M.exec(line)
  require('nushell').run(PRELUDE .. line, {
    render = vim.o.columns,
    on_done = function(result)
      if result.exit_code == nil then
        vim.notify('nushell: session exited', vim.log.levels.ERROR)
        return
      end

      local failed = result.exit_code ~= 0
      local parts = vim.tbl_filter(function(part)
        return part ~= nil and part ~= ''
      end, {
        result.terminal,
        result.output and result.output:gsub('%s+$', ''),
      })

      if #parts > 0 then
        local chunks = ansi.to_chunks(table.concat(parts, '\n'))
        if failed then
          -- nu colors its own errors. Keep uncolored text plain, like the
          -- terminal shows it, instead of the `ErrorMsg` default.
          for _, chunk in ipairs(chunks) do
            chunk[2] = chunk[2] or 'Normal'
          end
        end
        vim.api.nvim_echo(chunks, true, { err = failed })
      elseif failed then
        vim.api.nvim_echo({
          { ('nushell: exit code %d'):format(result.exit_code) },
        }, true, { err = true })
      end
    end,
  })
end

--- Quote a string as a nu raw string literal.
--- @param text string
--- @return string
local function raw_string(text)
  local hashes = '#'
  while text:find("'" .. hashes, 1, true) do
    hashes = hashes .. '#'
  end
  return ("r%s'%s'%s"):format(hashes, text, hashes)
end

--- Ask nu's own completer what it would offer at the end of `line`. Runs
--- in the session, so it sees the user's definitions, directory, and the
--- vim-style commands.
--- @param line string
--- @param on_done fun(completions: nushell.cmdline.Completion[])
function M.complete(line, on_done)
  require('nushell').run(
    PRELUDE .. raw_string(line) .. ' | commandline complete --detailed',
    {
      value = true,
      on_done = function(result)
        on_done(result.value or {})
      end,
    }
  )
end

--- Whether the cmdline being edited runs nushell.
--- @return boolean
function M.is_active()
  return pending
end

--- Whether the cmdline integration is enabled.
--- @return boolean
function M.is_enabled()
  return state ~= nil
end

--- Route interactive `:` cmdlines to nushell.
--- @param opts? nushell.cmdline.Opts
function M.enable(opts)
  M.disable()
  opts = opts or {}
  local key = opts.key or ':'
  local augroup = vim.api.nvim_create_augroup('nushell.cmdline', {})

  vim.keymap.set('n', key, function()
    pending = true
    return ':'
  end, { expr = true, desc = 'nushell: command line' })

  vim.api.nvim_create_autocmd('CmdlineLeavePre', {
    group = augroup,
    pattern = ':',
    callback = function()
      local line = vim.fn.getcmdline()
      if pending and line:sub(1, 1) == ':' then
        pending = false
        vim.fn.setcmdline(line:sub(2))
      end
    end,
  })

  vim.api.nvim_create_autocmd('CmdlineLeave', {
    group = augroup,
    pattern = ':',
    callback = function()
      if not pending then
        return
      end
      pending = false

      if vim.v.char ~= '\r' and vim.v.char ~= '\n' then
        return
      end

      local line = vim.fn.getcmdline()
      -- `vim.v.event` is a copy; abort through Vimscript.
      vim.cmd('let v:event.abort = v:true')
      if vim.trim(line) ~= '' then
        M.exec(line)
      end
    end,
  })

  state = {
    key = key,
    augroup = augroup,
    unsubscribe = require('nushell').on('ex', run_ex),
  }
end

--- Restore the regular command line.
function M.disable()
  if not state then
    return
  end
  pcall(vim.keymap.del, 'n', state.key)
  vim.api.nvim_del_augroup_by_id(state.augroup)
  state.unsubscribe()
  state = nil
  pending = false
end

return M
