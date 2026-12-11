-- Neogit's status buffer is set to wipe when hidden. If something other than
-- Neogit replaces it in its window (:e, Telescope, yazi, ...) while a refresh
-- is in flight (e.g. FocusGained after switching Rex panes), the refresh
-- callback redraws into the wiped buffer: "Invalid buffer id" from
-- nvim_set_option_value. Neogit only clears its handle in StatusBuffer:close(),
-- so drop a dead handle in redraw and skip the draw.
--
-- Patched the first time Neogit loads the module, so startup doesn't load it.
local STATUS = "neogit.buffers.status"

local function patch(status)
  local redraw = status.redraw
  status.redraw = function(self, ...)
    if self.buffer and not self.buffer:is_valid() then
      self.buffer = nil
      return
    end
    return redraw(self, ...)
  end
  return status
end

if package.loaded[STATUS] then
  patch(package.loaded[STATUS])
else
  package.preload[STATUS] = function(name)
    package.preload[name] = nil
    -- Load it through the normal loaders (index 1 is this preload searcher).
    for i = 2, #package.loaders do
      local loader = package.loaders[i](name)
      if type(loader) == "function" then return patch(loader(name)) end
    end
    error("module '" .. name .. "' not found")
  end
end
