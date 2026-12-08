local M = {}

-- Load telescope and apply config on first use.
function M.load()
  require('tom.lazy').load_plugin('telescope.nvim')
  if vim.g.tom_telescope_loaded then
    return
  end
  vim.g.tom_telescope_loaded = true

  local actions = require('telescope.actions')
  require('telescope').setup {
    defaults = {
      mappings = {
        n = {
          ['<c-d>'] = actions.delete_buffer,
        },
        i = {
          ['<C-h>'] = 'which_key',
          ['<c-d>'] = actions.delete_buffer,
        },
      },
    },
  }
  require('telescope').load_extension('luasnip')
end

-- Custom function to find directories. Inside Rex, choosing one opens it in
-- ranger (tom.rex_ranger); elsewhere it opens netrw as usual.
M.find_directories = function(opts)
  M.load()
  opts = opts or {}
  local ranger = require('tom.rex_ranger')
  require('telescope.builtin').find_files(vim.tbl_extend('force', opts, {
    prompt_title = "Search Directories",
    find_command = { 'fd', '--type', 'd' },
    attach_mappings = function(prompt_bufnr)
      if not ranger.available then return true end
      local actions = require('telescope.actions')
      actions.select_default:replace(function()
        local entry = require('telescope.actions.state').get_selected_entry()
        actions.close(prompt_bufnr)
        if entry then
          ranger.open(entry.path or entry.value)
        end
      end)
      return true
    end,
  }))
end

-- Custom function to grep file contents (via ripgrep) in the current file's directory
M.live_grep_current_dir = function(opts)
  M.load()
  opts = opts or {}
  require('telescope.builtin').live_grep(vim.tbl_extend('force', opts, {
    prompt_title = "Live Grep (Current Dir)",
    cwd = vim.fn.expand("%:p:h"),
  }))
end

return M
