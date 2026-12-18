-- Default to 4-space tab for all files
vim.opt.shiftwidth = 4
vim.opt.tabstop = 4
vim.opt.expandtab = true

-- Function to set 2-space indent for Lua and JS/TS files
local function set_two_space_indent()
  vim.bo.shiftwidth = 2
  vim.bo.tabstop = 2
  vim.bo.softtabstop = 2
  vim.bo.expandtab = true
end

-- Autocommand to trigger the function for Lua and JS/TS files
vim.api.nvim_create_autocmd("FileType", {
  pattern = {"lua", "typescript", "typescriptreact", "javascript", "javascriptreact"},
  callback = set_two_space_indent
})

-- Format-on-save toggle for conform.nvim.
-- conform's format_on_save (see after/plugin/lsp.lua) skips formatting when
-- either of these flags is set.
local function report_format_state(disabled, scope)
  if disabled then
    print("⛔ Format-on-save disabled" .. scope)
  else
    print("✅ Format-on-save enabled" .. scope)
  end
end

vim.api.nvim_create_user_command("ToggleConform", function()
  vim.g.disable_autoformat = not vim.g.disable_autoformat
  vim.b.disable_autoformat = nil -- clear buffer overrides so the global state wins
  report_format_state(vim.g.disable_autoformat, "")
end, { desc = "Toggle conform.nvim format-on-save" })

-- :FormatDisable! disables autoformat just for the current buffer.
vim.api.nvim_create_user_command("FormatDisable", function(args)
  if args.bang then
    vim.b.disable_autoformat = true
    report_format_state(true, " (this buffer)")
  else
    vim.g.disable_autoformat = true
    report_format_state(true, "")
  end
end, { bang = true, desc = "Disable format-on-save (! for this buffer only)" })

vim.api.nvim_create_user_command("FormatEnable", function()
  vim.b.disable_autoformat = nil
  vim.g.disable_autoformat = false
  report_format_state(false, "")
end, { desc = "Re-enable conform.nvim format-on-save" })

-- Keep the old command name working for existing muscle memory.
vim.api.nvim_create_user_command("TogglePrettier", function()
  vim.cmd("ToggleConform")
end, { desc = "Alias for :ToggleConform" })

vim.api.nvim_create_autocmd("BufWritePre", {
  pattern = "*.rs",
  callback = function()
    vim.lsp.buf.format({ async = true })
  end,
})

