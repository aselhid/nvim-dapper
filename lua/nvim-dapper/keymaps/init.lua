--- Public surface for the nvim-dapper keymaps layer.
---
--- This module is the SOLE owner of `vim.keymap.set` / `vim.keymap.del`
--- calls in the plugin (enforced by the `keymap-isolation` lint rule).
--- Three public entry points and one private test hook:
---
---   * `apply_view_keymaps(buf, view_id, overrides_optional)` — install
---     buffer-local mappings on a view's scratch buffer. Idempotent per
---     buffer via `b:dapper_keymaps_installed`.
---   * `apply_global_keymaps(opts)` — install the global debugger layer.
---     Opt-in: a no-op unless `opts.enabled == true`. Idempotent across
---     repeat invocation (tracks previous installation and swaps cleanly).
---   * `actions()` — frozen named-operation facade. Stable contract for
---     users who want to build their own keymaps without depending on
---     `nvim-dap`'s API surface directly.
---   * `_reset()` — PRIVATE. Test hook only.

local M = {}

local merge     = require("nvim-dapper.keymaps.merge")
local internal  = require("nvim-dapper.keymaps._internal")
local views_mod = require("nvim-dapper.keymaps.views")
local global    = require("nvim-dapper.keymaps.global")

-- ─── view-local installer ───────────────────────────────────────────────

--- Build the RHS Lua function for a (view_id, action_name) tuple. For most
--- (view, action) pairs this is a plain dispatch wrapper. The stack view's
--- `jump-to-frame` action is special-cased: when the handler returns the
--- "not-on-frame-row" sentinel the wrapper falls through to
--- `jump-to-source`, implementing the `<CR>` precedence rule from spec D7.
local function make_view_rhs(view_id, action_name)
  if view_id == "stack" and action_name == "jump-to-frame" then
    return function()
      local v = require("nvim-dapper.views.stack")
      local ctx = { win = vim.api.nvim_get_current_win() }
      local rv = v.dispatch("jump-to-frame", ctx)
      if rv == "not-on-frame-row" then
        v.dispatch("jump-to-source", ctx)
      end
    end
  end
  if action_name == "cycle-view-next" then
    return function()
      require("nvim-dapper.panel.main").cycle_view("next")
    end
  end
  if action_name == "cycle-view-prev" then
    return function()
      require("nvim-dapper.panel.main").cycle_view("prev")
    end
  end
  return function()
    local v = require("nvim-dapper.views." .. view_id)
    local ctx = { win = vim.api.nvim_get_current_win() }
    return v.dispatch(action_name, ctx)
  end
end

--- Install buffer-local default keymaps for a view onto `buf`.
---
--- `overrides`:
---   * `nil` / not-passed — use view defaults verbatim.
---   * `false`            — disable the whole view-local layer for `buf`.
---   * `{}`               — use defaults (explicit no-op).
---   * `{ [action] = ... }` — per-action override; same value grammar as
---     view-local defaults (string | string[] | record | record[] | true
---     | false).
---
--- Idempotent per buffer: a second call on the same buffer returns early.
---
---@param buf integer
---@param view_id string
---@param overrides table|false|nil
function M.apply_view_keymaps(buf, view_id, overrides)
  if overrides == false then return end
  if internal.is_view_installed(buf) then return end

  views_mod._reject_legacy_view_id(view_id)
  views_mod._reject_legacy_action_names(overrides)

  local defaults = views_mod.defaults[view_id]
  if defaults == nil then
    error(string.format(
      "[nvim-dapper.keymaps] apply_view_keymaps: unknown view %q", tostring(view_id)
    ), 2)
  end

  local override_table = overrides or {}
  -- Build the set of valid action names: the view's defaults plus any
  -- actions the user might override that the view has registered. Since
  -- the view's `list_actions()` may not be available before mount in all
  -- contexts, we accept any default key plus the view's registered ones.
  local valid_set = {}
  for action in pairs(defaults) do valid_set[action] = true end
  local view_actions = {}
  local ok, mod = pcall(require, "nvim-dapper.views." .. view_id)
  if ok and type(mod.list_actions) == "function" then
    for _, a in ipairs(mod.list_actions()) do
      valid_set[a] = true
      view_actions[#view_actions + 1] = a
    end
  end
  local valid_list = {}
  for a in pairs(valid_set) do valid_list[#valid_list + 1] = a end
  merge.validate_override_keys(override_table, valid_list, view_id .. " view")

  local resolved = merge.resolve(defaults, override_table)

  -- Spec §4.3(g): unknown action raises BEFORE any partial install. The
  -- validate_override_keys call above takes care of that; resolve itself
  -- is pure and never installs. We accumulate planned mappings first so a
  -- normalisation error (shouldn't happen after merge) cannot leave a
  -- partial install behind.
  local planned = {}
  for action, records in pairs(resolved) do
    if records ~= nil then
      for _, r in ipairs(records) do
        planned[#planned + 1] = {
          mode = r.mode,
          lhs  = r.lhs,
          rhs  = make_view_rhs(view_id, action),
          desc = string.format("nvim-dapper.%s: %s", view_id, action),
          buf  = buf,
          expr = (view_id == "console" and action == "prompt-backspace"),
        }
      end
    end
  end

  for _, record in ipairs(planned) do
    internal.install_one(record)
  end
  internal.mark_view_installed(buf)
end

-- ─── global installer ───────────────────────────────────────────────────

local function deep_equal(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do
    if not deep_equal(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function apply_prefix(defaults, prefix)
  if prefix == nil or prefix == "<leader>d" then return defaults end
  local out = {}
  local function rewrite(lhs)
    if type(lhs) ~= "string" then return lhs end
    if lhs:sub(1, #"<leader>d") == "<leader>d" then
      return prefix .. lhs:sub(#"<leader>d" + 1)
    end
    return lhs
  end
  for action, value in pairs(defaults) do
    if type(value) == "string" then
      out[action] = rewrite(value)
    elseif type(value) == "table" then
      if type(value.lhs) == "string" then
        out[action] = { mode = value.mode, lhs = rewrite(value.lhs) }
      else
        local arr = {}
        for i, v in ipairs(value) do
          if type(v) == "string" then arr[i] = rewrite(v)
          elseif type(v) == "table" and type(v.lhs) == "string" then
            arr[i] = { mode = v.mode, lhs = rewrite(v.lhs) }
          else arr[i] = v end
        end
        out[action] = arr
      end
    else
      out[action] = value
    end
  end
  return out
end

local function rhs_for_action(action_name)
  return function()
    local actions_table = global.actions
    local fn = actions_table[action_name]
    if type(fn) == "function" then fn() end
  end
end

--- Install (or re-install) the global keymap layer.
---
--- `opts`:
---   * `enabled`   — boolean; nothing installed unless truthy.
---   * `prefix`    — string; rewrites `<leader>d*` defaults before merge.
---   * `overrides` — `{ [op_name] = string | string[] | record | false | true }`.
---
--- Idempotent: a repeat call with identical resolved table is a no-op;
--- a differing resolved table removes the prior install before installing
--- the new set.
---
---@param opts table|nil
function M.apply_global_keymaps(opts)
  opts = opts or {}
  if not opts.enabled then
    -- Opting out: remove any previously-installed global maps so a
    -- toggling `setup({...})` call leaves the user's namespace clean.
    if #internal._installed_globals > 0 then internal.clear_globals() end
    return
  end

  local defaults_for_merge = apply_prefix(global.defaults, opts.prefix)

  local overrides = opts.overrides or {}
  local valid_names = {}
  for name in pairs(global.actions) do valid_names[#valid_names + 1] = name end
  merge.validate_override_keys(overrides, valid_names, "global")

  local resolved = merge.resolve(defaults_for_merge, overrides)

  if internal._last_global_resolved ~= nil
     and deep_equal(internal._last_global_resolved, resolved) then
    return  -- identical, no-op
  end

  internal.clear_globals()

  for action, records in pairs(resolved) do
    if records ~= nil then
      for _, r in ipairs(records) do
        internal.install_one({
          mode = r.mode,
          lhs  = r.lhs,
          rhs  = rhs_for_action(action),
          desc = "nvim-dapper: " .. action,
        })
      end
    end
  end

  internal._last_global_resolved = resolved
end

-- ─── facade ─────────────────────────────────────────────────────────────

--- Frozen view of the named-operation table. Callers may read keys
--- (`actions().continue`, `actions().toggle_breakpoint`) but cannot
--- assign into the returned table.
---@return table
function M.actions()
  return global.actions_frozen
end

-- ─── test hook ──────────────────────────────────────────────────────────

--- PRIVATE. Removes every tracked global map and clears install state.
--- View-local maps die with their buffers, so this is a no-op for them.
function M._reset()
  internal.clear_globals()
end

return M
