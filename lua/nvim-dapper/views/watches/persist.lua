--- Atomic JSON persistence for the watches view.
---
--- The on-disk file lives at `<stdpath('data')>/nvim-dapper/watches.json` and
--- holds `{"version": 1, "watches": [<string>, ...]}`. Reads are one-shot
--- synchronous via `vim.uv.fs_open`/`fs_fstat`/`fs_read`; writes are atomic
--- via `vim.uv.fs_open` (write the temp file) + `vim.uv.fs_rename`.
---
--- Missing file → empty list, no error. Corrupt JSON or `version != 1` →
--- empty list + `vim.notify` at warn level; the on-disk file is NOT deleted
--- so the user can repair it manually.
---
--- All reads/writes route through `M.file_path()`. Tests override via
--- `M._set_path(path)` so they never touch the user's real `stdpath('data')`.
---
--- Lint note: this module is the SOLE permitted entrypoint for filesystem
--- reads/writes inside `lua/nvim-dapper/views/watches/`. The CI lint forbids
--- `vim.fn.readfile`, `io.open`, `io.read`, and `vim.fn.system` from the
--- watches directory; only the `vim.uv.fs_*` shape used below is allowed.

local M = {}

local SCHEMA_VERSION = 1

---@type string|nil  test override path; nil means "compute from stdpath"
local override_path = nil

---Return the canonical watches file path. Tests override via `_set_path`.
---@return string
function M.file_path()
  if override_path ~= nil then return override_path end
  return vim.fn.stdpath("data") .. "/nvim-dapper/watches.json"
end

---PRIVATE. Test-only.
---@param path string|nil  nil clears the override
function M._set_path(path)
  override_path = path
end

---@param path string
---@return string|nil  the file contents, or nil if missing
local function read_file(path)
  local uv = vim.uv or vim.loop
  local fd = uv.fs_open(path, "r", 438)
  if not fd then return nil end
  local stat = uv.fs_fstat(fd)
  if not stat then
    uv.fs_close(fd)
    return nil
  end
  local data = uv.fs_read(fd, stat.size, 0) or ""
  uv.fs_close(fd)
  return data
end

---@param dir string
local function ensure_dir(dir)
  local uv = vim.uv or vim.loop
  local stat = uv.fs_stat(dir)
  if stat and stat.type == "directory" then return end
  -- Walk parents and mkdir each segment that does not exist. We do not
  -- use vim.fn.mkdir("p") because the lint forbids vim.fn.* for filesystem
  -- access; vim.uv.fs_mkdir is the supported path.
  local parts = {}
  for part in dir:gmatch("[^/]+") do parts[#parts + 1] = part end
  local prefix = dir:sub(1, 1) == "/" and "/" or ""
  local cur = prefix
  for _, part in ipairs(parts) do
    cur = (cur == "/" or cur == "") and (cur .. part) or (cur .. "/" .. part)
    local s = uv.fs_stat(cur)
    if not s then
      pcall(uv.fs_mkdir, cur, 493)  -- 0755
    end
  end
end

---Read the watch list from disk.
---
---Returns the list of expression strings (possibly empty) and never raises.
---Missing file → empty list. Corrupt JSON → warn + empty list. Version
---mismatch → warn + empty list.
---@return string[]
function M.read()
  local path = M.file_path()
  local raw = read_file(path)
  if raw == nil then return {} end
  local ok, decoded = pcall(vim.json.decode, raw)
  if not ok or type(decoded) ~= "table" then
    vim.notify(
      string.format(
        "[nvim-dapper.views.watches] persist: corrupt JSON at %s; starting with empty list (file preserved)",
        path
      ),
      vim.log.levels.WARN
    )
    return {}
  end
  if decoded.version ~= SCHEMA_VERSION then
    vim.notify(
      string.format(
        "[nvim-dapper.views.watches] persist: unsupported version %s at %s (expected %d); starting with empty list",
        tostring(decoded.version), path, SCHEMA_VERSION
      ),
      vim.log.levels.WARN
    )
    return {}
  end
  local list = decoded.watches
  if type(list) ~= "table" then return {} end
  local out = {}
  for i, v in ipairs(list) do
    if type(v) == "string" then out[#out + 1] = v
    else
      vim.notify(
        string.format(
          "[nvim-dapper.views.watches] persist: skipping non-string entry at index %d", i
        ),
        vim.log.levels.WARN
      )
    end
  end
  return out
end

---Write the list atomically via temp+rename.
---
---On failure, warns via `vim.notify` and returns false; the caller's
---in-memory list is unchanged so a subsequent action can retry.
---@param list string[]
---@return boolean ok
function M.write(list)
  local path = M.file_path()
  local dir = path:match("^(.*)/[^/]+$") or "."
  ensure_dir(dir)
  local tmp = path .. ".tmp"
  local uv = vim.uv or vim.loop
  -- Write the temp file FIRST, then rename. A crash between the temp write
  -- and the rename leaves a stale `.tmp` next to the real file but does
  -- not corrupt the canonical path; on next write the temp is overwritten.
  local encoded = vim.json.encode({ version = SCHEMA_VERSION, watches = list or {} })
  local fd, err = uv.fs_open(tmp, "w", 420)  -- 0644
  if not fd then
    vim.notify(
      string.format("[nvim-dapper.views.watches] persist: open(%s) failed: %s", tmp, tostring(err)),
      vim.log.levels.WARN
    )
    return false
  end
  local ok_write, write_err = uv.fs_write(fd, encoded, 0)
  uv.fs_close(fd)
  if not ok_write then
    vim.notify(
      string.format("[nvim-dapper.views.watches] persist: write(%s) failed: %s", tmp, tostring(write_err)),
      vim.log.levels.WARN
    )
    return false
  end
  local ok_rename, rename_err = uv.fs_rename(tmp, path)
  if not ok_rename then
    vim.notify(
      string.format(
        "[nvim-dapper.views.watches] persist: rename(%s -> %s) failed: %s",
        tmp, path, tostring(rename_err)
      ),
      vim.log.levels.WARN
    )
    return false
  end
  return true
end

return M
