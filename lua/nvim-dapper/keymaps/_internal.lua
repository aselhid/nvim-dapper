--- Internal helpers for the keymaps module.
---
--- Houses the actual `vim.keymap.set` and `vim.keymap.del` calls plus the
--- module-local tracking state required for idempotent global re-install
--- and buffer-local "already installed" short-circuiting.

local M = {}

--- Tracked global mappings. Each entry is the per-mapping record
--- `{ mode = "n"|"i"|..., lhs = "<key>" }` that was installed.
---@type table[]
M._installed_globals = {}

---@type table|nil  the last resolved-merge table fed to apply_global_keymaps
M._last_global_resolved = nil

--- Install one normalised mapping record. `record` must contain `mode` and
--- `lhs`; an optional `buf` field installs the mapping buffer-locally on
--- that buffer (no tracking — buffer death cleans it up). Without `buf`
--- the mapping is installed globally and tracked for future re-install.
---
---@param record { mode: string, lhs: string, rhs: function, desc: string, buf: integer|nil }
function M.install_one(record)
  assert(type(record) == "table" and type(record.lhs) == "string" and type(record.rhs) == "function",
    "[nvim-dapper.keymaps._internal] install_one: record requires lhs + rhs")
  local mode = record.mode or "n"
  local opts = {
    desc    = record.desc or ("nvim-dapper: " .. record.lhs),
    silent  = true,
    nowait  = true,
    noremap = true,
    expr    = record.expr == true,
  }
  if record.buf ~= nil then
    opts.buffer = record.buf
  end
  vim.keymap.set(mode, record.lhs, record.rhs, opts)
  if record.buf == nil then
    M._installed_globals[#M._installed_globals + 1] = { mode = mode, lhs = record.lhs }
  end
end

--- Remove every tracked global mapping. Used between repeat
--- `apply_global_keymaps` invocations and from `_reset()` for tests.
function M.clear_globals()
  for _, r in ipairs(M._installed_globals) do
    pcall(vim.keymap.del, r.mode, r.lhs)
  end
  M._installed_globals = {}
  M._last_global_resolved = nil
end

local FLAG = "dapper_keymaps_installed"

---@param buf integer
---@return boolean
function M.is_view_installed(buf)
  local ok, val = pcall(function() return vim.b[buf][FLAG] end)
  return ok and val == true
end

---@param buf integer
function M.mark_view_installed(buf)
  vim.b[buf][FLAG] = true
end

--- Test-only: forcibly clear the "installed" flag on a buffer so a test
--- can re-mount the same buffer multiple times.
---@param buf integer
function M.clear_view_installed(buf)
  pcall(function() vim.b[buf][FLAG] = nil end)
end

return M
