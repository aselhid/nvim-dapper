--- Per-view default keymap tables for nvim-dapper.
---
--- Data only: each entry is the value-grammar input to
--- `nvim-dapper.keymaps.merge.resolve`. The installer in
--- `nvim-dapper.keymaps.init` reads these tables, applies the per-view
--- user overrides, and binds the resulting mappings buffer-locally.
---
--- Policy invariants enforced at module-load by `_assert_namespace_safe`:
---   * No default key may start with `<leader>d` (reserved for AI features
---     per `project.md` §3.10).
---   * No default key may be a function key `<F1>`..`<F12>` or
---     `<S-F1>`..`<S-F12>` (reserved for the opt-in global layer).
---
--- The defaults follow Neovim list-view idiom: `<CR>` / `o` for go-to,
--- `l`/`h` for expand/collapse, `zR`/`zM` for descend-all, `r` for retry,
--- `]p` for load-more paging, per-view letter keys for view-specific
--- actions. The console view's `submit` is an insert-mode `<CR>` expressed
--- via the `{ mode, lhs }` record grammar; everything else defaults to
--- normal mode. The console view's `clear-console`, `recall-previous`,
--- and `recall-next` actions, and the stack view's `<C-]>` secondary
--- binding for `jump-to-frame`, ship without a default key so nvim-dapper
--- does not shadow Neovim's built-in Ctrl-key shortcuts on panel buffers;
--- users restore the prior bindings (or pick their own) through
--- `setup({ keymaps = ... })`.

local M = {}

-- Reused literal value tables; consumers always receive a deep copy via
-- the merge layer, so it is safe to share these literals across views.
local universal = {
  ["jump-to-source"]        = { "<CR>", "o", "<2-LeftMouse>" },
  ["expand"]                = { "<Tab>", "l" },
  ["collapse"]              = "h",
  ["expand-all-children"]   = "zR",
  ["collapse-all-children"] = "zM",
  ["retry"]                 = "r",
  ["load-more"]             = "]p",
  ["cycle-view-next"]       = "L",
  ["cycle-view-prev"]       = "H",
}

local function clone(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

local variables_defaults = clone(universal)

-- Stack view: `<CR>` belongs to `jump-to-frame` (with the not-on-frame-row
-- sentinel falling back to `jump-to-source` at the installer wrapper, per
-- spec D7). To avoid double-binding `<CR>`, the stack view's
-- `jump-to-source` default omits `<CR>`.
local stack_defaults = clone(universal)
stack_defaults["jump-to-source"] = { "o", "<2-LeftMouse>" }
stack_defaults["jump-to-frame"]  = "<CR>"

local breakpoints_defaults = clone(universal)
breakpoints_defaults["toggle-enabled"] = "t"
breakpoints_defaults["remove"]         = "dd"
breakpoints_defaults["edit-condition"] = "e"

local watches_defaults = clone(universal)
watches_defaults["add-watch"]              = "a"
watches_defaults["remove-watch"]           = "dd"
watches_defaults["edit-watch-expression"]  = "e"

local console_defaults = clone(universal)
console_defaults["submit"]           = { mode = "i", lhs = "<CR>" }
console_defaults["prompt-backspace"] = { mode = "i", lhs = "<BS>" }

M.defaults = {
  variables   = variables_defaults,
  stack       = stack_defaults,
  breakpoints = breakpoints_defaults,
  watches     = watches_defaults,
  console     = console_defaults,
}

-- ─── Legacy id/action migration errors ──────────────────────────────────
--
-- The output and repl views were merged into the console view. Users
-- still passing `keymaps = { output = ..., repl = ..., clear-output = ...,
-- clear-transcript = ... }` get a clear, actionable error rather than
-- silent loss of bindings.

local LEGACY_VIEW_IDS = {
  output = "console",
  repl   = "console",
}

local LEGACY_ACTIONS = {
  ["clear-output"]    = "clear-console",
  ["clear-transcript"] = "clear-console",
}

---Raise if `view_id` is a retired view id.
---@param view_id string
function M._reject_legacy_view_id(view_id)
  local repl = LEGACY_VIEW_IDS[view_id]
  if repl then
    error(string.format(
      "[nvim-dapper.keymaps] view id %q was retired in the output+repl→console merge; use %q instead",
      view_id, repl
    ), 3)
  end
end

---Raise on the first override action key that names a retired action.
---@param overrides table|nil
function M._reject_legacy_action_names(overrides)
  if type(overrides) ~= "table" then return end
  for k in pairs(overrides) do
    local repl = LEGACY_ACTIONS[k]
    if repl then
      error(string.format(
        "[nvim-dapper.keymaps] action %q was retired in the output+repl→console merge; use %q instead",
        k, repl
      ), 3)
    end
  end
end

-- ─── Namespace-safety policy ────────────────────────────────────────────
--
-- Verifies that no default key falls into a namespace reserved for the AI
-- feature surface (`<leader>d*`) or for the opt-in global layer
-- (function keys `<F[12]?[0-9]>` and `<S-F[12]?[0-9]>`).

local function lhs_starts_with(lhs, prefix)
  return type(lhs) == "string" and lhs:sub(1, #prefix):lower() == prefix:lower()
end

local function lhs_is_function_key(lhs)
  if type(lhs) ~= "string" then return false end
  return lhs:lower():match("^<f%d+>$") ~= nil
      or lhs:lower():match("^<s%-f%d+>$") ~= nil
end

local function iter_keys(value, sink)
  if type(value) == "string" then
    sink(value)
  elseif type(value) == "table" then
    if type(value.lhs) == "string" then
      sink(value.lhs)
    else
      for _, v in ipairs(value) do iter_keys(v, sink) end
    end
  end
end

function M._assert_namespace_safe()
  for view_id, table_ in pairs(M.defaults) do
    for action, value in pairs(table_) do
      iter_keys(value, function(lhs)
        if lhs_starts_with(lhs, "<leader>d") then
          error(string.format(
            "[nvim-dapper.keymaps.views] %s.%s default %q uses reserved AI namespace <leader>d",
            view_id, action, lhs
          ), 2)
        end
        if lhs_is_function_key(lhs) then
          error(string.format(
            "[nvim-dapper.keymaps.views] %s.%s default %q uses function-key namespace reserved for the global layer",
            view_id, action, lhs
          ), 2)
        end
      end)
    end
  end
end

M._assert_namespace_safe()

return M
