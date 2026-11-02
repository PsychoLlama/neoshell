-- Typed cmdlines aren't processed while a spec runs, so these drive a child
-- Neovim over RPC instead.

local root =
  vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')

-- Point the child's (and so nu's) config, data, and history at a throwaway
-- directory so tests never touch the real nushell setup.
local home = vim.fn.tempname()

local child

local function request(...)
  return vim.rpcrequest(child, ...)
end

local function lua(code)
  return request('nvim_exec_lua', code, {})
end

local function feed(keys)
  request('nvim_input', keys)
end

local function messages()
  return request('nvim_exec2', 'messages', { output = true }).output
end

local function wait_for_message(text)
  return vim.wait(10000, function()
    return messages():find(text, 1, true) ~= nil
  end, 20)
end

local function ex_ran()
  return lua('return vim.g.ex_ran')
end

describe('nushell.cmdline', function()
  before_each(function()
    child = vim.fn.jobstart({
      vim.v.progpath,
      '--embed',
      '--headless',
      '--clean',
      '--cmd',
      'set rtp^=' .. vim.fn.fnameescape(root),
    }, {
      rpc = true,
      env = {
        XDG_CONFIG_HOME = home .. '/config',
        XDG_DATA_HOME = home .. '/data',
        XDG_DATA_DIRS = home .. '/data-dirs',
        XDG_STATE_HOME = home .. '/state',
        XDG_CACHE_HOME = home .. '/cache',
      },
    })
    lua([[
      vim.g.ex_ran = {}
      require('nushell').start()
      require('nushell.cmdline').enable()
    ]])
  end)

  after_each(function()
    pcall(request, 'nvim_command', 'qa!')
    vim.fn.jobwait({ child }, 2000)
  end)

  teardown(function()
    vim.fn.delete(home, 'rf')
  end)

  it('runs the cmdline in nushell and echoes the result', function()
    feed(':echo "from-nu"<CR>')

    assert.is_true(wait_for_message('from-nu'))
    assert.are.same({}, ex_ran())
  end)

  it('keeps state between cmdlines', function()
    feed(':let x = 41<CR>')
    feed(':$x + 1<CR>')

    assert.is_true(wait_for_message('42'))
  end)

  it('echoes errors', function()
    feed(':error make {msg: "cmdline-boom"}<CR>')

    assert.is_true(wait_for_message('cmdline-boom'))
  end)

  it('runs `::` as an ex command', function()
    feed('::let g:ex_ran += ["escaped"]<CR>')

    assert.is_true(vim.wait(5000, function()
      return #ex_ran() == 1
    end))
    assert.are.same({ 'escaped' }, ex_ran())
  end)

  it('leaves mappings that use `:` alone', function()
    lua([[vim.keymap.set('n', 'Q', ':let g:ex_ran += ["mapping"]<CR>')]])
    feed('Q')

    assert.is_true(vim.wait(5000, function()
      return #ex_ran() == 1
    end))
    assert.are.same({ 'mapping' }, ex_ran())
  end)

  it('runs nothing when the cmdline is cancelled', function()
    feed(':print "cancelled"<Esc>')
    feed(':print "after-cancel"<CR>')

    assert.is_true(wait_for_message('after-cancel'))
    assert.is_nil(messages():find('cancelled\n', 1, true))
  end)

  it('restores the regular cmdline when disabled', function()
    lua([[require('nushell.cmdline').disable()]])
    feed(':let g:ex_ran += ["after-disable"]<CR>')

    assert.is_true(vim.wait(5000, function()
      return #ex_ran() == 1
    end))
    assert.is_false(lua([[return require('nushell.cmdline').is_enabled()]]))
  end)
end)
