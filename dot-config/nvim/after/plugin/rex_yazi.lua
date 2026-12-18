-- Yazi in a Rex pane above (see lua/tom/rex_yazi.lua):
--   <leader>dd           browse from the current file / directory
--   <leader>dt           browse the nearest .tasks/ dir (or edit its only file)
--   Enter on a folder    in Neogit's status buffer (e.g. an untracked dir)
-- Outside Rex nothing changes: <leader>dd stays netrw (:Ex) from remap.lua.
local yazi = require("tom.rex_yazi")
if not yazi.available then return end

vim.keymap.set("n", "<leader>dd", function() yazi.open() end,
  { silent = true, desc = "Yazi (Rex pane above)" })

-- Nearest .tasks/ dir, searching up from the cwd.
vim.keymap.set("n", "<leader>dt", function()
  local dir = vim.fs.find(".tasks", { upward = true, type = "directory", path = vim.fn.getcwd() })[1]
  if not dir then return vim.notify("no .tasks/ dir found", vim.log.levels.WARN) end
  -- A single file and nothing else: skip yazi and edit it here.
  local entries = {}
  for name, type in vim.fs.dir(dir) do
    if name ~= ".DS_Store" then entries[#entries + 1] = { name = name, type = type } end
  end
  if #entries == 1 and entries[1].type == "file" then
    return vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, entries[1].name)))
  end
  yazi.open(dir)
end, { silent = true, desc = "Yazi in .tasks/" })

-- Neogit binds <cr> to its n_goto_file action when it builds the status
-- buffer. Wrap that action the first time Neogit loads the module (so startup
-- doesn't load Neogit) to send directories to yazi instead of netrw.
local ACTIONS = "neogit.buffers.status.actions"

local function wrap(actions)
  local goto_file = actions.n_goto_file
  actions.n_goto_file = function(self)
    local default = goto_file(self)
    return function()
      local item = self.buffer.ui:get_item_under_cursor()
      local path = item and item.absolute_path
      if path and vim.fn.isdirectory(path) == 1 and not self:has_submodule(path) then
        return yazi.open(path)
      end
      default()
    end
  end
  return actions
end

if package.loaded[ACTIONS] then
  wrap(package.loaded[ACTIONS])
else
  package.preload[ACTIONS] = function(name)
    package.preload[name] = nil
    -- Load it through the normal loaders (index 1 is this preload searcher).
    for i = 2, #package.loaders do
      local loader = package.loaders[i](name)
      if type(loader) == "function" then return wrap(loader(name)) end
    end
    error("module '" .. name .. "' not found")
  end
end
