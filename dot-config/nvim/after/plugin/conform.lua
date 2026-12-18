-- conform.nvim is configured in after/plugin/lsp.lua; this file only adds
-- the manual-format mapping. Autoformat-on-save can be toggled with
-- :ToggleConform, :FormatDisable[!] and :FormatEnable.
vim.keymap.set({ "n", "v" }, "<leader>mp", function()
  require("conform").format({
    lsp_format = "fallback",
    async = false,
    timeout_ms = 500,
  })
end, { desc = "Format file or range" })
