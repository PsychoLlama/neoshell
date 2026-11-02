--- ANSI escape handling for text nu printed to its terminal.
local M = {}

-- Fallback for `g:terminal_color_{n}` (xterm defaults).
local DEFAULT_PALETTE = {
  [0] = '#000000',
  '#cd0000',
  '#00cd00',
  '#cdcd00',
  '#0000ee',
  '#cd00cd',
  '#00cdcd',
  '#e5e5e5',
  '#7f7f7f',
  '#ff0000',
  '#00ff00',
  '#ffff00',
  '#5c5cff',
  '#ff00ff',
  '#00ffff',
  '#ffffff',
}

--- @class nushell.ansi.Color
--- @field gui string `#rrggbb`
--- @field cterm? integer

--- @class nushell.ansi.Style
--- @field fg? nushell.ansi.Color
--- @field bg? nushell.ansi.Color
--- @field bold? true
--- @field italic? true
--- @field underline? true
--- @field reverse? true
--- @field strikethrough? true

--- Highlight groups created so far, keyed by style.
--- @type table<string, string>
local groups = {}

vim.api.nvim_create_autocmd('ColorScheme', {
  group = vim.api.nvim_create_augroup('nushell.ansi', {}),
  desc = 'nushell: recreate ANSI highlight groups',
  callback = function()
    groups = {}
  end,
})

--- @param index integer 0-255
--- @return nushell.ansi.Color
local function palette_color(index)
  if index < 16 then
    local gui = vim.g['terminal_color_' .. index] or DEFAULT_PALETTE[index]
    return { gui = gui, cterm = index }
  end

  local r, g, b
  if index < 232 then
    local levels = { 0, 95, 135, 175, 215, 255 }
    local n = index - 16
    r = levels[math.floor(n / 36) + 1]
    g = levels[math.floor(n / 6) % 6 + 1]
    b = levels[n % 6 + 1]
  else
    r = 8 + (index - 232) * 10
    g, b = r, r
  end
  return { gui = ('#%02x%02x%02x'):format(r, g, b), cterm = index }
end

--- Apply SGR parameters to a style.
--- @param style nushell.ansi.Style
--- @param params string e.g. `1;38;5;208`
--- @return nushell.ansi.Style
local function apply_sgr(style, params)
  local codes = {}
  for code in (params .. ';'):gmatch('([^;:]*)[;:]') do
    table.insert(codes, tonumber(code) or 0)
  end

  local i = 1
  while i <= #codes do
    local code = codes[i]
    if code == 0 then
      style = {}
    elseif code == 1 then
      style.bold = true
    elseif code == 3 then
      style.italic = true
    elseif code == 4 then
      style.underline = true
    elseif code == 7 then
      style.reverse = true
    elseif code == 9 then
      style.strikethrough = true
    elseif code == 21 or code == 22 then
      style.bold = nil
    elseif code == 23 then
      style.italic = nil
    elseif code == 24 then
      style.underline = nil
    elseif code == 27 then
      style.reverse = nil
    elseif code == 29 then
      style.strikethrough = nil
    elseif code >= 30 and code <= 37 then
      style.fg = palette_color(code - 30)
    elseif code >= 90 and code <= 97 then
      style.fg = palette_color(code - 90 + 8)
    elseif code >= 40 and code <= 47 then
      style.bg = palette_color(code - 40)
    elseif code >= 100 and code <= 107 then
      style.bg = palette_color(code - 100 + 8)
    elseif code == 39 then
      style.fg = nil
    elseif code == 49 then
      style.bg = nil
    elseif code == 38 or code == 48 then
      local key = code == 38 and 'fg' or 'bg'
      if codes[i + 1] == 5 and codes[i + 2] then
        style[key] = palette_color(codes[i + 2])
        i = i + 2
      elseif codes[i + 1] == 2 and codes[i + 4] then
        style[key] = {
          gui = ('#%02x%02x%02x'):format(
            codes[i + 2],
            codes[i + 3],
            codes[i + 4]
          ),
        }
        i = i + 4
      end
    end
    i = i + 1
  end
  return style
end

--- Highlight group for a style, created on first use.
--- @param style nushell.ansi.Style
--- @return string?
local function group_for(style)
  local key = vim.inspect(style, { newline = '', indent = '' })
  if key == '{}' then
    return nil
  end
  if groups[key] then
    return groups[key]
  end

  local name = ('NushellAnsi%d'):format(vim.tbl_count(groups) + 1)
  vim.api.nvim_set_hl(0, name, {
    fg = style.fg and style.fg.gui,
    bg = style.bg and style.bg.gui,
    ctermfg = style.fg and style.fg.cterm,
    ctermbg = style.bg and style.bg.cterm,
    bold = style.bold,
    italic = style.italic,
    underline = style.underline,
    reverse = style.reverse,
    strikethrough = style.strikethrough,
  })
  groups[key] = name
  return name
end

--- Normalize newlines and remove escape sequences other than SGR (colors
--- and styles), such as OSC sequences and cursor movement.
--- @param text string
--- @return string
function M.sanitize(text)
  text = text:gsub('\r\n', '\n')
  text = text:gsub('\27%].-\7', ''):gsub('\27%].-\27\\', '')
  text = text:gsub('\27%[([%d;:?]*)([@-~])', function(params, final)
    if final == 'm' and not params:find('?', 1, true) then
      return nil -- Keep SGR.
    end
    return ''
  end)
  text = text:gsub('\27[78=>]', ''):gsub('\r', '')
  return text
end

--- Remove all escape sequences.
--- @param text string
--- @return string
function M.strip(text)
  return (M.sanitize(text):gsub('\27%[[%d;:]*m', ''))
end

--- Convert text with ANSI colors into `nvim_echo` chunks.
--- @param text string
--- @return [string, string?][]
function M.to_chunks(text)
  text = M.sanitize(text)

  --- @type [string, string?][]
  local chunks = {}
  local style = {}
  local pos = 1

  local function add(segment)
    if segment ~= '' then
      table.insert(chunks, { segment, group_for(style) })
    end
  end

  while true do
    local start, stop, params = text:find('\27%[([%d;:]*)m', pos)
    if not start then
      add(text:sub(pos))
      break
    end
    add(text:sub(pos, start - 1))
    style = apply_sgr(vim.deepcopy(style), params)
    pos = stop + 1
  end

  return chunks
end

return M
