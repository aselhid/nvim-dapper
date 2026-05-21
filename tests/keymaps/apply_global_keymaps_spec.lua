-- Section 4 + 4.5 tests for the global keymap layer installer.

describe("nvim-dapper.keymaps apply_global_keymaps", function()
  local keymaps

  local function reset_module()
    package.loaded["nvim-dapper.keymaps"]            = nil
    package.loaded["nvim-dapper.keymaps.global"]     = nil
    package.loaded["nvim-dapper.keymaps._internal"]  = nil
    package.loaded["nvim-dapper.keymaps.views"]      = nil
    package.loaded["nvim-dapper.keymaps.merge"]      = nil
    -- Stub dap so the wrappers do not call into the real adapter API.
    package.loaded.dap = {
      continue          = function() end,
      step_over         = function() end,
      step_into         = function() end,
      step_out          = function() end,
      toggle_breakpoint = function() end,
      set_breakpoint    = function() end,
      clear_breakpoints = function() end,
      restart           = function() end,
      terminate         = function() end,
      run_to_cursor     = function() end,
      repl              = { execute = function() end },
    }
    keymaps = require("nvim-dapper.keymaps")
    keymaps._reset()
  end

  -- nvim_get_keymap returns the *translated* lhs (e.g. <leader> is replaced
  -- with the current mapleader). vim.fn.maparg honours leader/termcodes in
  -- the lookup string and returns the empty string when no mapping exists.
  local function find_in_get_keymap(mode, lhs)
    local arg = vim.fn.maparg(lhs, mode, false, true)
    if type(arg) == "table" and next(arg) ~= nil then return arg end
    return nil
  end

  before_each(reset_module)
  after_each(function()
    keymaps._reset()
    package.loaded.dap = nil
  end)

  it("4.5a enabled=false installs nothing", function()
    keymaps.apply_global_keymaps({ enabled = false })
    assert.is_nil(find_in_get_keymap("n", "<F5>"))
  end)

  it("4.5b enabled=true installs the full default set", function()
    keymaps.apply_global_keymaps({ enabled = true })
    for _, lhs in ipairs({
      "<F5>", "<F10>", "<F11>", "<S-F11>", "<F9>",
      "<leader>dB", "<leader>dL", "<leader>de",
      "<leader>dr", "<leader>dt", "<leader>dC", "<leader>du",
    }) do
      assert.is_not_nil(find_in_get_keymap("n", lhs), "missing default mapping: " .. lhs)
    end
    -- evaluate also installs an x-mode binding (visual).
    assert.is_not_nil(find_in_get_keymap("x", "<leader>de"))
  end)

  it("4.5c repeat call with identical opts is a no-op", function()
    keymaps.apply_global_keymaps({ enabled = true })
    local before = #vim.api.nvim_get_keymap("n")
    keymaps.apply_global_keymaps({ enabled = true })
    local after  = #vim.api.nvim_get_keymap("n")
    assert.equal(before, after)
  end)

  it("4.5d repeat with new overrides swaps the binding", function()
    keymaps.apply_global_keymaps({ enabled = true })
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"))
    keymaps.apply_global_keymaps({
      enabled = true,
      overrides = { continue = "<F8>" },
    })
    assert.is_nil(find_in_get_keymap("n", "<F5>"))
    assert.is_not_nil(find_in_get_keymap("n", "<F8>"))
  end)

  it("4.5e prefix=<leader>x rewrites all <leader>d* defaults", function()
    keymaps.apply_global_keymaps({ enabled = true, prefix = "<leader>x" })
    assert.is_not_nil(find_in_get_keymap("n", "<leader>xB"))
    assert.is_not_nil(find_in_get_keymap("n", "<leader>xL"))
    assert.is_not_nil(find_in_get_keymap("n", "<leader>xe"))
    assert.is_nil(find_in_get_keymap("n", "<leader>dB"))
  end)

  it("4.5f prefix does not affect function keys or literal override keys", function()
    -- prefix-only: function-key defaults are not rewritten.
    keymaps.apply_global_keymaps({ enabled = true, prefix = "<leader>x" })
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"),  "F5 unchanged by prefix")
    assert.is_not_nil(find_in_get_keymap("n", "<F10>"), "F10 unchanged by prefix")
    keymaps._reset()

    -- prefix + literal override: the literal is taken verbatim, not
    -- combined with the prefix.
    keymaps.apply_global_keymaps({
      enabled  = true,
      prefix   = "<leader>x",
      overrides = { restart = "<leader>dR" },  -- literal, NOT <leader>x
    })
    assert.is_not_nil(find_in_get_keymap("n", "<leader>dR"),
      "literal override kept verbatim (not rewritten with prefix)")
    -- The default `<leader>dr` was replaced by the literal override, so
    -- it should NOT remain — but the prefix-rewritten form
    -- `<leader>xr` should also NOT exist (since the override replaces).
    assert.is_nil(find_in_get_keymap("n", "<leader>xr"),
      "override replaces default, no prefix-rewritten ghost")
  end)

  it("4.5g unknown override raises with clear message", function()
    assert.has_error(function()
      keymaps.apply_global_keymaps({
        enabled = true,
        overrides = { yeet = "<F5>" },
      })
    end)
  end)

  it("4.5h _reset removes all installed maps and resets state", function()
    keymaps.apply_global_keymaps({ enabled = true })
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"))
    keymaps._reset()
    assert.is_nil(find_in_get_keymap("n", "<F5>"))
    -- After reset, re-enabling should install everything afresh.
    keymaps.apply_global_keymaps({ enabled = true })
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"))
  end)

  it("disabling a single operation with overrides = { op = false }", function()
    keymaps.apply_global_keymaps({
      enabled = true,
      overrides = { terminate = false },
    })
    assert.is_nil(find_in_get_keymap("n", "<leader>dt"))
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"))
  end)

  it("calling with enabled=false after enabled=true removes prior maps", function()
    keymaps.apply_global_keymaps({ enabled = true })
    assert.is_not_nil(find_in_get_keymap("n", "<F5>"))
    keymaps.apply_global_keymaps({ enabled = false })
    assert.is_nil(find_in_get_keymap("n", "<F5>"))
  end)
end)
