-- vim-tmux-navigator for Rex: ctrl+h/j/k/l move between nvim splits, and at
-- the edge move focus to the neighbouring Rex pane. Only active inside Rex
-- (and not inside tmux, where vim-tmux-navigator keeps working as before).
-- The Rex side lives in ~/.config/rex/init.lua (the "navigate" action).
if vim.env.TMUX or not (vim.env.REX_BLOCK or vim.env.REX_SESSION) then return end

local rex = (vim.env.REX_BIN_DIR and vim.env.REX_BIN_DIR ~= "")
  and (vim.env.REX_BIN_DIR .. "/rex") or "rex"

local moves = {
  h = { "h", "left" },
  j = { "j", "down" },
  k = { "k", "up" },
  l = { "l", "right" },
}

-- Use the server API rather than rex focus/pane.focus: those are client
-- actions, which need Remote Control and an unambiguous client even when the
-- app is connected from another machine. REX_BLOCK identifies this pane's
-- session, so this works with the REX_SESSION-less sessions Rex starts now.
local function focus_rex_pane(direction)
  local scope = vim.env.REX_BLOCK or vim.env.REX_SESSION
  local statements = {}
  if vim.env.REX_BLOCK then
    table.insert(statements, string.format(
      "rex.session.focus_block{ block_id = %q }", vim.env.REX_BLOCK))
  end
  table.insert(statements, string.format(
    "rex.session.focus_direction{ direction = %q, wrap = false }", direction))
  vim.system({ rex, "do", "-e", table.concat(statements, "; "), "-s", scope })
end

local function navigate(m)
  local win = vim.api.nvim_get_current_win()
  vim.cmd("wincmd " .. m[1])
  if vim.api.nvim_get_current_win() == win then
    focus_rex_pane(m[2])
    return false
  end
  return true
end

for key, m in pairs(moves) do
  local lhs = "<C-" .. key .. ">"
  local opts = { silent = true, desc = "Rex navigate " .. m[2] }

  vim.keymap.set("n", lhs, function()
    navigate(m)
  end, opts)

  -- Move windows from insert mode and carry on typing in the destination
  -- split. startinsert has to wait until this key's handling has finished.
  -- At the edge Rex takes focus, so there is no split to resume in.
  -- This intentionally overrides lsp.lua's insert-mode <C-H> signature help.
  vim.keymap.set("i", lhs, function()
    if navigate(m) then
      vim.schedule(function() vim.cmd.startinsert() end)
    end
  end, opts)
end
