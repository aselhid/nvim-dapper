--- Tree data model + renderer for the watches view.
---
--- Renders one row per watch (`expr = <value>`) plus expanded child trees
--- using the variables-view conventions from
--- `nvim-dapper.views.conventions`. Section 9 fills in the full child-tree
--- recursion + load-more / lazy affordances; this module ships the §5/§6
--- needs (per-watch row rendering with type-aware highlighting + per-row
--- loading placeholder + per-row error row + greyed-overlay on continued).

local conventions = require("nvim-dapper.views.conventions")

local api = vim.api

local M = {}

local EM_DASH = "—"

---Replace buffer contents with a single line in the meta highlight group.
---@param buf integer
---@param ns dapper.Namespace
---@param line string
local function set_single_line(buf, ns, line)
  if not api.nvim_buf_is_valid(buf) then return end
  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  api.nvim_buf_set_extmark(buf, ns.id, 0, 0, {
    end_col  = #line,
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
      "[nvim-dapper.views.watches.tree] render_empty_state: unknown state %q", tostring(state)
    ), 2)
  end
  if state == "no-data" then
    text = text .. "  ·  use add-watch to add an expression"
  end
  set_single_line(buf, ns, text)
end

---Type-aware highlight for a DAP value. Mirrors variables-view tree.value_hl.
---@param v table
---@return string|nil
local function value_hl(v)
  local t = v.type and tostring(v.type):lower() or ""
  if t:find("string", 1, true) or t == "char" then return "DapperVariablesString" end
  if t == "bool" or t == "boolean" then return "DapperVariablesBoolean" end
  if t == "function" or t == "method" then return "DapperVariablesFunction" end
  if t == "nil" or t == "none" or t == "null" or t == "undefined" then
    return "DapperVariablesNullish"
  end
  if t == "object" or t == "table" or t == "dict" or t == "list"
     or t == "array" or t == "tuple" or t == "set" then
    return "DapperVariablesObject"
  end
  if t == "number" or t == "int" or t == "long" or t == "float"
     or t == "double" or t == "integer" then
    return "DapperVariablesNumber"
  end
  local val = tostring(v.value or v.result or "")
  if val == "true" or val == "false" then return "DapperVariablesBoolean" end
  if val == "nil" or val == "None" or val == "null" or val == "undefined" then
    return "DapperVariablesNullish"
  end
  if val:match("^%-?%d+$") or val:match("^%-?%d+%.%d+$") then
    return "DapperVariablesNumber"
  end
  if val:match("^['\"]") then return "DapperVariablesString" end
  return nil
end

---Render the watch list with em-dash value placeholders. Used when no
---session is active (and the list is non-empty), or when the user has
---configured `clear_on_terminate = true` and the session has terminated.
---@param buf integer
---@param ns dapper.Namespace
---@param watches string[]
function M.render_em_dash_values(buf, ns, watches)
  if not api.nvim_buf_is_valid(buf) then return end
  if not watches or #watches == 0 then
    return M.render_empty_state(buf, ns, "no-session")
  end
  local lines = {}
  for _, expr in ipairs(watches) do
    lines[#lines + 1] = string.format("%s = %s", expr, EM_DASH)
  end
  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  for i, expr in ipairs(watches) do
    api.nvim_buf_set_extmark(buf, ns.id, i - 1, 0, {
      end_col  = #expr,
      hl_group = "DapperVariablesName",
    })
    api.nvim_buf_set_extmark(buf, ns.id, i - 1, #expr + 3, {
      end_col  = #expr + 3 + #EM_DASH,
      hl_group = "DapperVariablesMeta",
    })
  end
  vim.bo[buf].modifiable = was_modifiable
end

---Render per-row loading placeholders for the supplied watches. Used at
---mount-while-running and as the §8 per-row placeholder before each
---`evaluate` response lands.
---@param buf integer
---@param ns dapper.Namespace
---@param watches string[]
function M.render_loading_placeholders(buf, ns, watches)
  if not api.nvim_buf_is_valid(buf) then return end
  if not watches or #watches == 0 then return end
  local lines = {}
  for i, expr in ipairs(watches) do
    lines[i] = string.format("%s = loading…", expr)
  end
  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  for i, expr in ipairs(watches) do
    api.nvim_buf_set_extmark(buf, ns.id, i - 1, 0, {
      end_col  = #expr,
      hl_group = "DapperVariablesName",
    })
    api.nvim_buf_set_extmark(buf, ns.id, i - 1, #expr + 3, {
      end_col  = #lines[i],
      hl_group = "DapperVariablesMeta",
    })
  end
  vim.bo[buf].modifiable = was_modifiable
end

---Full tree renderer. Renders one row per watch (with a per-row placeholder
---if evaluate is still pending), with type-aware value highlighting and an
---in-tree error row for failed evaluates. Expanded watch rows whose
---evaluate result has `variablesReference > 0` get an indented child tree
---built from `snapshot.variables_by_ref`.
---
---When `snapshot.greyed` is true (continued or session_terminated with
---`clear_on_terminate = false`), every visible row is overlaid with
---`DapperVariablesMeta` so the values fade.
---
---Returns a `paging_rows` map for the §6.2/§6.3 WoI recompute and a
---`row_nodes` map from 1-indexed line number to the node represented by
---the row, so the view's keymap dispatcher can resolve the cursor-row
---node for `expand` / `collapse` / `load-more` / `retry` / `jump-to-source`.
---@param buf integer
---@param ns dapper.Namespace
---@param snapshot table
---@return table<integer, { ref: integer, total: integer|nil }>, table<integer, table>
function M.render_tree(buf, ns, snapshot)
  if not api.nvim_buf_is_valid(buf) then return {}, {} end

  local watches = snapshot.watches or {}
  local rows    = snapshot.rows or {}
  local lines   = {}
  local extras  = {}
  local paging  = {}
  -- 1-indexed line → node represented by the row.
  local row_nodes = {}

  local indent_step = conventions.tree.indent_step
  local marker_open = conventions.tree.marker_expanded
  local marker_shut = conventions.tree.marker_collapsed

  local function push(line, marks, node, paging_info)
    lines[#lines + 1] = line
    extras[#extras + 1] = marks or {}
    if node ~= nil then row_nodes[#lines] = node end
    if paging_info then paging[#lines] = paging_info end
  end

  local LAZY_TEXT = "(lazy — expand to evaluate)"

  ---Render an indented child variable row. Handles the lazy-presentation
  ---path (`presentationHint.lazy == true`) per §7.2 — variables-view
  ---convention verbatim. The lazy row carries the `(lazy — expand to
  ---evaluate)` affordance, rendered with the meta highlight group; the
  ---variable's value is intentionally NOT rendered until the user expands.
  local function render_child(v, depth)
    local pad = string.rep(" ", indent_step * depth)
    local has_children = type(v.variablesReference) == "number" and v.variablesReference > 0
    local marker = ""
    if has_children then
      marker = (snapshot.expanded and snapshot.expanded[v.variablesReference])
        and (marker_open .. " ") or (marker_shut .. " ")
    end
    local name = v.name or "?"
    if v.presentationHint and v.presentationHint.lazy then
      local body = pad .. marker .. name .. " " .. LAZY_TEXT
      local lazy_start = #pad + #marker + #name + 1
      push(body, {
        { col = #pad + #marker, end_col = #pad + #marker + #name, hl_group = "DapperVariablesName" },
        { col = lazy_start, end_col = #body, hl_group = "DapperVariablesMeta" },
      }, v)
      -- Lazies are not auto-fetched; descent through them happens only
      -- when the user expands the lazy row (the expand handler issues
      -- the variables request for the lazy's reference).
      if has_children and snapshot.expanded and snapshot.expanded[v.variablesReference] then
        local children = snapshot.variables_by_ref[v.variablesReference] or {}
        for _, c in ipairs(children) do render_child(c, depth + 1) end
      end
      return
    end
    local val  = tostring(v.value or ""):gsub("\r", ""):gsub("\n", " ")
    local body = pad .. marker .. name .. " = " .. val
    local marks = {}
    local name_start = #pad + #marker
    marks[#marks + 1] = {
      col = name_start, end_col = name_start + #name,
      hl_group = "DapperVariablesName",
    }
    local hl = value_hl(v)
    if hl then
      local val_start = name_start + #name + 3
      marks[#marks + 1] = {
        col = val_start, end_col = val_start + #val, hl_group = hl,
      }
    end
    push(body, marks, v)
    if has_children and snapshot.expanded and snapshot.expanded[v.variablesReference] then
      local children = snapshot.variables_by_ref[v.variablesReference] or {}
      for _, c in ipairs(children) do render_child(c, depth + 1) end
      local meta = snapshot.children_meta and snapshot.children_meta[v.variablesReference]
      if meta and meta.has_more then
        local remaining = (meta.total or 0) - #children
        if remaining < 0 then remaining = 0 end
        local more_pad = string.rep(" ", indent_step * (depth + 1))
        local body2 = more_pad .. string.format("Load more (%d remaining)", remaining)
        push(body2, {
          { col = #more_pad, end_col = #body2, hl_group = "DapperVariablesMeta" },
        }, { variablesReference = v.variablesReference, total = meta.total },
           { ref = v.variablesReference, total = meta.total })
      end
    end
  end

  for i, expr in ipairs(watches) do
    local row = rows[i] or {}
    local body
    local marks = {}
    local name_start = 0
    if row.error then
      body = string.format("%s = %s", expr, tostring(row.error):gsub("\r", ""):gsub("\n", " "))
      marks[#marks + 1] = { col = 0, end_col = #expr, hl_group = "DapperVariablesName" }
      marks[#marks + 1] = { col = #expr + 3, end_col = #body, hl_group = "DapperVariablesError" }
    elseif row.result == nil then
      body = string.format("%s = loading…", expr)
      marks[#marks + 1] = { col = 0, end_col = #expr, hl_group = "DapperVariablesName" }
      marks[#marks + 1] = { col = #expr + 3, end_col = #body, hl_group = "DapperVariablesMeta" }
    else
      local r = row.result
      local has_children = type(r.variablesReference) == "number" and r.variablesReference > 0
      local marker = ""
      if has_children then
        marker = (snapshot.expanded and snapshot.expanded[r.variablesReference])
          and (marker_open .. " ") or (marker_shut .. " ")
      end
      local val = tostring(r.result or ""):gsub("\r", ""):gsub("\n", " ")
      body = marker .. expr .. " = " .. val
      name_start = #marker
      marks[#marks + 1] = {
        col = name_start, end_col = name_start + #expr,
        hl_group = "DapperVariablesName",
      }
      local hl = value_hl(r)
      if hl then
        local val_start = name_start + #expr + 3
        marks[#marks + 1] = {
          col = val_start, end_col = val_start + #val, hl_group = hl,
        }
      end
    end
    -- Top-level watch row: synthesize a node that carries both the
    -- expression/index (for §10 mutations) and the evaluate result's
    -- `variablesReference` (so `expand`/`collapse` work on the cursor row),
    -- plus the `__watch_row` flag so `jump-to-source` short-circuits with
    -- the "no source location" notify per spec §11.
    local watch_node = {
      __watch_row      = true,
      index            = i,
      expression       = expr,
      variablesReference = (row.result and row.result.variablesReference) or 0,
      result           = row.result,
    }
    push(body, marks, watch_node)
    -- Expanded child tree under this watch (only if the evaluate returned a
    -- variablesReference > 0 and the user has expanded the row).
    local r = row.result
    if r and type(r.variablesReference) == "number" and r.variablesReference > 0
       and snapshot.expanded and snapshot.expanded[r.variablesReference] then
      local children = snapshot.variables_by_ref[r.variablesReference] or {}
      for _, c in ipairs(children) do render_child(c, 1) end
      local meta = snapshot.children_meta and snapshot.children_meta[r.variablesReference]
      if meta and meta.has_more then
        local remaining = (meta.total or 0) - #children
        if remaining < 0 then remaining = 0 end
        local pad = string.rep(" ", indent_step)
        local body2 = pad .. string.format("Load more (%d remaining)", remaining)
        push(body2, {
          { col = #pad, end_col = #body2, hl_group = "DapperVariablesMeta" },
        }, { variablesReference = r.variablesReference, total = meta.total },
           { ref = r.variablesReference, total = meta.total })
      end
    end
  end

  if #lines == 0 then
    -- Empty list, but render state is "tree" — fall back to the no-data
    -- empty state so the buffer never shows zero lines.
    M.render_empty_state(buf, ns, "no-data")
    return paging, row_nodes
  end

  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  if snapshot.greyed then
    for i, line in ipairs(lines) do
      api.nvim_buf_set_extmark(buf, ns.id, i - 1, 0, {
        end_col  = #line,
        hl_group = "DapperVariablesMeta",
      })
    end
  else
    for i, marks in ipairs(extras) do
      for _, m in ipairs(marks) do
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, m.col, {
          end_col  = m.end_col,
          hl_group = m.hl_group,
        })
      end
    end
  end
  vim.bo[buf].modifiable = was_modifiable
  return paging, row_nodes
end

return M
