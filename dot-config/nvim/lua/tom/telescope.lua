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
-- yazi (tom.rex_yazi); elsewhere it opens netrw as usual.
M.find_directories = function(opts)
  M.load()
  opts = opts or {}
  local yazi = require('tom.rex_yazi')
  require('telescope.builtin').find_files(vim.tbl_extend('force', opts, {
    prompt_title = "Search Directories",
    find_command = { 'fd', '--type', 'd' },
    attach_mappings = function(prompt_bufnr)
      if not yazi.available then return true end
      local actions = require('telescope.actions')
      actions.select_default:replace(function()
        local entry = require('telescope.actions.state').get_selected_entry()
        actions.close(prompt_bufnr)
        if entry then
          yazi.open(entry.path or entry.value)
        end
      end)
      return true
    end,
  }))
end

-- Live grep with extra arguments after a double space:
--   "foo  --test"        -> grep foo, excluding any dir named `test`
--   "foo  *.lua"         -> grep foo, only in files matching *.lua
--   "foo  --test *.lua"  -> both
local function parse_extra_args(extra)
  local args = {}
  for token in extra:gmatch('%S+') do
    local dir = token:match('^%-%-(.+)$')
    if dir then
      table.insert(args, '-g')
      table.insert(args, '!**/' .. dir .. '/**')
    else
      table.insert(args, '-g')
      table.insert(args, token)
    end
  end
  return args
end

M.multigrep = function(opts)
  M.load()
  opts = opts or {}
  opts.cwd = opts.cwd or vim.uv.cwd()

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local make_entry = require('telescope.make_entry')
  local sorters = require('telescope.sorters')
  local conf = require('telescope.config').values

  local finder = finders.new_async_job({
    command_generator = function(prompt)
      if not prompt or prompt == '' then
        return nil
      end
      local search, extra = prompt:match('^(.-)  (.*)$')
      search = search or prompt

      local cmd = {
        'rg', '--color=never', '--no-heading', '--with-filename',
        '--line-number', '--column', '--smart-case',
      }
      if extra then
        vim.list_extend(cmd, parse_extra_args(extra))
      end
      vim.list_extend(cmd, { '-e', search })
      return cmd
    end,
    entry_maker = make_entry.gen_from_vimgrep(opts),
    cwd = opts.cwd,
  })

  pickers.new(opts, {
    prompt_title = opts.prompt_title or 'Live Grep (args after double space)',
    debounce = 100,
    finder = finder,
    previewer = conf.grep_previewer(opts),
    sorter = sorters.empty(),
  }):find()
end

-- Custom function to grep file contents (via ripgrep) in the current file's directory
M.live_grep_current_dir = function(opts)
  opts = opts or {}
  M.multigrep(vim.tbl_extend('force', opts, {
    prompt_title = "Live Grep (Current Dir)",
    cwd = vim.fn.expand("%:p:h"),
  }))
end

return M
