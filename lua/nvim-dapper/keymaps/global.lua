--- Global debugger named-operation table + default keymap layout.
---
--- This module owns the `actions()` facade — the documented, rename-safe
--- contract users build keymaps off of without depending on the
--- `nvim-dap` API surface directly. Each entry is a zero-argument Lua
--- function (with the documented exception of `evaluate`, which accepts
--- an optional expression argument per design.md OQ1, and `focus_view`,
--- which accepts a view id).
---
--- The default global keymap table at the bottom is the source of truth
--- for the opt-in global layer; the installer reads from `M.defaults`.

local M = {}

-- The named-operation map. Sibling helpers below populate this; the
-- frozen view (`M.actions_frozen`) is what callers receive via
-- `require("nvim-dapper.keymaps").actions()`.
---@type table<string, function>
local actions = {}

local function dap()
  return require("dap")
end

local function panel()
  return require("nvim-dapper.panel.main")
end

-- ─── simple wrappers ────────────────────────────────────────────────────

function actions.continue()          dap().continue()         end
function actions.step_over()         dap().step_over()        end
function actions.step_into()         dap().step_into()        end
function actions.step_out()          dap().step_out()         end
function actions.toggle_breakpoint() dap().toggle_breakpoint() end
function actions.clear_breakpoint()  dap().clear_breakpoints() end
function actions.restart()           dap().restart()          end
function actions.terminate()         dap().terminate()        end
function actions.run_to_cursor()     dap().run_to_cursor()    end

-- ─── user-prompting wrappers (vim.ui.input, non-blocking) ───────────────

function actions.set_conditional_breakpoint()
  vim.ui.input({ prompt = "Breakpoint condition: " }, function(cond)
    if type(cond) == "string" and cond ~= "" then
      dap().set_breakpoint(cond)
    end
  end)
end

function actions.set_logpoint()
  vim.ui.input({ prompt = "Log message: " }, function(msg)
    if type(msg) == "string" and msg ~= "" then
      dap().set_breakpoint(nil, nil, msg)
    end
  end)
end

--- Evaluate an expression in the current DAP session. When `expr` is nil,
--- the expression is read from the visual selection (visual mode) or the
--- word under the cursor (normal mode). The result is sent through the
--- REPL via `dap.repl.execute`.
---@param expr string|nil
function actions.evaluate(expr)
  if expr == nil then
    local mode = vim.api.nvim_get_mode().mode
    if mode == "v" or mode == "V" or mode == "\22" then
      -- Capture the current visual selection. `getregion` is preferred
      -- but requires recent Neovim; fall back to the `*` register only
      -- if it isn't available.
      local ok, region = pcall(function()
        local s = vim.fn.getpos("v")
        local e = vim.fn.getpos(".")
        return vim.fn.getregion(s, e, { type = vim.fn.mode() })
      end)
      if ok and type(region) == "table" then
        expr = table.concat(region, "\n")
      else
        expr = vim.fn.expand("<cword>")
      end
    else
      expr = vim.fn.expand("<cword>")
    end
  end
  if type(expr) ~= "string" or expr == "" then return end
  dap().repl.execute(expr)
end

-- ─── panel-routing wrappers ─────────────────────────────────────────────

function actions.toggle_panel()
  panel().toggle()
end

---@param view_id string|nil
function actions.focus_view(view_id)
  if type(view_id) ~= "string" or view_id == "" then
    error("[nvim-dapper.keymaps] focus_view: view_id must be a non-empty string", 2)
  end
  local p = panel()
  -- Validate against the panel's registered views; mirrors the panel's
  -- own error pattern at panel/main/init.lua:78.
  local known = {}
  if type(p.list_views) == "function" then
    for _, id in ipairs(p.list_views()) do known[id] = true end
  end
  if not known[view_id] then
    local sorted = {}
    for id in pairs(known) do sorted[#sorted + 1] = id end
    table.sort(sorted)
    error(string.format(
      "[nvim-dapper.keymaps] focus_view: unknown view id %q; valid: %s",
      view_id, table.concat(sorted, ", ")
    ), 2)
  end
  if p.is_open() then
    p.show_view(view_id)
  else
    p.open(view_id)
  end
end

-- ─── frozen-table proxy ─────────────────────────────────────────────────
--
-- Mirrors `views/conventions.lua`'s freeze pattern: callers receive a
-- proxy whose `__newindex` rejects writes so the named-operation surface
-- cannot be corrupted at runtime.

local function freeze(inner)
  local proxy = {}
  setmetatable(proxy, {
    __index = function(_, k) return inner[k] end,
    __newindex = function(_, k)
      error(string.format(
        "[nvim-dapper.keymaps.global] actions table is frozen; cannot assign field %q",
        tostring(k)
      ), 2)
    end,
    __metatable = "frozen",
  })
  return proxy
end

M.actions = actions
M.actions_frozen = freeze(actions)

-- ─── default global keymap table ────────────────────────────────────────
--
-- One entry per operation. Value grammar matches the view-local layer.
-- The installer applies `opts.prefix` substitution over the `<leader>d*`
-- entries before merging overrides.
M.defaults = {
  continue                    = "<F5>",
  step_over                   = "<F10>",
  step_into                   = "<F11>",
  step_out                    = "<S-F11>",
  toggle_breakpoint           = "<F9>",
  set_conditional_breakpoint  = "<leader>dB",
  set_logpoint                = "<leader>dL",
  evaluate                    = {
    { mode = "n", lhs = "<leader>de" },
    { mode = "x", lhs = "<leader>de" },
  },
  restart                     = "<leader>dr",
  terminate                   = "<leader>dt",
  run_to_cursor               = "<leader>dC",
  toggle_panel                = "<leader>du",
}

return M
