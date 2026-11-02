if vim.g.loaded_nushell then
  return
end
vim.g.loaded_nushell = true

vim.api.nvim_create_user_command('Nushell', function()
  require('nushell').open()
end, { desc = 'Open the nushell session' })

vim.schedule(function()
  require('nushell').start()
end)
