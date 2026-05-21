--- Async source-line preview cache for the breakpoints view.
---
--- Each source-breakpoint row renders a single-line excerpt from the source
--- file at the breakpoint's line. Reading the file synchronously for every
--- row at mount is unsafe for users with hundreds of breakpoints; the view
--- therefore defers preview reads until the row enters the window of
--- interest (visible rows + lookahead band around the cursor).
---
--- All reads go through `vim.uv.fs_open` / `fs_fstat` / `fs_read` (the
--- async / non-blocking shape). The view lint forbids `vim.fn.readfile`,
--- `vim.fn.system`, `io.open`, `io.read`.
---
--- Cache shape:
---   { [path] = { mtime = <ns>, lines = { "line1", "line2", ... } } }
---
--- A read for an unreadable path stores `{ mtime = -1, lines = false }`
--- so future requests render the em-dash placeholder without re-issuing
--- the fs_open. Successful reads are reused across re-renders as long as
--- the file's mtime is unchanged.

local M = {}

---@type table<string, { mtime: integer, lines: string[]|false }>
local cache = {}

---@type table<string, boolean>  paths currently being read (de-dup in-flight)
local in_flight = {}

---@type fun(path: string)|nil    called after a read completes; lets the view re-render
local on_complete = function(_path) end

---@param fn fun(path: string)
function M._set_on_complete(fn)
  if type(fn) ~= "function" then
    error("[nvim-dapper.views.breakpoints.preview] _set_on_complete: fn must be a function", 2)
  end
  on_complete = fn
end

local function uv() return vim.uv or vim.loop end

---Return the cached single line for `path:line` (1-based), or nil if not yet
---read. Callers that get nil should call `M.request(path)` to schedule a
---read; the on_complete callback fires once cached and the row re-renders.
---@param path string
---@param line integer  1-based source line
---@return string|nil, "missing"|"ready"|"unreadable"
function M.get_line(path, line)
  local entry = cache[path]
  if entry == nil then return nil, "missing" end
  if entry.lines == false then return nil, "unreadable" end
  local L = entry.lines[line]
  if L == nil then return "", "ready" end
  return L, "ready"
end

---Has a read completed for `path`? (Either success or failure.)
---@param path string
---@return boolean
function M.has(path)
  return cache[path] ~= nil
end

---Read `path` asynchronously and store the result in the cache. If the path
---is already cached AND its mtime is unchanged, a no-op. If the path is
---already in flight, a no-op. Otherwise opens / stats / reads / closes
---through `vim.uv.fs_*` and invokes `on_complete(path)` when done.
---@param path string
function M.request(path)
  if type(path) ~= "string" or path == "" then return end
  if in_flight[path] then return end

  -- mtime-revalidation: if cached, see if mtime has changed.
  local u = uv()
  local existing = cache[path]
  if existing ~= nil and existing.lines ~= false then
    local stat = u.fs_stat(path)
    if stat == nil then
      -- file disappeared since last read; mark unreadable
      cache[path] = { mtime = -1, lines = false }
      on_complete(path)
      return
    end
    local mt = stat.mtime
    local stat_mtime = mt and ((mt.sec or mt) * 1000000000 + (mt.nsec or 0)) or 0
    if stat_mtime == existing.mtime then return end  -- cache valid
    -- mtime changed → fall through and re-read
  end

  in_flight[path] = true

  local function finalize(lines, mtime)
    in_flight[path] = nil
    cache[path] = { mtime = mtime or 0, lines = lines }
    pcall(on_complete, path)
  end

  -- vim.uv.fs_open accepts a callback for async behaviour, but the four-arg
  -- form is the documented signature: (path, flags, mode, cb).
  u.fs_open(path, "r", 438, function(err, fd)
    if err or not fd then
      vim.schedule(function() finalize(false, -1) end)
      return
    end
    u.fs_fstat(fd, function(serr, stat)
      if serr or not stat then
        u.fs_close(fd, function() end)
        vim.schedule(function() finalize(false, -1) end)
        return
      end
      local size = stat.size or 0
      if size == 0 then
        u.fs_close(fd, function() end)
        local mt_t = stat.mtime
        local mt = mt_t and ((mt_t.sec or mt_t) * 1000000000 + (mt_t.nsec or 0)) or 0
        vim.schedule(function() finalize({}, mt) end)
        return
      end
      u.fs_read(fd, size, 0, function(rerr, data)
        u.fs_close(fd, function() end)
        if rerr or not data then
          vim.schedule(function() finalize(false, -1) end)
          return
        end
        local lines = {}
        for line in (data .. "\n"):gmatch("([^\n]*)\n") do
          lines[#lines + 1] = line
        end
        local mt_t = stat.mtime
        local mt = mt_t and ((mt_t.sec or mt_t) * 1000000000 + (mt_t.nsec or 0)) or 0
        vim.schedule(function() finalize(lines, mt) end)
      end)
    end)
  end)
end

---Returns the count of distinct paths currently cached (test introspection).
---@return integer
function M._cache_size()
  local n = 0
  for _ in pairs(cache) do n = n + 1 end
  return n
end

---Test-only seeding for deterministic specs that don't want to round-trip
---the filesystem.
---@param path string
---@param lines string[]|false
---@param mtime integer|nil
function M._seed(path, lines, mtime)
  cache[path] = { mtime = mtime or 0, lines = lines }
end

---PRIVATE. Test-only.
function M._reset()
  cache = {}
  in_flight = {}
  on_complete = function(_path) end
end

return M
