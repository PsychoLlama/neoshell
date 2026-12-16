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

--- Start a session and wait for its first prompt (earlier input is dropped).
local function start_ready()
  local session = start()
  assert.is_true(vim.wait(5000, function()
    return buf_text(session.buf):match('> ') ~= nil
  end))
  return session
end

--- Run a line of nu in the session.
local function send(session, line)
  vim.fn.chansend(session.job, line .. '\r')
end

--- Run code in the (isolated) session and wait for the result.
--- @param code string
--- @param opts? nushell.RunOpts
--- @return nushell.Result
local function run(code, opts)
  start()
  local result
  nushell.run(
    code,
    vim.tbl_extend('force', opts or {}, {
      on_done = function(r)
        result = r
      end,
    })
  )
  assert.is_true(vim.wait(10000, function()
    return result ~= nil
  end))
  return result
end

--- Start a session with the `neoshell` overlay active under `zero`.
local function start_neoshell()
  local session = start_ready()
  send(session, 'overlay use neoshell; overlay use zero')
  return session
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

  describe('events', function()
    local unsubscribers = {}

    local function on(event, fn)
      table.insert(unsubscribers, nushell.on(event, fn))
    end

    after_each(function()
      for _, unsubscribe in ipairs(unsubscribers) do
        unsubscribe()
      end
      unsubscribers = {}
    end)

    it('delivers data sent with `neoshell notify`', function()
      local got
      on('greet', function(data)
        got = data
      end)

      send(
        start_neoshell(),
        'neoshell notify greet {name: nu, nums: [1 2 3]}'
      )

      assert.is_true(vim.wait(5000, function()
        return got ~= nil
      end))
      assert.are.same({ name = 'nu', nums = { 1, 2, 3 } }, got)
    end)

    it('passes nil when no data is sent', function()
      local calls = 0
      local got = 'unset'
      on('ping', function(data)
        calls = calls + 1
        got = data
      end)

      send(start_neoshell(), 'neoshell notify ping')

      assert.is_true(vim.wait(5000, function()
        return calls == 1
      end))
      assert.is_nil(got)
    end)

    it('fires `User Nushell:<event>` autocmds', function()
      local got
      local id = vim.api.nvim_create_autocmd('User', {
        pattern = 'Nushell:raw',
        callback = function(args)
          got = args.data
        end,
      })

      send(start_neoshell(), 'neoshell notify raw 42')

      assert.is_true(vim.wait(5000, function()
        return got ~= nil
      end))
      vim.api.nvim_del_autocmd(id)
      assert.are.equal(42, got)
    end)

    it('preserves event order', function()
      local got = {}
      on('seq', function(data)
        table.insert(got, data)
      end)

      send(
        start_neoshell(),
        '1..20 | each {|i| neoshell notify seq $i } | ignore'
      )

      assert.is_true(vim.wait(5000, function()
        return #got == 20
      end))
      assert.are.same(vim.fn.range(1, 20), got)
    end)

    it('stops delivering after unsubscribe', function()
      local session = start_neoshell()
      local calls = 0
      local unsubscribe = nushell.on('once', function()
        calls = calls + 1
      end)

      send(session, 'neoshell notify once')
      assert.is_true(vim.wait(5000, function()
        return calls == 1
      end))

      unsubscribe()
      send(session, 'neoshell notify once; print UNSUBSCRIBED_DONE')
      assert.is_true(vim.wait(5000, function()
        return buf_text(session.buf):match('\nUNSUBSCRIBED_DONE') ~= nil
      end))
      vim.wait(100)
      assert.are.equal(1, calls)
    end)

    it('delivers payloads too large for the terminal emulator', function()
      local got
      on('big', function(data)
        got = data
      end)

      send(start_neoshell(), "neoshell notify big ('' | fill -c x -w 500000)")

      assert.is_true(vim.wait(5000, function()
        return got ~= nil
      end))
      assert.are.equal(500000, #got)
    end)

    it('reads large payloads in linear time', function()
      local got
      on('huge', function(data)
        got = data
      end)

      -- Quadratic parsing takes far longer than this deadline.
      send(
        start_neoshell(),
        "neoshell notify huge ('' | fill -c x -w 8000000)"
      )

      assert.is_true(vim.wait(5000, function()
        return got ~= nil
      end))
      assert.are.equal(8000000, #got)
    end)

    it('hides `neoshell` commands from interactive use', function()
      local session = start_ready()

      send(session, 'print $"found=(which \'neoshell notify\' | length)"')

      assert.is_true(vim.wait(5000, function()
        return buf_text(session.buf):match('\nfound=0') ~= nil
      end))
    end)

    it('keeps state defined under the overlay after hiding it', function()
      local session = start_neoshell()

      send(session, '$env.KEPT = 1; def kept [] { 2 }')
      send(session, 'overlay hide neoshell')
      send(session, 'print $"kept=($env.KEPT)-(kept)"')

      assert.is_true(vim.wait(5000, function()
        return buf_text(session.buf):match('\nkept=1%-2') ~= nil
      end))
    end)
  end)

  describe('run', function()
    it('waits for the first prompt', function()
      start()
      local results = {}
      for i = 1, 3 do
        nushell.run(tostring(i), {
          render = 80,
          on_done = function(r)
            table.insert(results, r.output)
          end,
        })
      end

      assert.is_true(vim.wait(10000, function()
        return #results == 3
      end))
      assert.are.same({ '1', '2', '3' }, results)
    end)

    it('renders the result when asked', function()
      local result = run('[[a]; [1]]', { render = 80 })

      assert.are.equal(0, result.exit_code)
      assert.matches(
        '│ a │',
        require('nushell.ansi').strip(result.output)
      )
    end)

    it('returns the result as data when asked', function()
      local result = run('{a: [1 "two"]}', { value = true })

      assert.are.equal(0, result.exit_code)
      assert.are.same({ a = { 1, 'two' } }, result.value)
      assert.is_nil(result.output)
    end)

    it('returns no output by default', function()
      local result = run('"hidden"')

      assert.are.equal(0, result.exit_code)
      assert.is_nil(result.output)
    end)

    it('keeps state between requests', function()
      run('let x = 41; $env.Y = 1; def z [] { 2 }; cd /')

      local result = run('$"($x + $env.Y + (z))-(pwd)"', { render = 80 })
      assert.are.equal('44-/', result.output)
    end)

    it('captures what the code printed to the terminal', function()
      local result = run('print printed; ^echo external; 5', { render = 80 })

      assert.are.equal('printed\nexternal', result.terminal)
      assert.are.equal('5', result.output)
    end)

    it('keeps colors', function()
      local result =
        run('print $"(ansi red)red(ansi reset)"; [[a]; [1]]', { render = 80 })

      assert.are.equal('\27[31mred\27[0m', result.terminal)
      assert.matches('\27%[', result.output)
    end)

    it('reports errors', function()
      local result = run('error make {msg: boom}', { render = 80 })

      assert.are.equal(1, result.exit_code)
      assert.is_nil(result.output)
      assert.matches('boom', result.terminal)
    end)

    it('finishes requests that fail to parse', function()
      local result = run('this is not ( valid')

      assert.are.equal(1, result.exit_code)
      assert.matches('Unclosed delimiter', result.terminal)
    end)

    it('leaves a half-typed interactive line alone', function()
      local session = start_ready()
      vim.fn.chansend(session.job, 'print -n "half"')

      run('let unrelated = 1')
      vim.fn.chansend(session.job, '; print -n "-typed"\r')

      assert.is_true(vim.wait(5000, function()
        return buf_text(session.buf):match('\nhalf%-typed') ~= nil
      end))
    end)

    it('finishes pending requests when the session exits', function()
      local session = start_ready()
      local result
      send(session, 'sleep 10sec')
      vim.wait(200)
      nushell.run('1', {
        on_done = function(r)
          result = r
        end,
      })
      nushell.stop()

      assert.is_true(vim.wait(5000, function()
        return result ~= nil
      end))
      assert.is_nil(result.exit_code)
    end)
  end)
end)
