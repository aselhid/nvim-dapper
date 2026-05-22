-- Section 4 tests for nvim-dapper.keymaps — buffer-local view-keymap
-- installer behaviour.

describe("nvim-dapper.keymaps apply_view_keymaps", function()
  local keymaps, internal

  local function reset_module(view_id)
    package.loaded["nvim-dapper.panel.main"]              = nil
    package.loaded["nvim-dapper.views." .. view_id]       = nil
    package.loaded["nvim-dapper.views." .. view_id .. ".actions"] = nil
    package.loaded["nvim-dapper.keymaps"]                 = nil
    package.loaded["nvim-dapper.keymaps.global"]          = nil
    package.loaded["nvim-dapper.keymaps._internal"]       = nil
    package.loaded["nvim-dapper.keymaps.views"]           = nil
    package.loaded["nvim-dapper.keymaps.merge"]           = nil
  end

  local function fresh_view(view_id)
    reset_module(view_id)
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})
    local view = require("nvim-dapper.views." .. view_id)
    view.setup({})
    keymaps  = require("nvim-dapper.keymaps")
    internal = require("nvim-dapper.keymaps._internal")
    return view
  end

  local function new_scratch_buf()
    return vim.api.nvim_create_buf(false, true)
  end

  it("4.3a first call installs maps for variables view", function()
    local _ = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables")
    local maps = vim.api.nvim_buf_get_keymap(buf, "n")
    assert.is_true(#maps > 0, "expected at least one buffer-local mapping")
  end)

  it("4.3b second call on same buffer is a no-op", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables")
    local count_before = #vim.api.nvim_buf_get_keymap(buf, "n")
    keymaps.apply_view_keymaps(buf, "variables")
    local count_after  = #vim.api.nvim_buf_get_keymap(buf, "n")
    assert.equal(count_before, count_after)
  end)

  it("4.3c every map has nowait/silent/noremap and non-empty desc", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables")
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      -- noremap reports as 1 / 0
      assert.equal(1, m.noremap, "noremap should be 1 for " .. (m.lhs or "?"))
      assert.equal(1, m.silent,  "silent should be 1 for "  .. (m.lhs or "?"))
      assert.equal(1, m.nowait,  "nowait should be 1 for "  .. (m.lhs or "?"))
      assert.is_truthy(m.desc and #m.desc > 0, "desc should be non-empty")
    end
  end)

  it("4.3d pressing a mapped key calls the view's dispatch with the action", function()
    local view = fresh_view("variables")
    local buf  = new_scratch_buf()

    -- Patch dispatch so we can observe the call.
    local recorded
    local orig_dispatch = view.dispatch
    view.dispatch = function(action, ctx)  -- luacheck: ignore
      recorded = { action = action, ctx = ctx }
      return orig_dispatch(action, ctx)
    end

    keymaps.apply_view_keymaps(buf, "variables")
    -- Find the buffer-local mapping for `<CR>` and invoke its RHS directly.
    local rhs
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      if m.lhs == "<CR>" and m.callback then rhs = m.callback; break end
    end
    assert.is_function(rhs, "<CR> mapping should be installed")
    -- Switch into the buffer so nvim_get_current_win() returns the buffer's window.
    -- For this test it is sufficient to call the callback directly.
    rhs()
    assert.is_not_nil(recorded, "dispatch should have been invoked")
    assert.equal("jump-to-source", recorded.action)
    view.dispatch = orig_dispatch  -- luacheck: ignore
  end)

  it("4.3e overrides=false installs nothing", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables", false)
    assert.equal(0, #vim.api.nvim_buf_get_keymap(buf, "n"))
  end)

  it("4.3f per-action false override skips that action", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables", { ["jump-to-source"] = false })
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      assert.is_not.equal("<CR>", m.lhs)
      assert.is_not.equal("o",    m.lhs)
    end
    -- But other defaults still installed.
    local has_l = false
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      if m.lhs == "l" then has_l = true end
    end
    assert.is_true(has_l, "non-disabled defaults should still be installed")
  end)

  it("4.3g unknown action raises and leaves buffer with no partial maps", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    assert.has_error(function()
      keymaps.apply_view_keymaps(buf, "variables", { ["expand-stack"] = "x" })
    end)
    assert.equal(0, #vim.api.nvim_buf_get_keymap(buf, "n"))
  end)

  it("array override binds multiple keys to the same action", function()
    local _   = fresh_view("variables")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "variables", {
      ["jump-to-source"] = { "<CR>", "<2-LeftMouse>", "gd" },
    })
    local seen = { ["<CR>"] = false, gd = false }
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      if m.lhs == "<CR>" then seen["<CR>"] = true end
      if m.lhs == "gd"   then seen.gd      = true end
    end
    assert.is_true(seen["<CR>"])
    assert.is_true(seen.gd)
  end)

  it("Console submit and prompt backspace install as insert-mode bindings by default", function()
    local _   = fresh_view("console")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "console")
    local insert_maps = vim.api.nvim_buf_get_keymap(buf, "i")
    local has_cr = false
    local has_bs = false
    for _, m in ipairs(insert_maps) do
      if m.lhs == "<CR>" then has_cr = true end
      if m.lhs == "<BS>" then
        has_bs = true
        assert.equals(1, m.expr)
      end
    end
    assert.is_true(has_cr, "expected insert-mode <CR> mapping for Console submit")
    assert.is_true(has_bs, "expected insert-mode <BS> mapping for Console prompt backspace")
  end)

  it("L triggers panel.cycle_view next; H triggers panel.cycle_view prev", function()
    local _ = fresh_view("variables")
    local buf = new_scratch_buf()

    local panel = require("nvim-dapper.panel.main")
    local cycles = {}
    local orig_cycle = panel.cycle_view
    panel.cycle_view = function(dir) cycles[#cycles + 1] = dir end  -- luacheck: ignore

    keymaps.apply_view_keymaps(buf, "variables")

    local function find_rhs(lhs)
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
        if m.lhs == lhs and m.callback then return m.callback end
      end
    end

    local rhs_l = find_rhs("L")
    local rhs_h = find_rhs("H")
    assert.is_function(rhs_l, "L should be installed")
    assert.is_function(rhs_h, "H should be installed")

    rhs_l()
    assert.equal("next", cycles[1])
    rhs_h()
    assert.equal("prev", cycles[2])

    panel.cycle_view = orig_cycle  -- luacheck: ignore
  end)

  it("3.6 apply_view_keymaps raises for legacy view id 'repl' naming console", function()
    local _ = fresh_view("console")
    local buf = new_scratch_buf()
    local ok, err = pcall(keymaps.apply_view_keymaps, buf, "repl")
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("repl"))
    assert.is_truthy(tostring(err):find("console"))
  end)

  it("3.6 apply_view_keymaps raises for legacy view id 'output' naming console", function()
    local _ = fresh_view("console")
    local buf = new_scratch_buf()
    local ok, err = pcall(keymaps.apply_view_keymaps, buf, "output")
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("output"))
    assert.is_truthy(tostring(err):find("console"))
  end)

  it("3.7 apply_view_keymaps raises for legacy action 'clear-output' naming clear-console", function()
    local _ = fresh_view("console")
    local buf = new_scratch_buf()
    local ok, err = pcall(keymaps.apply_view_keymaps, buf, "console", { ["clear-output"] = "<C-l>" })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("clear%-output"))
    assert.is_truthy(tostring(err):find("clear%-console"))
  end)

  it("3.7 apply_view_keymaps raises for legacy action 'clear-transcript' naming clear-console", function()
    local _ = fresh_view("console")
    local buf = new_scratch_buf()
    local ok, err = pcall(keymaps.apply_view_keymaps, buf, "console", { ["clear-transcript"] = "<C-l>" })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("clear%-transcript"))
    assert.is_truthy(tostring(err):find("clear%-console"))
  end)

  it("3.X dropped Ctrl-bindings can be restored via overrides", function()
    -- Console view: restore <C-l> clear-console (normal mode) and the
    -- insert-mode recall bindings.
    local _   = fresh_view("console")
    local buf = new_scratch_buf()
    keymaps.apply_view_keymaps(buf, "console", {
      ["clear-console"]   = "<C-l>",
      ["recall-previous"] = { mode = "i", lhs = "<C-p>" },
      ["recall-next"]     = { mode = "i", lhs = "<C-n>" },
    })
    local function has_lhs(maps, lhs)
      for _, m in ipairs(maps) do
        if m.lhs == lhs then return true end
      end
      return false
    end
    local n_maps = vim.api.nvim_buf_get_keymap(buf, "n")
    local i_maps = vim.api.nvim_buf_get_keymap(buf, "i")
    assert.is_true(has_lhs(n_maps, "<C-L>") or has_lhs(n_maps, "<C-l>"),
      "expected <C-l> normal-mode mapping after override")
    assert.is_true(has_lhs(i_maps, "<C-P>") or has_lhs(i_maps, "<C-p>"),
      "expected <C-p> insert-mode mapping after override")
    assert.is_true(has_lhs(i_maps, "<C-N>") or has_lhs(i_maps, "<C-n>"),
      "expected <C-n> insert-mode mapping after override")

    -- Stack view: restore the { <CR>, <C-]> } pair for jump-to-frame.
    local _2   = fresh_view("stack")
    local sbuf = new_scratch_buf()
    keymaps.apply_view_keymaps(sbuf, "stack", {
      ["jump-to-frame"] = { "<CR>", "<C-]>" },
    })
    local s_maps = vim.api.nvim_buf_get_keymap(sbuf, "n")
    assert.is_true(has_lhs(s_maps, "<CR>"),
      "expected <CR> mapping on stack after override")
    assert.is_true(has_lhs(s_maps, "<C-]>"),
      "expected <C-]> mapping on stack after override")
  end)

  it("stack <CR> wrapper falls through to jump-to-source on sentinel", function()
    local view = fresh_view("stack")
    local buf  = new_scratch_buf()

    -- Stub dispatch to return the sentinel from jump-to-frame and observe
    -- the subsequent jump-to-source call.
    local calls = {}
    view.dispatch = function(action, _ctx)  -- luacheck: ignore
      calls[#calls + 1] = action
      if action == "jump-to-frame" then return "not-on-frame-row" end
    end

    keymaps.apply_view_keymaps(buf, "stack")
    local rhs
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      if m.lhs == "<CR>" and m.callback then rhs = m.callback end
    end
    assert.is_function(rhs)
    rhs()
    assert.equal("jump-to-frame",  calls[1])
    assert.equal("jump-to-source", calls[2])
  end)
end)
