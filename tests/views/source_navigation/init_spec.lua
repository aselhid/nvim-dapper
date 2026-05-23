-- Tests for shared source-navigation target-window selection.

local H = require("tests.session.mock_adapter")

local function reload_panel()
  package.loaded["nvim-dapper.panel.main"] = nil
  package.loaded["nvim-dapper.panel.main.placement"] = nil
  package.loaded["nvim-dapper.panel.main.split_layout"] = nil
  return require("nvim-dapper.panel.main")
end

local function reload_navigation()
  package.loaded["nvim-dapper.views.source_navigation"] = nil
  return require("nvim-dapper.views.source_navigation")
end

local function make_spec(id)
  return {
    id = id,
    name = id,
    render = function() end,
  }
end

local function make_source_window()
  vim.cmd("topleft new")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = ""
  vim.bo[buf].filetype = ""
  return win
end

describe("views.source_navigation", function()
  local panel

  before_each(function()
    H.reset()
    H.setup()
    panel = reload_panel()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
  end)

  after_each(function()
    pcall(function() panel._reset() end)
    H.teardown()
  end)

  it("rejects every panel split during fallback target selection", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local hidden_panel_win = panel.split_win(2)
    local source_win = make_source_window()
    local hidden_panel_buf = vim.api.nvim_win_get_buf(hidden_panel_win)
    vim.bo[hidden_panel_buf].filetype = ""

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, hidden_panel_win, source_win }
    end
    local target = navigation.resolve_target_window(panel_win, nil)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(source_win, target)
    assert.equals(hidden_panel_buf, vim.api.nvim_win_get_buf(hidden_panel_win))
  end)

  it("rejects a stored panel split candidate that is not panel.get_win()", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local candidate = panel.split_win(2)
    local source_win = make_source_window()
    local candidate_buf = vim.api.nvim_win_get_buf(candidate)
    vim.bo[candidate_buf].filetype = ""

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, candidate, source_win }
    end
    local target = navigation.resolve_target_window(panel_win, candidate)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(source_win, target)
    assert.equals(candidate_buf, vim.api.nvim_win_get_buf(candidate))
  end)
end)
