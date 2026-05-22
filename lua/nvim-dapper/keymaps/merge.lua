--- Pure merge / validate / normalise logic for the keymaps layer.
---
--- This module contains no `vim.*` calls so it is unit-testable in plain Lua.
--- Its three exported functions:
---
---   * `normalise_value(value, default_mode)` — convert one value from the
---     user-facing grammar (string | string[] | {mode, lhs} | record[] | true
---     | false | nil) into either `nil` (disabled) or an array of normalised
---     `{ mode, lhs }` records.
---   * `validate_override_keys(overrides, valid_names, layer_label)` — raise
---     a clear error if any key in `overrides` is not in `valid_names`.
---   * `resolve(defaults, overrides)` — produce the merged per-action map
---     `{ [action_name] = { {mode, lhs}, ... } | nil }` without mutating
---     either input.

local M = {}

local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, vv in pairs(v) do out[k] = deepcopy(vv) end
  return out
end

local function is_record(t)
  return type(t) == "table"
    and type(t.lhs) == "string"
    and (t.mode == nil or type(t.mode) == "string")
end

local function is_array_of_strings(t)
  if type(t) ~= "table" then return false end
  if #t == 0 then return false end
  for i = 1, #t do
    if type(t[i]) ~= "string" then return false end
  end
  return true
end

local function is_array_of_records(t)
  if type(t) ~= "table" then return false end
  if #t == 0 then return false end
  for i = 1, #t do
    if not is_record(t[i]) then return false end
  end
  return true
end

--- Convert a single value-grammar element to a normalised array of records
--- or `nil` (when the value disables the action).
---
---@param value any
---@param default_mode string|nil  defaults to "n"
---@return table[]|nil  array of { mode, lhs } records, or nil to disable
function M.normalise_value(value, default_mode)
  local mode = default_mode or "n"
  if value == false then return nil end
  if value == true or value == nil then
    error("[nvim-dapper.keymaps.merge] normalise_value: 'true'/'nil' must be resolved against a default before calling this function", 2)
  end
  if type(value) == "string" then
    return { { mode = mode, lhs = value } }
  end
  if is_array_of_strings(value) then
    local out = {}
    for i = 1, #value do out[i] = { mode = mode, lhs = value[i] } end
    return out
  end
  if is_record(value) then
    return { { mode = value.mode or mode, lhs = value.lhs } }
  end
  if is_array_of_records(value) then
    local out = {}
    for i = 1, #value do
      out[i] = { mode = value[i].mode or mode, lhs = value[i].lhs }
    end
    return out
  end
  error(string.format(
    "[nvim-dapper.keymaps.merge] normalise_value: unsupported value shape (type=%s)",
    type(value)
  ), 2)
end

--- Validate that every key in `overrides` is a recognised action / operation
--- name. Raises with a clear message on first offending key.
---
---@param overrides table<string, any>
---@param valid_names string[]
---@param layer_label string  e.g. "variables view" or "global"
function M.validate_override_keys(overrides, valid_names, layer_label)
  if overrides == nil then return end
  if type(overrides) ~= "table" then
    error(string.format(
      "[nvim-dapper.keymaps] %s: overrides must be a table, got %s",
      tostring(layer_label), type(overrides)
    ), 2)
  end
  local valid_set = {}
  for _, n in ipairs(valid_names) do valid_set[n] = true end
  for k in pairs(overrides) do
    if type(k) ~= "string" or not valid_set[k] then
      local sorted = {}
      for _, n in ipairs(valid_names) do sorted[#sorted + 1] = n end
      table.sort(sorted)
      error(string.format(
        "[nvim-dapper.keymaps] %s: unknown action %q; valid: %s",
        tostring(layer_label), tostring(k), table.concat(sorted, ", ")
      ), 2)
    end
  end
end

--- Merge defaults with overrides. Returns a fresh table; inputs are not
--- mutated. Each entry in the output is either `nil` (action disabled) or
--- an array of normalised `{ mode, lhs }` records.
---
--- The value grammar for both `defaults` and `overrides`:
---   * string             — single key, default mode
---   * string[]           — multiple keys, default mode
---   * { mode, lhs }      — explicit-mode record
---   * { {mode, lhs}, … } — array of explicit-mode records
---   * false              — disable (overrides only — useless in defaults)
---   * true / nil         — keep default (overrides only)
---
---@param defaults table<string, any>
---@param overrides table<string, any>|nil
---@return table<string, table[]|nil>
function M.resolve(defaults, overrides)
  overrides = overrides or {}
  local out = {}
  local seen = {}
  for action, default_value in pairs(defaults) do
    seen[action] = true
    local ov = overrides[action]
    if ov == nil or ov == true then
      -- Keep default. The default is itself in the value grammar.
      out[action] = M.normalise_value(deepcopy(default_value), "n")
    elseif ov == false then
      out[action] = nil
    else
      out[action] = M.normalise_value(deepcopy(ov), "n")
    end
  end
  -- Actions present only in overrides (no default) still bind. Validation
  -- of override keys is the caller's responsibility (apply_view_keymaps
  -- builds its valid-action set from defaults ∪ view.list_actions()).
  for action, ov in pairs(overrides) do
    if not seen[action] then
      if ov == false or ov == true or ov == nil then
        out[action] = nil
      else
        out[action] = M.normalise_value(deepcopy(ov), "n")
      end
    end
  end
  return out
end

return M
