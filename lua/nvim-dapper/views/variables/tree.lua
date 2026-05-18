--- Tree data model + renderer for the variables view.
---
--- Sections 9 (rendering), 10 (expansion-state preservation) and 7/8 (lazy
--- variables, paging) live here. The current implementation only carries
--- enough surface to support the section-4 lifecycle tests:
---   - an empty-state renderer (no-session / session-pending / no-data)
---   - a "scopes loading" placeholder
--- The full tree data model and incremental renderer are not yet implemented;
--- the rest of this module raises a clear "not yet implemented" error.

local conventions = require("nvim-dapper.views.variables.conventions")

local api = vim.api

local M = {}

---Replace buffer contents with a single line in the meta highlight group.
---Used by the three empty states and the loading placeholder.
---@param buf integer
---@param ns dapper.Namespace
---@param line string
local function set_single_line(buf, ns, line)
  if not api.nvim_buf_is_valid(buf) then return end
  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  -- Track the buffer through the pool so cross-concern cleanup stays consistent.
  -- (The view always uses pool.set_extmark for new marks, but the clear above is direct
  -- because the pool exposes no per-buffer clear by namespace handle.)
  api.nvim_buf_set_extmark(buf, ns.id, 0, 0, {
    end_col = #line,
    hl_group = conventions.empty_states.highlight_group,
  })
  vim.bo[buf].modifiable = was_modifiable
end

---@param buf integer
---@param ns dapper.Namespace
---@param state "no-session"|"session-pending"|"no-data"
function M.render_empty_state(buf, ns, state)
  local text = conventions.empty_states[state]
  if not text then
    error(string.format(
      "[nvim-dapper.views.variables.tree] render_empty_state: unknown state %q", tostring(state)
    ), 2)
  end
  set_single_line(buf, ns, text)
end

---@param buf integer
---@param ns dapper.Namespace
function M.render_loading_scopes(buf, ns)
  local fmt = conventions.loading.format
  set_single_line(buf, ns, string.format(fmt, "scopes"))
end

---Section 9 entry point — render the full tree. Not implemented in this scaffold.
function M.render_tree(_buf, _ns, _state)
  error("[nvim-dapper.views.variables.tree] render_tree: not yet implemented (section 9)", 2)
end

return M
