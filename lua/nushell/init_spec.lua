local nushell = require('nushell')

local function buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end

-- Point nu's config, data, and history at a throwaway directory so tests
-- never touch the real nushell setup (history, plugins, autoload scripts).
local home = vim.fn.tempname()
local start_opts = {
  env = {
    XDG_CONFIG_HOME = home .. '/config',
    XDG_DATA_HOME = home .. '/data',
    XDG_DATA_DIRS = home .. '/data-dirs',
    XDG_STATE_HOME = home .. '/state',
    XDG_CACHE_HOME = home .. '/cache',
  },
}

local function start()
  return nushell.start(start_opts)
end

describe('nushell', function()
  setup(function()
    assert.is_false(nushell.is_running())
  end)

  teardown(function()
    vim.fn.delete(home, 'rf')
  end)

  after_each(function()
    nushell.stop()
    vim.wait(2000, function()
      return not nushell.is_running()
    end)
  end)

  it('starts nu in a hidden terminal buffer', function()
    local session = start()

    assert.is_true(nushell.is_running())
    assert.are.equal('terminal', vim.bo[session.buf].buftype)
    assert.are.same({}, vim.fn.win_findbuf(session.buf))
  end)

  it('reuses the running session', function()
    assert.are.equal(start(), start())
  end)

  it('keeps state across commands', function()
    local session = start()

    -- Input sent before the first prompt is dropped.
    assert.is_true(vim.wait(5000, function()
      return buf_text(session.buf):match('> ') ~= nil
    end))

    vim.fn.chansend(session.job, 'let x = 41\r')
    vim.fn.chansend(session.job, '$x + 1\r')

    assert.is_true(vim.wait(5000, function()
      return buf_text(session.buf):match('\n42\n') ~= nil
    end))
  end)

  it('opens the session buffer in a window', function()
    local session = start()
    local win = nushell.open()

    assert.are.equal(session.buf, vim.api.nvim_win_get_buf(win))
    vim.api.nvim_win_close(win, true)
  end)

  it('keeps nu out of the real config directory', function()
    local session = start()
    assert.is_true(vim.wait(5000, function()
      return buf_text(session.buf):match('> ') ~= nil
    end))

    vim.fn.chansend(session.job, 'print $"history=($nu.history-path)"\r')

    assert.is_true(vim.wait(5000, function()
      return buf_text(session.buf):match('history=' .. vim.pesc(home)) ~= nil
    end))
  end)

  it('cleans up when nu exits', function()
    local session = start()
    nushell.stop()

    assert.is_true(vim.wait(2000, function()
      return not nushell.is_running()
    end))
    assert.is_true(vim.wait(1000, function()
      return not vim.api.nvim_buf_is_valid(session.buf)
    end))
  end)
end)
