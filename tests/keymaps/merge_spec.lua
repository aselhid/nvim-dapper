-- Section 1 tests for nvim-dapper.keymaps.merge — pure merge logic, runs
-- under plenary headless without any Neovim surface beyond the standard
-- Lua runtime.

describe("nvim-dapper.keymaps.merge", function()
  local merge

  before_each(function()
    package.loaded["nvim-dapper.keymaps.merge"] = nil
    merge = require("nvim-dapper.keymaps.merge")
  end)

  describe("resolve", function()
    it("1.2a empty overrides returns deep-copy of defaults", function()
      local defaults = {
        ["jump-to-source"] = { "<CR>", "o" },
        ["expand"]         = "l",
      }
      local resolved = merge.resolve(defaults, {})

      assert.equal(2, #resolved["jump-to-source"])
      assert.equal("<CR>", resolved["jump-to-source"][1].lhs)
      assert.equal("o",    resolved["jump-to-source"][2].lhs)
      assert.equal("n",    resolved["jump-to-source"][1].mode)

      assert.equal(1, #resolved["expand"])
      assert.equal("l", resolved["expand"][1].lhs)

      -- mutating resolved must not affect defaults
      resolved["jump-to-source"][1].lhs = "X"
      assert.equal("<CR>", defaults["jump-to-source"][1])
    end)

    it("1.2b string override replaces default key for one action", function()
      local defaults  = { ["jump-to-source"] = "<CR>", ["expand"] = "l" }
      local resolved  = merge.resolve(defaults, { ["jump-to-source"] = "gd" })
      assert.equal(1, #resolved["jump-to-source"])
      assert.equal("gd", resolved["jump-to-source"][1].lhs)
      assert.equal(1,    #resolved["expand"])
      assert.equal("l",  resolved["expand"][1].lhs)
    end)

    it("1.2c array override binds multiple keys", function()
      local defaults = { ["jump-to-source"] = "<CR>" }
      local resolved = merge.resolve(defaults,
        { ["jump-to-source"] = { "<CR>", "<2-LeftMouse>", "gd" } })
      assert.equal(3, #resolved["jump-to-source"])
      assert.equal("<CR>", resolved["jump-to-source"][1].lhs)
      assert.equal("<2-LeftMouse>", resolved["jump-to-source"][2].lhs)
      assert.equal("gd", resolved["jump-to-source"][3].lhs)
    end)

    it("1.2d false disables one action", function()
      local defaults = { ["expand"] = "l", ["collapse"] = "h" }
      local resolved = merge.resolve(defaults, { ["expand"] = false })
      assert.is_nil(resolved["expand"])
      assert.equal("h", resolved["collapse"][1].lhs)
    end)

    it("1.2e true is a no-op (default preserved)", function()
      local defaults = { ["expand"] = "l" }
      local resolved = merge.resolve(defaults, { ["expand"] = true })
      assert.equal(1, #resolved["expand"])
      assert.equal("l", resolved["expand"][1].lhs)
    end)

    it("1.2g merge does not mutate inputs", function()
      local defaults  = { ["expand"] = { "l", "<Tab>" } }
      local overrides = { ["expand"] = { "x" } }
      local d_before  = vim.inspect(defaults)
      local o_before  = vim.inspect(overrides)
      local _         = merge.resolve(defaults, overrides)
      assert.equal(d_before, vim.inspect(defaults))
      assert.equal(o_before, vim.inspect(overrides))
    end)

    it("accepts record-shape overrides with explicit mode", function()
      local defaults = { ["submit"] = "<CR>" }
      local resolved = merge.resolve(defaults,
        { ["submit"] = { mode = "i", lhs = "<C-j>" } })
      assert.equal("i", resolved["submit"][1].mode)
      assert.equal("<C-j>", resolved["submit"][1].lhs)
    end)

    it("accepts record-shape defaults (REPL insert-mode bindings)", function()
      local defaults = { ["submit"] = { mode = "i", lhs = "<CR>" } }
      local resolved = merge.resolve(defaults, {})
      assert.equal("i", resolved["submit"][1].mode)
      assert.equal("<CR>", resolved["submit"][1].lhs)
    end)

    it("accepts array-of-records defaults", function()
      local defaults = {
        ["recall"] = {
          { mode = "i", lhs = "<C-p>" },
          { mode = "i", lhs = "<Up>" },
        },
      }
      local resolved = merge.resolve(defaults, {})
      assert.equal(2, #resolved["recall"])
      assert.equal("<Up>", resolved["recall"][2].lhs)
    end)
  end)

  describe("validate_override_keys", function()
    it("1.2f unknown action name raises with name + valid list", function()
      local ok, err = pcall(function()
        merge.validate_override_keys(
          { ["expand-stack"] = "x" },
          { "expand", "collapse", "jump-to-source" },
          "stack view"
        )
      end)
      assert.is_false(ok)
      assert.is_truthy(tostring(err):find("expand-stack", 1, true), "should name offending action")
      assert.is_truthy(tostring(err):find("expand",      1, true), "should list valid names")
      assert.is_truthy(tostring(err):find("collapse",    1, true), "should list valid names")
      assert.is_truthy(tostring(err):find("stack view",  1, true), "should include layer label")
    end)

    it("returns silently for empty / nil / valid overrides", function()
      assert.has_no.errors(function()
        merge.validate_override_keys(nil, { "a" }, "x")
        merge.validate_override_keys({},  { "a" }, "x")
        merge.validate_override_keys({ a = "X" }, { "a" }, "x")
      end)
    end)
  end)

  describe("normalise_value", function()
    it("string -> single record with default mode", function()
      local r = merge.normalise_value("<CR>", "n")
      assert.equal(1,    #r)
      assert.equal("n",  r[1].mode)
      assert.equal("<CR>", r[1].lhs)
    end)

    it("string[] -> array of records, all default mode", function()
      local r = merge.normalise_value({ "a", "b", "c" }, "n")
      assert.equal(3, #r)
      assert.equal("c", r[3].lhs)
      assert.equal("n", r[3].mode)
    end)

    it("{ mode, lhs } record -> single record honouring mode", function()
      local r = merge.normalise_value({ mode = "i", lhs = "<CR>" }, "n")
      assert.equal(1, #r)
      assert.equal("i", r[1].mode)
    end)

    it("array of records -> normalised array", function()
      local r = merge.normalise_value({
        { mode = "i", lhs = "a" },
        { mode = "n", lhs = "b" },
      }, "n")
      assert.equal(2, #r)
      assert.equal("i", r[1].mode)
      assert.equal("n", r[2].mode)
    end)

    it("false -> nil", function()
      assert.is_nil(merge.normalise_value(false, "n"))
    end)

    it("unsupported shape raises", function()
      assert.has_error(function() merge.normalise_value(42, "n") end)
    end)
  end)
end)
