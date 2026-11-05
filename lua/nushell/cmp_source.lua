--- nvim-cmp source for the nushell cmdline. Register it and use it for
--- `:` cmdlines:
---
--- ```lua
--- cmp.register_source('nushell', require('nushell.cmp_source').new())
--- cmp.setup.cmdline(':', { sources = { { name = 'nushell' } } })
--- ```
local cmdline = require('nushell.cmdline')

local source = {}

--- @param kind? string Completion kind from nu.
--- @return lsp.CompletionItemKind?
local function item_kind(kind)
  local kinds = vim.lsp.protocol.CompletionItemKind
  return ({
    command = kinds.Function,
    flag = kinds.Property,
    directory = kinds.Folder,
    file = kinds.File,
    variable = kinds.Variable,
    ['cell-path'] = kinds.Field,
  })[kind]
end

function source.new()
  return setmetatable({}, { __index = source })
end

function source.is_available()
  return cmdline.is_active()
end

function source.get_keyword_pattern()
  return [=[[^[:blank:]]*]=]
end

function source.get_trigger_characters()
  return { ' ', '.', '/', '-', '$', '|', '(' }
end

-- nu reports byte offsets.
function source.get_position_encoding_kind()
  return 'utf-8'
end

function source.complete(_, params, callback)
  local line = params.context.cursor_before_line
  local row = params.context.cursor.row - 1

  -- `::` runs ex commands, which nu can't complete.
  if line:sub(1, 1) == ':' then
    return callback({ items = {} })
  end

  cmdline.complete(line, function(completions)
    local items = {}
    for _, c in ipairs(completions) do
      -- cmp inserts from the start of the word (`params.offset`) even when
      -- an edit starts later, but nu may replace less than the word, e.g.
      -- only `HO` in `$env.HO`. Widen the edit (and the text cmp filters
      -- on) to cover the skipped text.
      local start = math.min(c.span.start, params.offset - 1)
      local skipped = line:sub(start + 1, c.span.start)

      table.insert(items, {
        label = c.value,
        filterText = skipped .. c.value,
        kind = item_kind(c.kind),
        -- Missing fields can arrive as `vim.NIL`.
        documentation = type(c.description) == 'string'
            and c.description ~= ''
            and c.description
          or nil,
        textEdit = {
          newText = skipped
            .. c.value
            .. (c.append_whitespace == true and ' ' or ''),
          range = {
            start = { line = row, character = start },
            ['end'] = { line = row, character = c.span['end'] },
          },
        },
      })
    end

    -- nu filters by what's typed, and a path's completions change with
    -- each segment, so ask again on every keystroke.
    callback({ items = items, isIncomplete = true })
  end)
end

return source
