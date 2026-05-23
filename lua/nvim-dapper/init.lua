--- Top-level entry point for nvim-dapper.
---
--- Wires the main panel and the bundled views together so users only need a
--- single `require("nvim-dapper").setup(opts)` call. Without this, the panel's
--- `:DebugPanel` command is registered at module load but no views exist,
--- causing `M.open()` to error with "no views registered".
---
--- opts = {
---   panel       = { ... },                          -- forwarded to panel.main.setup
---   variables   = { keymaps = ..., ... },           -- per-view setup
---   breakpoints = { keymaps = ..., ... },
---   stack       = { keymaps = ..., ... },
---   watches     = { keymaps = ..., ... },
---   console     = { keymaps = ..., ... },
---   inline_values = { enabled = true, max_vars = 50, max_lines = 10000 },
---   stopped_frame_source_targeting = false,         -- opt in to Dapper switchbuf
---   keymaps     = {                                 -- new keymap layer
---     global = {
---       enabled   = false,                          -- opt-in only
---       prefix    = "<leader>d",                    -- optional substitution
---       overrides = { [op_name] = key|keys|false|true, ... },
---     },
---   },
--- }
---
--- Each view's `opts.<view>.keymaps` accepts:
---   * `false`                — disable the view-local layer for that view
---   * `nil` (omit)           — use the bundled defaults
---   * `{ [action] = ... }`   — per-action override; same value grammar
---                              as the global layer's `overrides`
---
--- See `require("nvim-dapper.keymaps")` and `docs/keymaps.md` for details.

local M = {}

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}

  require("nvim-dapper.panel.main").setup(opts.panel or {})
  require("nvim-dapper.views.variables").setup(opts.variables or {})
  require("nvim-dapper.views.stack").setup(opts.stack or {})
  require("nvim-dapper.views.watches").setup(opts.watches or {})
  require("nvim-dapper.views.breakpoints").setup(opts.breakpoints or {})
  require("nvim-dapper.views.console").setup(opts.console or {})
  require("nvim-dapper.views.inline_values").setup(opts.inline_values or {})

  require("nvim-dapper.stopped_source_targeting").setup({
    enabled = opts.stopped_frame_source_targeting == true,
  })

  -- Opt-in global debugger keymap layer. A no-op unless
  -- `opts.keymaps.global.enabled == true`. Safe to call on every setup —
  -- idempotent across repeat invocation.
  require("nvim-dapper.keymaps").apply_global_keymaps(
    opts.keymaps and opts.keymaps.global or {}
  )
end

return M
