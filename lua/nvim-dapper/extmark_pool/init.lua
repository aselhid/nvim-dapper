--- Central extmark namespace pool for nvim-dapper.
---
--- This is the SOLE allocator of `vim.api.nvim_create_namespace` in the
--- plugin (project rule §3.5). Every extmark-writing surface must obtain
--- its namespace through this module so cross-concern bulk cleanup is
--- possible without scanning every buffer.
---
--- Two scope kinds:
---   * `pool.concern(name)`  — plugin-lifetime, memoized by `name`.
---   * `pool.instance(name, owner_id)` — bound to an owner lifecycle,
---     released via `pool.retire(owner_id)`.
---
--- The `Namespace` handle is opaque: `{ id, name, scope, owner }`. Callers
--- must not construct or mutate handles directly. The `id` field is the
--- integer expected by `vim.api.nvim_buf_*` calls.
---
--- See docs/extmark-pool.md for the full API and rationale.

---@class dapper.Namespace
---@field id      integer            namespace id from nvim_create_namespace
---@field name    string             logical name (without "nvim-dapper:" prefix)
---@field scope   "concern"|"instance"
---@field owner   string|nil         owner_id for instance scope, nil for concern

local api = vim.api

local M = {}

-- ─── Private state (task 1.2) ───────────────────────────────────────────────

---@type table<string, dapper.Namespace>
local concerns = {}

---@type table<string, table<string, dapper.Namespace>>
local instances = {}

---@type table<dapper.Namespace, table<integer, true>>
local tracked = {}

local AUGROUP_NAME = "nvim-dapper-extmark-pool"
local PREFIX = "nvim-dapper:"
local SEP = ":"

-- ─── Internal helpers ───────────────────────────────────────────────────────

---@param ns any
---@return boolean
local function is_live_handle(ns)
  if type(ns) ~= "table" then return false end
  if ns.scope == "concern" then
    return concerns[ns.name] == ns
  elseif ns.scope == "instance" then
    local by_name = instances[ns.owner]
    return by_name ~= nil and by_name[ns.name] == ns
  end
  return false
end

---@param ns any
local function assert_live_handle(ns)
  if not is_live_handle(ns) then
    -- level=3 so the error reports the user's call site (caller of
    -- M.track / M.set_extmark), not a line inside this module.
    error(
      "[nvim-dapper.extmark_pool] handle is not a live pool-owned namespace "
        .. "(retired, manually constructed, or from a previous _reset)",
      3
    )
  end
end

---@param s any
---@param label string
local function assert_no_separator(s, label)
  if type(s) ~= "string" or s == "" then
    error(string.format("[nvim-dapper.extmark_pool] %s must be a non-empty string", label), 3)
  end
  if s:find(SEP, 1, true) then
    error(
      string.format(
        "[nvim-dapper.extmark_pool] %s %q must not contain %q (used as registry separator)",
        label, s, SEP
      ),
      3
    )
  end
end

-- ─── Autocmd: auto-untrack on BufWipeout (tasks 3.2, 3.3) ───────────────────

local function _setup()
  local group = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      -- MUST read from ev.buf — `<abuf>` is the wiped buffer; the current
      -- buffer (`%`) is not necessarily the target of BufWipeout. See
      -- design.md D3.
      local buf = ev.buf
      for _, set in pairs(tracked) do
        set[buf] = nil
      end
    end,
  })
end

-- ─── Allocation (tasks 2.1–2.3) ─────────────────────────────────────────────

---Allocate or look up a plugin-lifetime, concern-scoped namespace.
---Repeated calls with the same name return the same handle.
---@param name string
---@return dapper.Namespace
function M.concern(name)
  assert_no_separator(name, "concern name")
  local existing = concerns[name]
  if existing then return existing end
  local id = api.nvim_create_namespace(PREFIX .. name)
  local handle = { id = id, name = name, scope = "concern", owner = nil }
  concerns[name] = handle
  tracked[handle] = {}
  return handle
end

---Allocate or look up an owner-scoped instance namespace.
---Memoized on `(owner_id, name)` until `pool.retire(owner_id)` is called.
---@param name string
---@param owner_id string
---@return dapper.Namespace
function M.instance(name, owner_id)
  assert_no_separator(name, "instance name")
  assert_no_separator(owner_id, "owner_id")
  local by_name = instances[owner_id]
  if by_name then
    local existing = by_name[name]
    if existing then return existing end
  else
    by_name = {}
    instances[owner_id] = by_name
  end
  local id = api.nvim_create_namespace(PREFIX .. name .. SEP .. owner_id)
  local handle = { id = id, name = name, scope = "instance", owner = owner_id }
  by_name[name] = handle
  tracked[handle] = {}
  return handle
end

-- ─── Buffer tracking (task 3.1) ─────────────────────────────────────────────

---Record `buf` as containing marks for `ns`. Idempotent.
---Rejects retired or manually constructed handles with a clear error.
---Silently refuses invalid buffers (races with BufWipeout).
---@param ns dapper.Namespace
---@param buf integer
function M.track(ns, buf)
  assert_live_handle(ns)
  if not api.nvim_buf_is_valid(buf) then return end
  tracked[ns][buf] = true
end

-- ─── Bulk clear (tasks 4.1, 4.2) ────────────────────────────────────────────

---Internal: clear `ns` across every tracked buffer, then empty the set.
---Skips and drops invalid buffers — load-bearing for windows where
---BufWipeout does not fire (see design.md D4).
---@param ns dapper.Namespace
local function clear_handle(ns)
  local set = tracked[ns]
  if not set then return end
  for buf in pairs(set) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
    end
    set[buf] = nil
  end
end

---Clear a concern-scoped namespace across every tracked buffer.
---Unknown names are a silent no-op. Does NOT clear instance namespaces —
---those are cleared by `pool.retire(owner_id)`.
---@param name string
function M.clear(name)
  local ns = concerns[name]
  if not ns then return end
  clear_handle(ns)
end

---Clear a concern-scoped namespace within one buffer and untrack it.
---No-op if `name` is unknown or `buf` is not in the tracked set for `name` —
---this mirrors `clear`'s "walks only tracked buffers" contract so the
---function never touches buffers the pool didn't write to.
---@param name string
---@param buf integer
function M.clear_in_buffer(name, buf)
  local ns = concerns[name]
  if not ns then return end
  if not tracked[ns][buf] then return end
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  end
  tracked[ns][buf] = nil
end

-- ─── Track-and-write helper (tasks 4b.1–4b.3) ───────────────────────────────

---Thin discipline enforcer: track `buf` then call
---`vim.api.nvim_buf_set_extmark(buf, ns.id, line, col, opts)`. Returns the
---mark id from the underlying API. `opts` is forwarded by reference — no
---fields are added, removed, defaulted, or interpreted.
---
---Inlines the body of `M.track` rather than delegating so a rejected
---handle reports the user's `set_extmark` call site instead of pointing
---inside the module.
---@param ns dapper.Namespace
---@param buf integer
---@param line integer
---@param col integer
---@param opts table
---@return integer mark_id
function M.set_extmark(ns, buf, line, col, opts)
  assert_live_handle(ns)
  if api.nvim_buf_is_valid(buf) then
    tracked[ns][buf] = true
  end
  return api.nvim_buf_set_extmark(buf, ns.id, line, col, opts)
end

-- ─── Instance retirement (tasks 5.1–5.3) ────────────────────────────────────

---Clear every instance-scoped namespace allocated under `owner_id` across
---its tracked buffers and drop the Lua-side state. Previously returned
---handles for this owner are no longer live and will be rejected by
---`track`/`set_extmark`.
---
---Note: Neovim's `nvim_create_namespace` memoizes by name string, so a
---subsequent `pool.instance(name, owner_id)` returns a fresh handle table
---wrapping the same integer id. The retirement boundary is enforced by the
---bulk clear and the dropped Lua state, not by id rotation. See design.md D5.
---@param owner_id string
function M.retire(owner_id)
  local by_name = instances[owner_id]
  if not by_name then return end
  for _, ns in pairs(by_name) do
    clear_handle(ns)
    tracked[ns] = nil
  end
  instances[owner_id] = nil
end

-- ─── Introspection (tasks 6.1, 6.2) ─────────────────────────────────────────

---Snapshot of every live namespace. Each entry:
---  `{ name, scope, owner, tracked_buffers, tracked_buffer_count, valid_buffer_count }`.
---`tracked_buffers` is a shallow copy — mutating it does not affect pool state.
---`valid_buffer_count` is computed at snapshot time; a discrepancy with
---`tracked_buffer_count` is the documented leak-diagnosis signal.
---@return table[]
function M.list()
  local out = {}
  local function snapshot(ns)
    local set = tracked[ns] or {}
    local bufs = {}
    local valid = 0
    for buf in pairs(set) do
      bufs[#bufs + 1] = buf
      if api.nvim_buf_is_valid(buf) then valid = valid + 1 end
    end
    out[#out + 1] = {
      name                 = ns.name,
      scope                = ns.scope,
      owner                = ns.owner,
      tracked_buffers      = bufs,
      tracked_buffer_count = #bufs,
      valid_buffer_count   = valid,
    }
  end
  for _, ns in pairs(concerns) do snapshot(ns) end
  for _, by_name in pairs(instances) do
    for _, ns in pairs(by_name) do snapshot(ns) end
  end
  return out
end

-- ─── Test reset hook (tasks 7.1, 7.2) ───────────────────────────────────────

---PRIVATE. Test-only: reset all state and re-register the BufWipeout
---autocmd. Not part of the public API; do not call from plugin code.
function M._reset()
  concerns = {}
  instances = {}
  tracked = {}
  _setup()
end

-- ─── Module initialisation ──────────────────────────────────────────────────

_setup()

return M
