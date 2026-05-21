-- Section 5.6 tests for the actions() facade.

describe("nvim-dapper.keymaps.actions facade", function()
  local keymaps

  local function fresh_with_dap_stub(spies)
    spies = spies or {}
    package.loaded["nvim-dapper.keymaps"]            = nil
    package.loaded["nvim-dapper.keymaps.global"]     = nil
    package.loaded["nvim-dapper.keymaps._internal"]  = nil
    package.loaded["nvim-dapper.keymaps.views"]      = nil
    package.loaded["nvim-dapper.keymaps.merge"]      = nil
    package.loaded.dap = {
      continue          = spies.continue          or function() end,
      step_over         = spies.step_over         or function() end,
      step_into         = spies.step_into         or function() end,
      step_out          = spies.step_out          or function() end,
      toggle_breakpoint = spies.toggle_breakpoint or function() end,
      set_breakpoint    = spies.set_breakpoint    or function() end,
      clear_breakpoints = spies.clear_breakpoints or function() end,
      restart           = spies.restart           or function() end,
      terminate         = spies.terminate         or function() end,
      run_to_cursor     = spies.run_to_cursor     or function() end,
      repl              = { execute = spies.repl_execute or function() end },
    }
    keymaps = require("nvim-dapper.keymaps")
    return keymaps
  end

  it("5.6a actions() returns a frozen table (mutation raises)", function()
    fresh_with_dap_stub()
    local actions = keymaps.actions()
    assert.has_error(function() actions.continue = nil end)
    assert.is_function(actions.continue, "frozen table still readable")
  end)

  it("5.6b every named op calls its expected dap function", function()
    local seen = {}
    local function spy(name) return function(...) seen[name] = { ... } end end
    fresh_with_dap_stub({
      continue          = spy("continue"),
      step_over         = spy("step_over"),
      step_into         = spy("step_into"),
      step_out          = spy("step_out"),
      toggle_breakpoint = spy("toggle_breakpoint"),
      clear_breakpoints = spy("clear_breakpoints"),
      restart           = spy("restart"),
      terminate         = spy("terminate"),
      run_to_cursor     = spy("run_to_cursor"),
    })
    local a = keymaps.actions()
    a.continue();          assert.is_not_nil(seen.continue)
    a.step_over();         assert.is_not_nil(seen.step_over)
    a.step_into();         assert.is_not_nil(seen.step_into)
    a.step_out();          assert.is_not_nil(seen.step_out)
    a.toggle_breakpoint(); assert.is_not_nil(seen.toggle_breakpoint)
    a.clear_breakpoint();  assert.is_not_nil(seen.clear_breakpoints)
    a.restart();           assert.is_not_nil(seen.restart)
    a.terminate();         assert.is_not_nil(seen.terminate)
    a.run_to_cursor();     assert.is_not_nil(seen.run_to_cursor)
  end)

  it("5.6c evaluate(nil) in normal mode picks up <cword>", function()
    local executed
    fresh_with_dap_stub({
      repl_execute = function(expr) executed = expr end,
    })
    -- Create a buffer with a word the cursor will sit on.
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "foobar.baz" })
    local prev_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })

    local actions = keymaps.actions()
    actions.evaluate(nil)

    vim.api.nvim_set_current_buf(prev_buf)
    assert.is_truthy(executed, "evaluate should hand expression to dap.repl.execute")
    assert.is_truthy(tostring(executed):find("foobar", 1, true))
  end)

  it("5.6d evaluate(expr) passes literal expression through", function()
    local executed
    fresh_with_dap_stub({ repl_execute = function(expr) executed = expr end })
    keymaps.actions().evaluate("process.env.NODE_ENV")
    assert.equal("process.env.NODE_ENV", executed)
  end)

  it("5.6e set_conditional_breakpoint waits for a non-empty condition", function()
    local set_args
    fresh_with_dap_stub({ set_breakpoint = function(...) set_args = { ... } end })
    -- Stub vim.ui.input to capture the prompt + invoke the callback with
    -- different values.
    local orig_input = vim.ui.input
    local cb_holder
    vim.ui.input = function(opts, cb)  -- luacheck: ignore
      cb_holder = cb
      assert.is_truthy(opts.prompt and opts.prompt:lower():find("condition", 1, true))
    end

    keymaps.actions().set_conditional_breakpoint()
    -- User cancels (nil) — set_breakpoint must not fire.
    cb_holder(nil)
    assert.is_nil(set_args)
    -- User enters empty string — still no fire.
    keymaps.actions().set_conditional_breakpoint()
    cb_holder("")
    assert.is_nil(set_args)
    -- User enters a real condition — set_breakpoint fires with it.
    keymaps.actions().set_conditional_breakpoint()
    cb_holder("x > 0")
    assert.is_table(set_args)
    assert.equal("x > 0", set_args[1])

    vim.ui.input = orig_input  -- luacheck: ignore
  end)

  it("5.6f toggle_panel calls the panel's public toggle", function()
    fresh_with_dap_stub()
    -- Stub the panel module.
    package.loaded["nvim-dapper.panel.main"] = nil
    local toggled = false
    package.loaded["nvim-dapper.panel.main"] = {
      toggle      = function() toggled = true end,
      is_open     = function() return false end,
      open        = function() end,
      show_view   = function() end,
      list_views  = function() return {} end,
    }
    -- Re-require keymaps so it picks up the stubbed panel.
    package.loaded["nvim-dapper.keymaps"]        = nil
    package.loaded["nvim-dapper.keymaps.global"] = nil
    keymaps = require("nvim-dapper.keymaps")
    keymaps.actions().toggle_panel()
    assert.is_true(toggled)
  end)

  it("5.6g focus_view opens panel when closed then focuses; unknown id raises", function()
    fresh_with_dap_stub()
    local opened_with, shown_with
    local is_open_now = false
    package.loaded["nvim-dapper.panel.main"] = {
      is_open    = function() return is_open_now end,
      open       = function(id) opened_with = id; is_open_now = true end,
      show_view  = function(id) shown_with = id end,
      toggle     = function() end,
      list_views = function() return { "variables", "watches" } end,
    }
    package.loaded["nvim-dapper.keymaps"]        = nil
    package.loaded["nvim-dapper.keymaps.global"] = nil
    keymaps = require("nvim-dapper.keymaps")

    keymaps.actions().focus_view("watches")
    assert.equal("watches", opened_with)

    -- second call now that the panel is "open" — should show_view, not open.
    keymaps.actions().focus_view("variables")
    assert.equal("variables", shown_with)

    -- Unknown id raises with a message naming the bad id.
    local ok, err = pcall(function() keymaps.actions().focus_view("nope") end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("nope", 1, true))
  end)
end)
