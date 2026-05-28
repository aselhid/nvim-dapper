-- Regression tests for Dapper-managed stopped-frame source targeting.

local H = require("tests.session.mock_adapter")

local function tmp_source()
  local p = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "one", "two", "three" }, p)
  return p
end

local function make_dapper_window(filetype)
  vim.cmd("new")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = filetype
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { filetype })
  vim.api.nvim_win_set_buf(win, buf)
  return win, buf
end

local function source_buffer(path)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  return buf
end

local function window_count()
  return #vim.api.nvim_tabpage_list_wins(0)
end

local function reset_layout()
  vim.cmd("silent! tabonly")
  vim.cmd("silent! only")
  vim.cmd("enew")
end

describe("stopped-frame source targeting", function()
  local targeting

  before_each(function()
    H.reset()
    H.setup()
    package.loaded["nvim-dapper.stopped_source_targeting"] = nil
    package.loaded["nvim-dapper"] = nil
    reset_layout()
    targeting = require("nvim-dapper.stopped_source_targeting")
    targeting._reset()
  end)

  after_each(function()
    pcall(function() targeting._reset() end)
    pcall(H.teardown)
  end)

  it("rejects dapper-* buffers as stopped-frame targets", function()
    local panel_win = make_dapper_window("dapper-stack")

    assert.is_false(targeting.is_eligible_source_window(panel_win))
  end)

  it("prefers the last focused eligible source window when current window is a Dapper panel", function()
    targeting.setup({ enabled = true })

    local path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local source_win = vim.api.nvim_get_current_win()
    local buf = source_buffer(path)

    local panel_win, panel_buf = make_dapper_window("dapper-variables")
    vim.api.nvim_set_current_win(panel_win)

    targeting.switchbuf(buf, 2, 1)

    assert.equals(panel_buf, vim.api.nvim_win_get_buf(panel_win))
    assert.equals(source_win, vim.api.nvim_get_current_win())
    assert.equals(buf, vim.api.nvim_win_get_buf(source_win))
    assert.equals(2, vim.api.nvim_win_get_cursor(source_win)[1])
  end)

  it("falls back to another current-tab source window when the stored candidate is closed", function()
    targeting.setup({ enabled = true })

    local target_path = tmp_source()
    local candidate_path = tmp_source()
    local fallback_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(candidate_path))
    local candidate_win = vim.api.nvim_get_current_win()
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()
    local target_buf = source_buffer(target_path)

    vim.api.nvim_set_current_win(candidate_win)
    local panel_win, panel_buf = make_dapper_window("dapper-breakpoints")
    vim.api.nvim_set_current_win(panel_win)
    vim.api.nvim_win_close(candidate_win, true)

    targeting.switchbuf(target_buf, 3, 1)

    assert.equals(panel_buf, vim.api.nvim_win_get_buf(panel_win))
    assert.equals(fallback_win, vim.api.nvim_get_current_win())
    assert.equals(target_buf, vim.api.nvim_win_get_buf(fallback_win))
  end)

  it("opens a new non-Dapper source split when only Dapper panel windows are present", function()
    targeting.setup({ enabled = true })

    local path = tmp_source()
    local buf = source_buffer(path)
    local panel_win, panel_buf = make_dapper_window("dapper-console")
    local other_win, other_buf = make_dapper_window("dapper-watches")
    vim.api.nvim_set_current_win(panel_win)

    targeting.switchbuf(buf, 2, 1)

    local target_win = vim.api.nvim_get_current_win()
    assert.are_not.equals(panel_win, target_win)
    assert.are_not.equals(other_win, target_win)
    assert.equals(panel_buf, vim.api.nvim_win_get_buf(panel_win))
    assert.equals(other_buf, vim.api.nvim_win_get_buf(other_win))
    assert.equals(buf, vim.api.nvim_win_get_buf(target_win))
    assert.is_true(targeting.is_eligible_source_window(target_win))
  end)

  it("reuses an existing source window for an unopened stopped source buffer", function()
    targeting.setup({ enabled = true })

    local existing_path = tmp_source()
    local target_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(existing_path))
    local source_win = vim.api.nvim_get_current_win()
    local target_buf = source_buffer(target_path)

    local panel_win, panel_buf = make_dapper_window("dapper-stack")
    local before_count = window_count()
    vim.api.nvim_set_current_win(panel_win)

    targeting.switchbuf(target_buf, 2, 1)

    assert.equals(before_count, window_count())
    assert.equals(panel_buf, vim.api.nvim_win_get_buf(panel_win))
    assert.equals(source_win, vim.api.nvim_get_current_win())
    assert.equals(target_buf, vim.api.nvim_win_get_buf(source_win))
  end)

  it("reuses the current source window when stopped-frame jump starts there", function()
    targeting.setup({ enabled = true })

    local existing_path = tmp_source()
    local target_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(existing_path))
    local source_win = vim.api.nvim_get_current_win()
    local target_buf = source_buffer(target_path)
    local before_count = window_count()

    targeting.switchbuf(target_buf, 2, 1)

    assert.equals(before_count, window_count())
    assert.equals(source_win, vim.api.nvim_get_current_win())
    assert.equals(target_buf, vim.api.nvim_win_get_buf(source_win))
  end)

  it("reuses the same source window across repeated unopened stopped source jumps", function()
    targeting.setup({ enabled = true })

    local existing_path = tmp_source()
    local first_path = tmp_source()
    local second_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(existing_path))
    local source_win = vim.api.nvim_get_current_win()
    local first_buf = source_buffer(first_path)
    local second_buf = source_buffer(second_path)

    local panel_win, panel_buf = make_dapper_window("dapper-watches")
    local before_count = window_count()
    vim.api.nvim_set_current_win(panel_win)

    targeting.switchbuf(first_buf, 2, 1)
    vim.api.nvim_set_current_win(panel_win)
    targeting.switchbuf(second_buf, 3, 1)

    assert.equals(before_count, window_count())
    assert.equals(panel_buf, vim.api.nvim_win_get_buf(panel_win))
    assert.equals(second_buf, vim.api.nvim_win_get_buf(source_win))
    assert.equals(source_win, vim.api.nvim_get_current_win())
    assert.equals(3, vim.api.nvim_win_get_cursor(source_win)[1])
  end)

  it("keeps every current Dapper view buffer intact during a simulated nvim-dap stopped-frame jump", function()
    targeting.setup({ enabled = true })

    local path = tmp_source()
    local buf = source_buffer(path)
    local dapper = {}
    local win, original_buf
    win, original_buf = make_dapper_window("dapper-stack")
    dapper[#dapper + 1] = { win, original_buf }
    win, original_buf = make_dapper_window("dapper-variables")
    dapper[#dapper + 1] = { win, original_buf }
    win, original_buf = make_dapper_window("dapper-watches")
    dapper[#dapper + 1] = { win, original_buf }
    win, original_buf = make_dapper_window("dapper-breakpoints")
    dapper[#dapper + 1] = { win, original_buf }
    win, original_buf = make_dapper_window("dapper-console")
    dapper[#dapper + 1] = { win, original_buf }
    local focused_panel = dapper[#dapper][1]
    vim.api.nvim_set_current_win(focused_panel)

    targeting.switchbuf(buf, 2, 1)

    for _, pair in ipairs(dapper) do
      local win, original_buf = pair[1], pair[2]
      assert.equals(original_buf, vim.api.nvim_win_get_buf(win))
    end
    assert.equals(buf, vim.api.nvim_get_current_buf())
  end)

  it("default top-level setup preserves a pre-existing nvim-dap fallback switchbuf", function()
    local existing = function() end
    package.loaded["dap"].defaults = { fallback = { switchbuf = existing } }

    require("nvim-dapper").setup({})

    assert.equals(existing, package.loaded["dap"].defaults.fallback.switchbuf)
  end)

  it("default top-level setup preserves a pre-existing adapter-specific switchbuf", function()
    local existing = function() end
    package.loaded["dap"].defaults = {
      fallback = {},
      debugpy = { switchbuf = existing },
    }

    require("nvim-dapper").setup({})

    assert.equals(existing, package.loaded["dap"].defaults.debugpy.switchbuf)
  end)

  it("managed top-level setup installs Dapper's nvim-dap fallback switchbuf function", function()
    package.loaded["dap"].defaults = { fallback = { switchbuf = "uselast" } }

    require("nvim-dapper").setup({ stopped_frame_source_targeting = true })

    assert.is_function(package.loaded["dap"].defaults.fallback.switchbuf)
    assert.equals(
      targeting.switchbuf,
      package.loaded["dap"].defaults.fallback.switchbuf
    )
  end)

  it("managed setup installs and restores adapter-specific switchbuf scopes", function()
    local adapter_switchbuf = function() end
    package.loaded["dap"].defaults = {
      fallback = { switchbuf = "uselast" },
      debugpy = { switchbuf = adapter_switchbuf },
    }

    local dapper = require("nvim-dapper")
    dapper.setup({ stopped_frame_source_targeting = true })

    assert.equals(targeting.switchbuf, package.loaded["dap"].defaults.fallback.switchbuf)
    assert.equals(targeting.switchbuf, package.loaded["dap"].defaults.debugpy.switchbuf)

    dapper.setup({ stopped_frame_source_targeting = false })

    assert.equals("uselast", package.loaded["dap"].defaults.fallback.switchbuf)
    assert.equals(adapter_switchbuf, package.loaded["dap"].defaults.debugpy.switchbuf)
  end)

  it("disabling managed setup leaves user-mutated adapter scopes unchanged", function()
    local adapter_switchbuf = function() end
    local user_replacement = function() end
    package.loaded["dap"].defaults = {
      fallback = { switchbuf = "uselast" },
      debugpy = { switchbuf = adapter_switchbuf },
    }

    local dapper = require("nvim-dapper")
    dapper.setup({ stopped_frame_source_targeting = true })
    package.loaded["dap"].defaults.debugpy.switchbuf = user_replacement
    dapper.setup({ stopped_frame_source_targeting = false })

    assert.equals(user_replacement, package.loaded["dap"].defaults.debugpy.switchbuf)
    assert.equals("uselast", package.loaded["dap"].defaults.fallback.switchbuf)
  end)

  it("managed setup applies adapter-specific switchbuf for new session config types", function()
    local adapter_switchbuf = function() end
    package.loaded["dap"].defaults = { fallback = { switchbuf = "uselast" } }
    package.loaded["dap"].listeners.on_session = {}

    require("nvim-dapper").setup({ stopped_frame_source_targeting = true })
    package.loaded["dap"].defaults.debugpy = { switchbuf = adapter_switchbuf }
    for _, listener in pairs(package.loaded["dap"].listeners.on_session) do
      listener(nil, { config = { type = "debugpy" } })
    end

    assert.equals(targeting.switchbuf, package.loaded["dap"].defaults.debugpy.switchbuf)
  end)

  it("managed setup does not raise when nvim-dap is not loaded yet", function()
    local saved_searchers = package.searchers
    local saved_loaders = package.loaders
    package.loaded["dap"] = nil
    local failing_loaders = {
      function(name)
        return "\nno test loader for " .. tostring(name)
      end,
    }
    package.searchers = failing_loaders
    package.loaders = failing_loaders
    local ok, err = pcall(function()
      targeting.setup({ enabled = true })
    end)
    package.searchers = saved_searchers
    package.loaders = saved_loaders
    package.loaded["dap"] = nil

    assert.is_true(ok, tostring(err))
  end)

  it("managed setup before dap load installs when dap becomes requireable later", function()
    local saved_searchers = package.searchers
    local saved_loaders = package.loaders
    package.loaded["dap"] = nil
    local failing_loaders = {
      function(name)
        return "\nno test loader for " .. tostring(name)
      end,
    }
    package.searchers = failing_loaders
    package.loaders = failing_loaders

    targeting.setup({ enabled = true })

    package.searchers = saved_searchers
    package.loaders = saved_loaders
    package.loaded["dap"] = {
      defaults = { fallback = { switchbuf = "uselast" } },
      listeners = { on_session = {} },
    }
    vim.api.nvim_exec_autocmds("User", { pattern = "DapperDapAvailable" })

    assert.equals(targeting.switchbuf, package.loaded["dap"].defaults.fallback.switchbuf)
  end)

  it("disabling managed setup restores the prior nvim-dap fallback switchbuf", function()
    package.loaded["dap"].defaults = { fallback = { switchbuf = "uselast" } }
    local dapper = require("nvim-dapper")

    dapper.setup({ stopped_frame_source_targeting = true })
    dapper.setup({ stopped_frame_source_targeting = false })

    assert.equals("uselast", package.loaded["dap"].defaults.fallback.switchbuf)
  end)

  it("switchbuf callback does not propagate target-selection errors into nvim-dap", function()
    local orig_open_buffer = require("nvim-dapper.views.source_navigation").open_buffer
    require("nvim-dapper.views.source_navigation").open_buffer = function()
      error("simulated target failure")
    end
    local notified = nil
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      notified = { msg = msg, level = level }
    end

    local ok, err = pcall(function()
      targeting.switchbuf(999999, 1, 1)
    end)

    require("nvim-dapper.views.source_navigation").open_buffer = orig_open_buffer
    vim.notify = orig_notify

    assert.is_true(ok, tostring(err))
    assert.is_not_nil(notified)
    assert.equals(vim.log.levels.WARN, notified.level)
  end)

  it("switchbuf failure recovery still displays a valid requested buffer", function()
    targeting.setup({ enabled = true })
    local orig_open_buffer = require("nvim-dapper.views.source_navigation").open_buffer
    require("nvim-dapper.views.source_navigation").open_buffer = function()
      error("simulated target failure")
    end
    local notified = nil
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      notified = { msg = msg, level = level }
    end

    local helper_win, helper_buf = make_dapper_window("dapper-console")
    local repl_win, repl_buf = make_dapper_window("dap-repl")
    vim.bo[repl_buf].filetype = "dap-repl"
    local path = tmp_source()
    local buf = source_buffer(path)
    vim.api.nvim_set_current_win(helper_win)

    targeting.switchbuf(buf, 2, 1)

    require("nvim-dapper.views.source_navigation").open_buffer = orig_open_buffer
    vim.notify = orig_notify

    local target_win = vim.api.nvim_get_current_win()
    assert.is_not_nil(notified)
    assert.equals(vim.log.levels.WARN, notified.level)
    assert.are_not.equals(helper_win, target_win)
    assert.are_not.equals(repl_win, target_win)
    assert.equals(helper_buf, vim.api.nvim_win_get_buf(helper_win))
    assert.equals(repl_buf, vim.api.nvim_win_get_buf(repl_win))
    assert.equals(buf, vim.api.nvim_win_get_buf(target_win))
    assert.equals(2, vim.api.nvim_win_get_cursor(target_win)[1])
  end)
end)
