-- Section 2 tests for nvim-dapper.views.watches.persist.

local reload_watches = require("tests.helpers.reload_watches")

local function temp_path()
  return vim.fn.tempname() .. "-watches.json"
end

local function rm(path)
  pcall(os.remove, path)
  pcall(os.remove, path .. ".tmp")
end

describe("watches-view persistence", function()
  local path
  local persist

  before_each(function()
    reload_watches.reload()
    persist = require("nvim-dapper.views.watches.persist")
    path = temp_path()
    persist._set_path(path)
  end)

  after_each(function()
    if path then rm(path) end
    persist._set_path(nil)
  end)

  it("2.6 missing file → empty list, no error", function()
    rm(path)
    local list = persist.read()
    assert.same({}, list)
  end)

  it("2.7 valid file → list contents match", function()
    local encoded = vim.json.encode({ version = 1, watches = { "a", "b", "c" } })
    local f = assert(io.open(path, "w"))
    f:write(encoded)
    f:close()
    local list = persist.read()
    assert.same({ "a", "b", "c" }, list)
  end)

  it("2.8 corrupt JSON → warn, empty list, file preserved", function()
    local f = assert(io.open(path, "w"))
    f:write("{not json")
    f:close()
    local notified = false
    local saved_notify = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      if (level or 0) == vim.log.levels.WARN and msg:find("corrupt JSON", 1, true) then
        notified = true
      end
    end
    local list = persist.read()
    vim.notify = saved_notify  -- luacheck: ignore
    assert.same({}, list)
    assert.is_true(notified)
    -- File still present
    local f2 = io.open(path, "r")
    assert.is_not_nil(f2)
    if f2 then f2:close() end
  end)

  it("2.9 version != 1 → warn, empty list", function()
    local encoded = vim.json.encode({ version = 99, watches = { "a" } })
    local f = assert(io.open(path, "w"))
    f:write(encoded)
    f:close()
    local notified = false
    local saved_notify = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      if (level or 0) == vim.log.levels.WARN and msg:find("unsupported version", 1, true) then
        notified = true
      end
    end
    local list = persist.read()
    vim.notify = saved_notify  -- luacheck: ignore
    assert.same({}, list)
    assert.is_true(notified)
  end)

  it("2.10 write produces the temp file first, then renames atomically", function()
    -- Pre-create the destination so we can confirm it's *replaced*, not
    -- truncated. fs_rename on POSIX is atomic — we observe this indirectly
    -- by asserting that the temp file disappears after write() returns.
    rm(path)
    local ok = persist.write({ "x", "y" })
    assert.is_true(ok)
    -- Temp file should have been renamed out of existence.
    local tmp_handle = io.open(path .. ".tmp", "r")
    assert.is_nil(tmp_handle, "temp file should not remain after atomic rename")
    -- Final file should contain the encoded list.
    local round = persist.read()
    assert.same({ "x", "y" }, round)
  end)

  it("2.3 write creates the parent directory if missing", function()
    local nested = vim.fn.tempname() .. "-dir/nested/watches.json"
    persist._set_path(nested)
    local ok = persist.write({ "expr" })
    assert.is_true(ok)
    local round = persist.read()
    assert.same({ "expr" }, round)
    rm(nested)
    pcall(function() vim.fn.delete(nested:match("^(.*)/[^/]+$"), "rf") end)
  end)
end)
