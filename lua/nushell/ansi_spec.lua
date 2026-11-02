local ansi = require('nushell.ansi')

local function hl(chunk)
  return vim.api.nvim_get_hl(0, { name = chunk[2] })
end

describe('nushell.ansi', function()
  describe('sanitize', function()
    it('keeps SGR and drops other escape sequences', function()
      local text = '\27]133;C\27\\\27]2;title\7\27[?25l\27[2J\0277'
        .. '\27[31mred\27[0m\r\nnext'

      assert.are.equal('\27[31mred\27[0m\nnext', ansi.sanitize(text))
    end)
  end)

  describe('strip', function()
    it('removes all escape sequences', function()
      assert.are.equal('red bold', ansi.strip('\27[31mred\27[0m \27[1mbold'))
    end)
  end)

  describe('to_chunks', function()
    it('leaves plain text unhighlighted', function()
      assert.are.same({ { 'plain' } }, ansi.to_chunks('plain'))
    end)

    it('maps basic colors and styles to highlight groups', function()
      vim.g.terminal_color_1 = '#aa0000'
      local chunks = ansi.to_chunks('a\27[1;31mb\27[0mc')

      assert.are.equal(3, #chunks)
      assert.are.same({ 'a' }, chunks[1])
      assert.are.same({ 'c' }, chunks[3])
      assert.are.equal('b', chunks[2][1])

      local group = hl(chunks[2])
      assert.are.equal(0xaa0000, group.fg)
      assert.are.equal(1, group.ctermfg)
      assert.is_true(group.bold)
      vim.g.terminal_color_1 = nil
    end)

    it('supports 256-color and truecolor', function()
      local chunks = ansi.to_chunks('\27[38;5;208mx\27[48;2;1;2;3my')

      assert.are.equal(0xff8700, hl(chunks[1]).fg)
      assert.are.equal(208, hl(chunks[1]).ctermfg)
      assert.are.equal(0x010203, hl(chunks[2]).bg)
      assert.are.equal(0xff8700, hl(chunks[2]).fg)
    end)

    it('resets individual attributes', function()
      local chunks = ansi.to_chunks('\27[1;4mx\27[22my\27[39;24mz')

      assert.is_true(hl(chunks[1]).bold)
      assert.is_nil(hl(chunks[2]).bold)
      assert.is_true(hl(chunks[2]).underline)
      assert.are.same({ 'z' }, chunks[3])
    end)

    it('reuses highlight groups for the same style', function()
      local chunks = ansi.to_chunks('\27[32ma\27[0m \27[32mb')

      assert.are.equal(chunks[1][2], chunks[3][2])
    end)
  end)
end)
