--- In-memory state module for the output view.
---
--- Owns:
---   * the entries array (append-only, rolling cap at max_lines)
---   * debounced redraw scheduling

local M = {}

-- ─── External refs (injected by init.lua at on_mount) ───────────────────────

local panel_ref  = nil
local config_ref = nil
local view_id    = "output"

function M._inject(refs)
  panel_ref  = refs.panel  or panel_ref
  config_ref = refs.config or config_ref
end

function M._clear_refs()
  panel_ref  = nil
  config_ref = nil
end

-- ─── State ───────────────────────────────────────────────────────────────────

---@class dapper.output.Entry
---@field category string   "stdout" | "stderr" | "console" | "telemetry" | string
---@field text     string   one line of output (no embedded newlines)
---@field source   table|nil
---@field line     integer|nil
---@field column   integer|nil

---@type dapper.output.Entry[]
local entries = {}

-- ─── Debounced redraw ────────────────────────────────────────────────────────

local debounce_timer = nil

local function request_redraw()
  if not panel_ref then return end
  local debounce = (config_ref and config_ref.debounce_ms) or 16
  if debounce == 0 then
    panel_ref.request_redraw(view_id)
    return
  end
  if debounce_timer then
    pcall(function() debounce_timer:stop() end)
    pcall(function() debounce_timer:close() end)
    debounce_timer = nil
  end
  debounce_timer = vim.defer_fn(function()
    debounce_timer = nil
    if panel_ref then panel_ref.request_redraw(view_id) end
  end, debounce)
end

-- ─── Helpers ─────────────────────────────────────────────────────────────────

local function max_lines()
  return (config_ref and config_ref.max_lines) or 1000
end

local function trim_to_cap()
  local cap    = max_lines()
  local excess = #entries - cap
  if excess <= 0 then return end
  for i = 1, cap do entries[i] = entries[i + excess] end
  for i = cap + 1, #entries do entries[i] = nil end
end

-- ─── Public API ──────────────────────────────────────────────────────────────

---Append output text. Splits embedded newlines into separate entries.
---Trims the oldest entries if the count exceeds max_lines.
---@param category string
---@param text     string
---@param source   table|nil
---@param line     integer|nil
---@param column   integer|nil
function M.append(category, text, source, line, column)
  local segs = vim.split(text, "\n", { plain = true })
  -- Remove trailing empty element if text ended with \n.
  if segs[#segs] == "" then table.remove(segs) end
  for _, seg in ipairs(segs) do
    if seg ~= "" then
      entries[#entries + 1] = {
        category = category,
        text     = seg,
        source   = source,
        line     = line,
        column   = column,
      }
    end
  end
  trim_to_cap()
  request_redraw()
end

---Empty the entries list.
function M.clear()
  entries = {}
  request_redraw()
end

---Return a shallow copy of the entries array (safe for the renderer).
---@return dapper.output.Entry[]
function M.snapshot()
  local copy = {}
  for i, e in ipairs(entries) do copy[i] = e end
  return copy
end

-- ─── Test introspection ──────────────────────────────────────────────────────

function M._entries() return entries end

-- ─── Reset (test-only) ───────────────────────────────────────────────────────

function M._reset()
  if debounce_timer then
    pcall(function() debounce_timer:stop() end)
    pcall(function() debounce_timer:close() end)
    debounce_timer = nil
  end
  entries    = {}
  panel_ref  = nil
  config_ref = nil
end

return M
