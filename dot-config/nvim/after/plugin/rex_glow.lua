-- <leader>mg : preview markdown with glow in a floating Rex pane. In a
-- markdown buffer it shows that file; elsewhere it shows a .md file named on
-- the current line (the one under the cursor, else the first that exists).
-- Quit glow (q) to close the pane. Only active inside Rex.
if not vim.env.REX_BLOCK then return end

local rex = (vim.env.REX_BIN_DIR and vim.env.REX_BIN_DIR ~= "")
  and (vim.env.REX_BIN_DIR .. "/rex") or "rex"

local WIDTH_PX = 1250
local HEIGHT = 0.75 -- fraction of the window

-- Rex places floats in fractions of the window. Estimate the window's pixel
-- width from this pane: its columns * cell width, over its share of the window.
local function width_fraction()
  local function json(cmd)
    local r = vim.system(cmd, { text = true }):wait()
    local ok, v = pcall(vim.json.decode, r.stdout or "")
    return r.code == 0 and ok and v or nil
  end
  local size = json({ rex, "block", "call", "-b", vim.env.REX_BLOCK, "size" })
  local view = json({ rex, "session", "inspect", "--json" })
  if not (size and view) then return 0.8 end

  local function find(node)
    if type(node) ~= "table" then return nil end
    if node.block_id == vim.env.REX_BLOCK and node.rect then return node.rect end
    for _, child in pairs(node) do
      local r = find(child)
      if r then return r end
    end
  end
  local rect = find(view.windows)
  if not (rect and rect[3] > 0) then return 0.8 end

  local window_px = size.columns * size.cell_width_px / rect[3]
  return math.min(1, WIDTH_PX / window_px)
end

-- Runs in the float as: sh -c GLOW_SCRIPT glow FILE. Glow always hides YAML
-- front matter, so turn it into a ```yaml block first and pipe that in on
-- stdin, keeping `exec glow` as the pane's own program (the Rex Escape-to-close
-- binding looks for that). Wraps at the float's width, read in the pane at
-- startup. Pager mode (-p, via less), because glow 3's TUI (-t) ignores -w.
local GLOW_SCRIPT = [=[
awk_prog='NR==1 && /^---[[:space:]]*$/ { print "```yaml"; fm=1; next }
fm && /^(---|\.\.\.)[[:space:]]*$/ { print "```"; fm=0; next }
{ print }'
exec "$0" -p -w "$(tput cols)" - <<GLOW_EOF
$(awk "$awk_prog" "$1")
GLOW_EOF
]=]

-- The directory the current buffer is "in": netrw's curdir, then the buffer
-- name if it is itself a directory, else the buffer file's parent directory.
local function buf_dir()
  if vim.b.netrw_curdir and vim.b.netrw_curdir ~= "" then
    return vim.b.netrw_curdir
  end
  local name = vim.api.nvim_buf_get_name(0)
  if vim.fn.isdirectory(name) == 1 then return name:gsub("/$", "") end
  return vim.fn.expand("%:p:h")
end

-- An existing file for a path written on a line. For absolute paths, checks
-- as-is. For relative paths, tries: (1) the buffer's directory / netrw curdir,
-- (2) relative to cwd, so that paths like docs/x.md work from project root.
local function resolve(path)
  path = vim.fn.expand(path)
  if path:match("^/") then
    return vim.fn.filereadable(path) == 1 and vim.fn.fnamemodify(path, ":p") or nil
  end
  local candidates = {
    buf_dir() .. "/" .. path,  -- netrw dir or buffer's own directory
    path,                       -- relative to cwd
  }
  for _, p in ipairs(candidates) do
    if vim.fn.filereadable(p) == 1 then return vim.fn.fnamemodify(p, ":p") end
  end
end

-- The .md file referenced on the current line, preferring the one under the
-- cursor. Handles bare paths, quotes, and [text](path.md#anchor) links.
local function md_on_line()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local found = {}
  local init = 1
  while true do
    local s, e = line:find("[%w%._%-/~]+%.md", init)
    if not s then break end
    -- Skip things like foo.mdx, but allow a #anchor after .md
    if not line:sub(e + 1, e + 1):match("[%w_]") then
      local file = resolve(line:sub(s, e))
      if file then
        if col >= s and col <= e then return file end
        table.insert(found, file)
      end
    end
    init = e + 1
  end
  return found[1]
end

vim.keymap.set("n", "<leader>mg", function()
  local file
  local name = vim.api.nvim_buf_get_name(0)
  if vim.bo.filetype == "markdown" or name:match("%.md$") or name:match("%.markdown$") then
    file = name
    if file == "" then return vim.notify("Buffer has no file", vim.log.levels.WARN) end
    vim.cmd("silent! update") -- glow reads from disk
  else
    file = md_on_line()
    if not file then
      return vim.notify("No markdown file on this line", vim.log.levels.WARN)
    end
  end

  local glow = vim.fn.exepath("glow")
  if glow == "" then return vim.notify("glow not found", vim.log.levels.ERROR) end

  local w = width_fraction()
  local args = vim.json.encode({
    bounds = { (1 - w) / 2, (1 - HEIGHT) / 2, w, HEIGHT },
    focus = true,
    layout = {
      block = {
        flavor = "com.superlogical.terminal.shell",
        label = "glow " .. vim.fn.fnamemodify(file, ":t"),
        options = {
          command = { "/bin/sh", "-c", GLOW_SCRIPT, glow, file },
          cwd = vim.fn.fnamemodify(file, ":h"),
        },
      },
    },
  })
  vim.system({ rex, "api", "call", "-s", vim.env.REX_BLOCK, "session.new_layer", args }, {},
    function(r)
      if r.code ~= 0 then
        vim.schedule(function()
          vim.notify("rex: " .. (r.stderr or ""), vim.log.levels.ERROR)
        end)
      end
    end)
end, { silent = true, desc = "Glow preview (Rex float)" })
