-- nvim-dapper manual test config.
-- Drop this into Neovim's init.lua (or source it) while developing.
-- Assumes:
--   - nvim-dap at ~/.local/share/nvim/lazy/nvim-dap
--   - js-debug-adapter installed via Mason at the default path below
--   - plenary.nvim at ~/.local/share/nvim/lazy/plenary.nvim

-- Add plugin paths to runtimepath (adjust if using a different plugin manager).
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/lazy/nvim-dap"))
vim.opt.runtimepath:append(vim.fn.expand("~/.local/share/nvim/lazy/plenary.nvim"))
-- Add nvim-dapper itself (when launched from repo root).
vim.opt.runtimepath:append(vim.fn.getcwd())

local JS_DEBUG = vim.fn.expand(
  "~/.local/share/nvim/mason/packages/js-debug-adapter/js-debug/src/dapDebugServer.js"
)

-- ── nvim-dap adapter ────────────────────────────────────────────────────────

local dap = require("dap")

dap.adapters["pwa-node"] = {
  type = "server",
  host = "localhost",
  port = "${port}",
  executable = {
    command = "node",
    args = { JS_DEBUG, "${port}" },
  },
}

-- ── Launch config ────────────────────────────────────────────────────────────

dap.configurations.javascript = {
  {
    type    = "pwa-node",
    request = "launch",
    name    = "Debug example.js",
    program = "${workspaceFolder}/example/example.js",
    cwd     = "${workspaceFolder}",
    console = "integratedTerminal",
    stopOnEntry = false,
  },
}

-- ── nvim-dapper setup ────────────────────────────────────────────────────────

require("nvim-dapper").setup({
  panel = {
    -- Bottom shelf, 15 rows tall, split into two 50/50 panes:
    --   left  → stack / variables / watches / breakpoints (switchable)
    --   right → console (REPL + Output)
    placement = "bottom",
    height    = 15,
    layout    = "split",
    panes     = {
      { "variables" }, -- initial left-pane view
      { "console"   }, -- initial right-pane view
    },
  },

  -- Uncomment to opt back into the Ctrl-key defaults that nvim-dapper used
  -- to ship for the console view's clear / history-recall actions and the
  -- stack view's secondary jump-to-frame binding. These defaults were dropped
  -- because they shadowed Neovim's built-in shortcuts (`<C-l>` redraw /
  -- window-navigation, `<C-p>` / `<C-n>` keyword completion, `<C-]>` tag jump).
  -- keymaps = {
  --   console = {
  --     ["clear-console"]   = "<C-l>",
  --     ["recall-previous"] = { mode = "i", lhs = "<C-p>" },
  --     ["recall-next"]     = { mode = "i", lhs = "<C-n>" },
  --   },
  --   stack = {
  --     ["jump-to-frame"] = { "<CR>", "<C-]>" },
  --   },
  -- },
})

-- ── Keymaps ──────────────────────────────────────────────────────────────────

local map = function(lhs, rhs, desc)
  vim.keymap.set("n", lhs, rhs, { silent = true, desc = desc })
end

map("<F5>",  dap.continue,          "DAP: Continue / start")
map("<F10>", dap.step_over,         "DAP: Step over")
map("<F11>", dap.step_into,         "DAP: Step into")
map("<F12>", dap.step_out,          "DAP: Step out")
map("<leader>db", dap.toggle_breakpoint, "DAP: Toggle breakpoint")
map("<leader>dp", function() require("nvim-dapper.panel.main").open() end, "DAP: Open panel")
