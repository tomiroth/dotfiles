-- Browse with yazi in a Rex pane split above this nvim pane (30% of its
-- height, at least 150px). Opening a file (Enter) opens it in this nvim and
-- closes the yazi pane; q closes yazi without opening anything.
-- Used by <leader>dd (after/plugin/rex_yazi.lua) and <leader>pd
-- (tom.telescope). M.available is false outside Rex.
local M = { available = vim.env.REX_BLOCK ~= nil and vim.env.REX_BLOCK ~= "" }
if not M.available then
  M.open = function() vim.notify("yazi pane needs Rex", vim.log.levels.WARN) end
  return M
end

-- Read once: vim.env can't be used inside vim.system callbacks.
local REX_BLOCK = vim.env.REX_BLOCK

local rex = (vim.env.REX_BIN_DIR and vim.env.REX_BIN_DIR ~= "")
  and (vim.env.REX_BIN_DIR .. "/rex") or "rex"

local RATIO = 30      -- percent of this pane's height
local MIN_HEIGHT_PX = 150

-- Percentage of this pane to give yazi, so it is at least MIN_HEIGHT_PX tall.
local function ratio()
  local r = vim.system({ rex, "block", "call", "-b", REX_BLOCK, "size" },
    { text = true }):wait()
  local ok, size = pcall(vim.json.decode, r.stdout or "")
  if r.code ~= 0 or not ok or not size.rows or not size.cell_height_px then
    return RATIO
  end
  local pane_px = size.rows * size.cell_height_px
  if pane_px <= 0 then return RATIO end
  return math.min(90, math.max(RATIO, math.ceil(MIN_HEIGHT_PX * 100 / pane_px)))
end

-- Start in dir if given, else netrw's dir / the directory buffer, else with the
-- current file selected.
local function start_args(dir)
  if dir then
    dir = vim.fn.fnamemodify(dir, ":p"):gsub("/$", "")
    return { dir }, dir
  end
  if vim.b.netrw_curdir and vim.b.netrw_curdir ~= "" then
    return { vim.b.netrw_curdir }, vim.b.netrw_curdir
  end
  local name = vim.api.nvim_buf_get_name(0)
  if name ~= "" and vim.fn.isdirectory(name) == 1 then
    return { name }, name
  end
  if name ~= "" and vim.fn.filereadable(name) == 1 then
    local file = vim.fn.fnamemodify(name, ":p")
    -- yazi opens the file's directory with the file hovered.
    return { file }, vim.fn.fnamemodify(file, ":h")
  end
  return { vim.fn.getcwd() }, vim.fn.getcwd()
end

local function focus_self()
  vim.system({ rex, "do", "-s", REX_BLOCK, "-e",
    string.format("rex.session.focus_block{ block_id = %q }", REX_BLOCK) })
end

function M.open(dir)
  if vim.fn.executable("yazi") ~= 1 then
    return vim.notify("yazi not found", vim.log.levels.ERROR)
  end

  local choice = vim.fn.tempname()
  local args, cwd = start_args(dir)
  local cmd = {
    rex, "split", "-b", REX_BLOCK, "--split=above",
    "--label", "yazi", "-c", cwd, "--json",
    "--", "yazi", "--chooser-file=" .. choice,
  }
  vim.list_extend(cmd, args)
  local pct = ratio()

  local function finish(r)
    vim.schedule(function()
      local file = vim.fn.filereadable(choice) == 1 and vim.fn.readfile(choice)[1] or nil
      vim.fn.delete(choice)
      focus_self()
      if file and file ~= "" then
        -- Getting focus back makes a Neogit status buffer refresh itself in the
        -- background. It is set to wipe when replaced, which would pull it out
        -- from under that refresh, so hide it instead (Neogit reuses it later).
        if vim.bo.filetype:match("^Neogit") then vim.bo.bufhidden = "hide" end
        vim.cmd.edit(vim.fn.fnameescape(file))
      elseif r.code ~= 0 and (r.stderr or "") ~= "" then
        vim.notify("rex: " .. r.stderr, vim.log.levels.ERROR)
      end
    end)
  end

  vim.system(cmd, { text = true }, function(r)
    local ok, out = pcall(vim.json.decode, r.stdout or "")
    local id = r.code == 0 and ok and out.block_ids and out.block_ids[1]
    if not id then return finish(r) end
    -- rex split ignores --ratio, so move the border once the pane exists.
    vim.system({ rex, "api", "call", "-s", REX_BLOCK, "session.resize_pane",
      vim.json.encode({
        direction = "vertical", before_block_id = id,
        after_block_id = REX_BLOCK, ratio = pct / 100,
      }) })
    -- Returns once yazi exits (and its pane closes).
    vim.system({ rex, "wait", id }, { text = true }, finish)
  end)
end

return M
