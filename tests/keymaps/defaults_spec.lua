-- Section 2 tests for nvim-dapper.keymaps.views — the per-view default
-- keymap tables and the namespace-safety policy assertion.

describe("nvim-dapper.keymaps.views", function()
  local views_defaults

  before_each(function()
    package.loaded["nvim-dapper.keymaps.views"] = nil
    views_defaults = require("nvim-dapper.keymaps.views")
  end)

  it("2.3a defines entries for every Phase-1 view id", function()
    for _, id in ipairs({ "variables", "stack", "breakpoints", "watches", "console" }) do
      assert.is_not_nil(views_defaults.defaults[id], "missing view: " .. id)
    end
  end)

  it("2.3b _assert_namespace_safe passes for the shipped defaults", function()
    assert.has_no.errors(function() views_defaults._assert_namespace_safe() end)
  end)

  it("2.3b raises if a default uses the <leader>d namespace", function()
    -- Tampering directly with the live tables is fine for this test because
    -- we reload the module in before_each.
    views_defaults.defaults.variables["explode"] = "<leader>dX"
    assert.has_error(function() views_defaults._assert_namespace_safe() end,
      nil, "expected <leader>d violation")
  end)

  it("2.3d cycle-view-next bound to L and cycle-view-prev bound to H in every view", function()
    for _, id in ipairs({ "variables", "stack", "breakpoints", "watches", "console" }) do
      local tbl = views_defaults.defaults[id]
      assert.equals("L", tbl["cycle-view-next"],
        id .. ": cycle-view-next should default to L")
      assert.equals("H", tbl["cycle-view-prev"],
        id .. ": cycle-view-prev should default to H")
    end
  end)

  it("2.3b raises if a default uses a function key", function()
    views_defaults.defaults.variables["explode"] = "<F5>"
    assert.has_error(function() views_defaults._assert_namespace_safe() end)
    views_defaults.defaults.variables["explode"] = "<S-F11>"
    assert.has_error(function() views_defaults._assert_namespace_safe() end)
  end)

  -- 2.3c — every action a view registers either appears in its defaults or
  -- is on a hard-coded "not bound by default" allowlist.
  it("2.3c covers every registered action OR is on the not-bound allowlist", function()
    -- Eagerly load each view (registers actions onto its action module).
    for _, id in ipairs({ "variables", "stack", "breakpoints", "watches", "console" }) do
      -- Fresh-load each view so its registration runs once.
      package.loaded["nvim-dapper.views." .. id] = nil
    end
    -- Calling setup() registers actions and may try to touch panel state;
    -- the action modules themselves are require-only and side-effect free.
    -- We require the view's actions module directly where it exists and
    -- otherwise require the view init (which registers via local closure).
    local function actions_module_for(id)
      local actions_path = "nvim-dapper.views." .. id .. ".actions"
      local ok, mod = pcall(require, actions_path)
      if ok then return mod end
      return nil
    end

    -- Hard-coded allowlist: actions intentionally not bound by default.
    local not_bound = {
      { "console", "clear-console" },
      { "console", "recall-previous" },
      { "console", "recall-next" },
    }

    -- Build a {view, action} -> true set from the allowlist.
    local allow = {}
    for _, e in ipairs(not_bound) do allow[e[1] .. "::" .. e[2]] = true end

    -- Some views (variables, watches, stack, breakpoints, output) keep their
    -- action registry inside the init module's local scope; the only
    -- guaranteed cross-view inspection point is the action module where it
    -- exists (watches has one). For the test to be meaningful without
    -- coupling to view internals, we drive each view's `setup` and read
    -- `view.list_actions()`.
    for _, id in ipairs({ "variables", "stack", "breakpoints", "watches", "console" }) do
      local view_path = "nvim-dapper.views." .. id
      package.loaded[view_path] = nil
      -- Reset the panel module to avoid duplicate-view-id registration errors
      -- between iterations.
      package.loaded["nvim-dapper.panel.main"] = nil
      local panel = require("nvim-dapper.panel.main")
      panel.setup({})
      local view = require(view_path)
      view.setup({})

      local registered = view.list_actions()
      local defaults_for_view = views_defaults.defaults[id]
      for _, action in ipairs(registered) do
        if defaults_for_view[action] == nil and not allow[id .. "::" .. action] then
          assert.is_truthy(false, string.format(
            "view %q registers action %q but it is not in the defaults and not on the not-bound allowlist",
            id, action
          ))
        end
      end
    end
  end)

  it("2.3e defaults never bind a Control-key combination", function()
    local merge = require("nvim-dapper.keymaps.merge")
    for _, id in ipairs({ "variables", "stack", "breakpoints", "watches", "console" }) do
      local resolved = merge.resolve(views_defaults.defaults[id], {})
      for action, records in pairs(resolved) do
        if records ~= nil then
          for _, rec in ipairs(records) do
            assert.is_nil(rec.lhs:match("^<[Cc]%-.+>$"),
              string.format("view %q action %q default lhs %q must not be a Ctrl-key",
                id, action, rec.lhs))
          end
        end
      end
    end
  end)
end)
