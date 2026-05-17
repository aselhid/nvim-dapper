-- Unit tests for nvim-dapper.extmark_pool.
-- Run with: nvim --headless -u tests/minimal_init.lua \
--   -c "lua require('plenary.test_harness').test_directory('tests/extmark_pool/', { sequential = true })" -c "qa!"

local pool = require("nvim-dapper.extmark_pool")

---@return integer
local function new_buf()
  return vim.api.nvim_create_buf(false, true)
end

---Synthesize an invalid buffer handle (create then wipe).
---@return integer
local function dead_buf()
  local b = new_buf()
  vim.api.nvim_buf_delete(b, { force = true })
  return b
end

---Find a pool.list() entry by name+owner.
local function find_entry(name, owner)
  for _, e in ipairs(pool.list()) do
    if e.name == name and e.owner == owner then return e end
  end
  return nil
end

describe("extmark_pool", function()
  before_each(function()
    pool._reset()
  end)

  -- ── 8.1 scope memoization, distinct ids, handle shape ───────────────────

  it("8.1a concern memoizes by name and reports scope/owner", function()
    local a1 = pool.concern("inline-values")
    local a2 = pool.concern("inline-values")
    assert.are.equal(a1, a2)
    assert.equals(a1.id, a2.id)
    assert.equals("concern", a1.scope)
    assert.is_nil(a1.owner)
    assert.equals("inline-values", a1.name)
    assert.equals("number", type(a1.id))
  end)

  it("8.1b distinct concern names yield distinct ids", function()
    local a = pool.concern("inline-values")
    local b = pool.concern("breakpoint-sign")
    assert.are_not.equal(a.id, b.id)
  end)

  it("8.1c instance reports scope+owner and memoizes per (name, owner)", function()
    local a1 = pool.instance("claim", "inv-42")
    local a2 = pool.instance("claim", "inv-42")
    assert.are.equal(a1, a2)
    assert.equals("instance", a1.scope)
    assert.equals("inv-42", a1.owner)
  end)

  it("8.1d instance allocations differ across owners", function()
    local a = pool.instance("claim", "inv-42")
    local b = pool.instance("claim", "inv-43")
    assert.are_not.equal(a.id, b.id)
  end)

  it("8.1e separator in name is rejected", function()
    assert.has_error(function() pool.concern("bad:name") end)
    assert.has_error(function() pool.instance("bad:name", "owner") end)
    assert.has_error(function() pool.instance("name", "bad:owner") end)
  end)

  it("8.1f non-string and empty-string names are rejected", function()
    assert.has_error(function() pool.concern(nil) end)
    assert.has_error(function() pool.concern(42) end)
    assert.has_error(function() pool.concern("") end)
    assert.has_error(function() pool.instance(nil, "owner") end)
    assert.has_error(function() pool.instance("", "owner") end)
    assert.has_error(function() pool.instance("name", nil) end)
    assert.has_error(function() pool.instance("name", "") end)
  end)

  -- ── 8.2 tracking ────────────────────────────────────────────────────────

  it("8.2.1 track is idempotent", function()
    local ns = pool.concern("inline-values")
    local buf = new_buf()
    pool.track(ns, buf)
    pool.track(ns, buf)
    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
  end)

  it("8.2.2 track silently refuses invalid buffers", function()
    local ns = pool.concern("inline-values")
    local bad = dead_buf()
    pool.track(ns, bad)  -- must not raise
    local entry = find_entry("inline-values", nil)
    assert.equals(0, entry.tracked_buffer_count)
  end)

  it("8.2.3a track rejects retired handles", function()
    local ns = pool.instance("claim", "inv-1")
    pool.retire("inv-1")
    assert.has_error(function() pool.track(ns, new_buf()) end)
    -- No bucket should have been created for the retired handle.
    for _, e in ipairs(pool.list()) do
      assert.are_not.equal(ns, e)
    end
  end)

  it("8.2.3b track rejects manually constructed handles", function()
    local fake = { id = 1, name = "inline-values", scope = "concern", owner = nil }
    assert.has_error(function() pool.track(fake, new_buf()) end)
  end)

  it("8.2.4 BufWipeout auto-untracks via ev.buf, not nvim_get_current_buf()", function()
    local ns = pool.concern("inline-values")
    local victim = new_buf()
    local other = new_buf()
    pool.track(ns, victim)
    pool.track(ns, other)

    -- Switch current buffer to `other` so a buggy handler reading
    -- nvim_get_current_buf() would untrack the WRONG buffer.
    vim.api.nvim_set_current_buf(other)
    vim.api.nvim_buf_delete(victim, { force = true })

    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
    assert.equals(other, entry.tracked_buffers[1])
  end)

  -- ── 8.3 bulk clear ──────────────────────────────────────────────────────

  it("8.3a clear walks only tracked buffers, empties the set", function()
    local ns = pool.concern("inline-values")
    local b1, b2, untracked = new_buf(), new_buf(), new_buf()
    pool.set_extmark(ns, b1, 0, 0, {})
    pool.set_extmark(ns, b2, 0, 0, {})

    -- Sanity: marks exist in b1, b2; untracked has none.
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(b1, ns.id, 0, -1, {}))
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(b2, ns.id, 0, -1, {}))

    -- Count nvim_buf_clear_namespace calls.
    local calls = {}
    local orig = vim.api.nvim_buf_clear_namespace
    vim.api.nvim_buf_clear_namespace = function(buf, id, lo, hi)
      table.insert(calls, buf)
      return orig(buf, id, lo, hi)
    end
    pool.clear("inline-values")
    vim.api.nvim_buf_clear_namespace = orig

    assert.equals(2, #calls)
    local seen = { [b1] = false, [b2] = false }
    for _, b in ipairs(calls) do seen[b] = true end
    assert.is_true(seen[b1] and seen[b2])
    assert.equals(0, #vim.api.nvim_buf_get_extmarks(b1, ns.id, 0, -1, {}))
    assert.equals(0, #vim.api.nvim_buf_get_extmarks(b2, ns.id, 0, -1, {}))

    local entry = find_entry("inline-values", nil)
    assert.equals(0, entry.tracked_buffer_count)
    -- untracked buffer should never have been touched.
    assert.is_true(vim.api.nvim_buf_is_valid(untracked))
  end)

  it("8.3b clear skips and drops invalid buffers", function()
    local ns = pool.concern("inline-values")
    local b = new_buf()
    pool.track(ns, b)
    -- Wipe with autocmds disabled so BufWipeout cannot run.
    vim.api.nvim_command("noautocmd bwipeout! " .. b)
    pool.clear("inline-values")  -- must not raise
    local entry = find_entry("inline-values", nil)
    assert.equals(0, entry.tracked_buffer_count)
  end)

  it("8.3c clear on unknown name is a silent no-op", function()
    pool.clear("never-allocated")  -- no raise
  end)

  it("8.3c2 clear_in_buffer on unknown name is a silent no-op", function()
    pool.clear_in_buffer("never-allocated", new_buf())  -- no raise
  end)

  it("8.3c3 clear_in_buffer on untracked buffer does not touch it", function()
    local ns = pool.concern("inline-values")
    local tracked_buf = new_buf()
    local untracked_buf = new_buf()
    pool.set_extmark(ns, tracked_buf, 0, 0, {})

    -- Spy: any clear call would be a contract violation.
    local calls = {}
    local orig = vim.api.nvim_buf_clear_namespace
    vim.api.nvim_buf_clear_namespace = function(buf, id, lo, hi)
      table.insert(calls, buf)
      return orig(buf, id, lo, hi)
    end
    pool.clear_in_buffer("inline-values", untracked_buf)
    vim.api.nvim_buf_clear_namespace = orig

    assert.equals(0, #calls)
    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
    assert.equals(tracked_buf, entry.tracked_buffers[1])
  end)

  it("8.3c4 clear_in_buffer skips API call for invalid buffer but drops the entry", function()
    local ns = pool.concern("inline-values")
    local b = new_buf()
    pool.track(ns, b)
    vim.api.nvim_command("noautocmd bwipeout! " .. b)

    local called = false
    local orig = vim.api.nvim_buf_clear_namespace
    vim.api.nvim_buf_clear_namespace = function(...) called = true; return orig(...) end
    pool.clear_in_buffer("inline-values", b)  -- must not raise
    vim.api.nvim_buf_clear_namespace = orig

    assert.is_false(called)
    local entry = find_entry("inline-values", nil)
    assert.equals(0, entry.tracked_buffer_count)
  end)

  it("8.3d clear_in_buffer is targeted", function()
    local ns = pool.concern("inline-values")
    local b1, b2 = new_buf(), new_buf()
    pool.set_extmark(ns, b1, 0, 0, {})
    pool.set_extmark(ns, b2, 0, 0, {})

    pool.clear_in_buffer("inline-values", b1)

    assert.equals(0, #vim.api.nvim_buf_get_extmarks(b1, ns.id, 0, -1, {}))
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(b2, ns.id, 0, -1, {}))
    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
    assert.equals(b2, entry.tracked_buffers[1])
  end)

  -- ── 8.3b set_extmark ────────────────────────────────────────────────────

  it("8.3b.1 set_extmark tracks the buffer and returns the mark id", function()
    local ns = pool.concern("inline-values")
    local buf = new_buf()
    local id = pool.set_extmark(ns, buf, 0, 0, {})
    assert.equals("number", type(id))
    assert.is_true(id > 0)
    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
    assert.equals(buf, entry.tracked_buffers[1])
  end)

  it("8.3b.2 set_extmark forwards opts by reference", function()
    local ns = pool.concern("inline-values")
    local buf = new_buf()
    local opts = { virt_text = { { "x", "Comment" } }, hl_group = "Error", priority = 42 }

    local captured = nil
    local orig = vim.api.nvim_buf_set_extmark
    vim.api.nvim_buf_set_extmark = function(b, id, l, c, o)
      captured = o
      return orig(b, id, l, c, o)
    end
    pool.set_extmark(ns, buf, 0, 0, opts)
    vim.api.nvim_buf_set_extmark = orig

    assert.are.equal(opts, captured)  -- same reference
  end)

  it("8.3b.3 set_extmark + clear actually removes the mark", function()
    local ns = pool.concern("inline-values")
    local buf = new_buf()
    pool.set_extmark(ns, buf, 0, 0, {})
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(buf, ns.id, 0, -1, {}))
    pool.clear("inline-values")
    assert.equals(0, #vim.api.nvim_buf_get_extmarks(buf, ns.id, 0, -1, {}))
  end)

  it("8.3b.4 set_extmark rejects retired handles before any write", function()
    local ns = pool.instance("claim", "inv-1")
    local buf = new_buf()
    pool.retire("inv-1")

    local called = false
    local orig = vim.api.nvim_buf_set_extmark
    vim.api.nvim_buf_set_extmark = function(...) called = true; return orig(...) end
    local ok = pcall(pool.set_extmark, ns, buf, 0, 0, {})
    vim.api.nvim_buf_set_extmark = orig

    assert.is_false(ok)
    assert.is_false(called)
  end)

  -- ── 8.4 retire ──────────────────────────────────────────────────────────

  it("8.4.1 retire clears every instance namespace for the owner", function()
    local ns1 = pool.instance("claim", "inv-1")
    local ns2 = pool.instance("provenance", "inv-1")
    local buf = new_buf()
    pool.set_extmark(ns1, buf, 0, 0, {})
    pool.set_extmark(ns2, buf, 0, 0, {})
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(buf, ns1.id, 0, -1, {}))
    assert.equals(1, #vim.api.nvim_buf_get_extmarks(buf, ns2.id, 0, -1, {}))

    pool.retire("inv-1")

    assert.equals(0, #vim.api.nvim_buf_get_extmarks(buf, ns1.id, 0, -1, {}))
    assert.equals(0, #vim.api.nvim_buf_get_extmarks(buf, ns2.id, 0, -1, {}))
    -- list excludes retired entries.
    assert.is_nil(find_entry("claim", "inv-1"))
    assert.is_nil(find_entry("provenance", "inv-1"))
  end)

  it("8.4.2 post-retire instance returns a fresh handle table with empty tracked set", function()
    local h1 = pool.instance("claim", "inv-1")
    local buf = new_buf()
    pool.set_extmark(h1, buf, 0, 0, {})
    pool.retire("inv-1")
    local h3 = pool.instance("claim", "inv-1")

    assert.are_not.equal(h1, h3)  -- distinct table by reference
    local entry = find_entry("claim", "inv-1")
    assert.equals(0, entry.tracked_buffer_count)
  end)

  it("8.4.3 post-retire instance id matches pre-retire (regression sentinel)", function()
    -- This assertion guards two distinct breakages with the same check:
    --   (a) The pool accidentally starts rotating ids (e.g. a counter
    --       suffix is added to the registry name).
    --   (b) Neovim's nvim_create_namespace stops memoizing by name in a
    --       future version, so re-allocation no longer reuses the id.
    -- If this fails, identify which case from the diff: a pool change
    -- points at (a); a clean pool against a new Neovim points at (b).
    local h1 = pool.instance("claim", "inv-1")
    local id1 = h1.id
    pool.retire("inv-1")
    local h2 = pool.instance("claim", "inv-1")
    assert.equals(id1, h2.id)
  end)

  it("8.4.4 retire on unknown owner is a silent no-op", function()
    pool.concern("inline-values")
    local before = pool.list()
    pool.retire("never-allocated")
    local after = pool.list()
    assert.equals(#before, #after)
  end)

  it("8.4.5 retire is idempotent across repeated calls", function()
    pool.instance("claim", "inv-1")
    pool.instance("provenance", "inv-1")
    pool.retire("inv-1")
    pool.retire("inv-1")  -- second call must not raise
    pool.retire("inv-1")  -- third call must not raise
    assert.is_nil(find_entry("claim", "inv-1"))
    assert.is_nil(find_entry("provenance", "inv-1"))
  end)

  -- ── 8.4b error traceback points at user call site ───────────────────────

  it("8.4b track/set_extmark error reports the user's call site, not the module", function()
    local ns = pool.instance("claim", "inv-1")
    pool.retire("inv-1")
    local buf = new_buf()

    -- Wrap in Lua closures so the stack frame above M.track / M.set_extmark
    -- is Lua (this spec file), not the C-level pcall trampoline.
    local ok1, err1 = pcall(function() pool.track(ns, buf) end)
    assert.is_false(ok1)
    -- The error message is prefixed with "path:line: " by Lua at the
    -- level= position. We require that position to be in the test file,
    -- not in lua/nvim-dapper/extmark_pool/init.lua.
    assert.is_not_nil(string.find(err1, "init_spec%.lua"))
    assert.is_nil(string.find(err1, "extmark_pool/init%.lua"))

    local ok2, err2 = pcall(function() pool.set_extmark(ns, buf, 0, 0, {}) end)
    assert.is_false(ok2)
    assert.is_not_nil(string.find(err2, "init_spec%.lua"))
    assert.is_nil(string.find(err2, "extmark_pool/init%.lua"))
  end)

  -- ── 8.5 list snapshot shape ─────────────────────────────────────────────

  it("8.5a tracked_buffers is a shallow copy, not the internal table", function()
    local ns = pool.concern("inline-values")
    local buf = new_buf()
    pool.track(ns, buf)
    local entry = find_entry("inline-values", nil)
    entry.tracked_buffers[#entry.tracked_buffers + 1] = 9999  -- mutate the snapshot
    local entry2 = find_entry("inline-values", nil)
    assert.equals(1, entry2.tracked_buffer_count)
  end)

  it("8.5b valid_buffer_count distinguishes invalid buffers in the tracked set", function()
    local ns = pool.concern("inline-values")
    local good = new_buf()
    pool.track(ns, good)
    local bad = new_buf()
    pool.track(ns, bad)
    -- Wipe bad without firing BufWipeout so it lingers in the tracked set.
    vim.api.nvim_command("noautocmd bwipeout! " .. bad)

    local entry = find_entry("inline-values", nil)
    assert.equals(2, entry.tracked_buffer_count)
    assert.equals(1, entry.valid_buffer_count)
  end)

  it("8.5c retired instance namespaces are excluded from list", function()
    pool.instance("claim", "inv-1")
    assert.is_not_nil(find_entry("claim", "inv-1"))
    pool.retire("inv-1")
    assert.is_nil(find_entry("claim", "inv-1"))
  end)

  -- ── 8.6 singleton + reset ───────────────────────────────────────────────

  it("8.6a two requires return the same module table", function()
    local a = require("nvim-dapper.extmark_pool")
    local b = require("nvim-dapper.extmark_pool")
    assert.are.equal(a, b)
  end)

  it("8.6b _reset clears all state and re-registers the autocmd", function()
    local ns = pool.concern("inline-values")
    pool.track(ns, new_buf())
    pool.instance("claim", "inv-1")
    assert.is_true(#pool.list() > 0)

    pool._reset()
    assert.equals(0, #pool.list())

    -- After reset, the BufWipeout autocmd must still untrack a wiped buffer.
    local ns2 = pool.concern("inline-values")
    local victim = new_buf()
    local other = new_buf()
    pool.track(ns2, victim)
    pool.track(ns2, other)
    vim.api.nvim_set_current_buf(other)
    vim.api.nvim_buf_delete(victim, { force = true })
    local entry = find_entry("inline-values", nil)
    assert.equals(1, entry.tracked_buffer_count)
  end)
end)
