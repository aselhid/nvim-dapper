--- Tree data model + renderer for the variables view.
---
--- Sections 9 (rendering), 10 (expansion-state preservation) and 7/8 (lazy
--- variables, paging) live here. The current implementation only carries
--- enough surface to support the section-4 lifecycle tests:
---   - an empty-state renderer (no-session / session-pending / no-data)
---   - a "scopes loading" placeholder
--- The full tree data model and incremental renderer are not yet implemented;
--- the rest of this module raises a clear "not yet implemented" error.

local conventions = require("nvim-dapper.views.conventions")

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

---Provisional tree renderer used by section 5 — emits one line per scope and
---one indented line per fetched variable. Section 9 replaces this with the
---real indent-extmark + type-colour renderer; the surface
---(`render_tree(buf, ns, snapshot)`) stays the same.
---
---When `snapshot.greyed` is true (continued event with a populated tree),
---every visible row is tagged with `DapperVariablesMeta` so the tree
---visibly fades out without re-issuing requests.
---
---Returns a `paging_rows` map from 1-indexed line number to
---`{ ref, total }` for every "Load more" affordance the renderer emitted,
---and a `row_nodes` map from 1-indexed line number to the node the row
---represents (a scope, a variable, or a `{ variablesReference, total }`
---synthetic node for paging affordances). The view module stores
---`row_nodes` so the keymap-driven action dispatcher can resolve the node
---under the cursor (named-action surface §3.4 expects `node` to be filled
---in for `expand` / `collapse` / `load-more` / `retry` / `jump-to-source`).
---@param buf integer
---@param ns dapper.Namespace
---@param snapshot { scopes: table[]|nil, variables_by_ref: table<integer, table[]>, greyed: boolean }
---@return table<integer, { ref: integer, total: integer|nil }>, table<integer, table>
function M.render_tree(buf, ns, snapshot)
  if not api.nvim_buf_is_valid(buf) then return {}, {} end

  local marker_open  = conventions.tree.marker_expanded
  local marker_shut  = conventions.tree.marker_collapsed
  local indent_step  = conventions.tree.indent_step
  local indent1      = string.rep(" ", indent_step)
  local indent2      = string.rep(" ", indent_step * 2)

  -- Build a parallel `extras` list so the renderer can decorate specific
  -- lines (e.g. the lazy affordance, the "Load more (N remaining)" row)
  -- with extmarks after the buffer write. Each `extras[i]` is a list of
  -- { col, end_col, hl_group } entries for line `lines[i]`.
  local lines = {}
  local extras = {}
  -- Map of 1-indexed line numbers → paging affordance metadata, returned
  -- to the view so the §6.3 viewport recompute can resolve "which ref is
  -- this Load-more row for?" without a separate buffer-scan.
  local paging_rows = {}
  -- Map of 1-indexed line numbers → node represented by the row, used by
  -- the view's action dispatcher to resolve the node under the cursor.
  local row_nodes = {}
  local function push(line, marks, node, paging_info)
    lines[#lines + 1] = line
    extras[#extras + 1] = marks or {}
    if node ~= nil then
      row_nodes[#lines] = node
    end
    if paging_info then
      paging_rows[#lines] = paging_info
    end
  end

  local LAZY_TEXT = "(lazy — expand to evaluate)"

  -- Detect the type of a variable's value and return a highlight group.
  -- The `type` field (DAP `Variable.type`) wins; otherwise we fall back
  -- to a tiny pattern matcher over the value string so untyped booleans
  -- ("true"/"false"), numbers, and nullish values still get coloured.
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
    -- Untyped fallback.
    local val = tostring(v.value or "")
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

  local function render_var(v, depth)
    local pad = string.rep(" ", indent_step * depth)
    local has_children = type(v.variablesReference) == "number" and v.variablesReference > 0
    local marker = ""
    if has_children then
      marker = (snapshot.expanded and snapshot.expanded[v.variablesReference])
        and (marker_open .. " ") or (marker_shut .. " ")
    end
    if v.presentationHint and v.presentationHint.lazy then
      local body = pad .. marker .. (v.name or "?") .. " " .. LAZY_TEXT
      local lazy_start = #pad + #marker + #(v.name or "?") + 1
      push(body, {
        { col = lazy_start, end_col = #body, hl_group = "DapperVariablesMeta" },
      }, v)
    else
      local name = v.name or "?"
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
        local val_start = name_start + #name + 3  -- " = "
        marks[#marks + 1] = {
          col = val_start, end_col = val_start + #val, hl_group = hl,
        }
      end
      push(body, marks, v)
    end
    -- Recurse into expanded children.
    if has_children and snapshot.expanded and snapshot.expanded[v.variablesReference] then
      local children = snapshot.variables_by_ref[v.variablesReference] or {}
      for _, c in ipairs(children) do render_var(c, depth + 1) end
      -- Paging marker for this child node.
      local meta = snapshot.children_meta and snapshot.children_meta[v.variablesReference]
      if meta and meta.has_more then
        local remaining = (meta.total or 0) - #children
        if remaining < 0 then remaining = 0 end
        local more_pad = string.rep(" ", indent_step * (depth + 1))
        local body = more_pad .. string.format("Load more (%d remaining)", remaining)
        push(body, {
          { col = #more_pad, end_col = #body, hl_group = "DapperVariablesMeta" },
        }, { variablesReference = v.variablesReference, total = meta.total },
           { ref = v.variablesReference, total = meta.total })
      end
    end
  end

  for _, scope in ipairs(snapshot.scopes or {}) do
    -- Scope expansion is tristate via `snapshot.expanded`:
    --   true  → user-expanded (overrides expensive default)
    --   false → user-collapsed (overrides non-expensive default)
    --   nil   → use `expensive` as the default (collapsed if expensive,
    --           expanded otherwise)
    local exp_state = snapshot.expanded and snapshot.expanded[scope.variablesReference]
    local is_expanded
    if exp_state == true then is_expanded = true
    elseif exp_state == false then is_expanded = false
    else is_expanded = not scope.expensive end
    local marker = is_expanded and marker_open or marker_shut
    push(indent1 .. marker .. " " .. (scope.name or "?"), {
      { col = #indent1 + #marker + 1, end_col = #indent1 + #marker + 1 + #(scope.name or "?"),
        hl_group = "DapperVariablesName" },
    }, scope)
    if is_expanded then
      local vars = snapshot.variables_by_ref[scope.variablesReference] or {}
      for _, v in ipairs(vars) do render_var(v, 2) end
      -- §8.1 paging marker for the scope's direct children.
      local meta = snapshot.children_meta and snapshot.children_meta[scope.variablesReference]
      if meta and meta.has_more then
        local remaining = (meta.total or 0) - #vars
        if remaining < 0 then remaining = 0 end
        local body = indent2 .. string.format("Load more (%d remaining)", remaining)
        push(body, {
          { col = #indent2, end_col = #body, hl_group = "DapperVariablesMeta" },
        }, { variablesReference = scope.variablesReference, total = meta.total },
           { ref = scope.variablesReference, total = meta.total })
      end
    end
  end

  -- §9.5: an error at the scopes level renders as a single error row.
  if snapshot.scopes_error and (#lines == 0 or not snapshot.scopes) then
    local body = "  scopes error: " .. tostring(snapshot.scopes_error):gsub("\r", ""):gsub("\n", " ")
    push(body, {
      { col = 0, end_col = #body, hl_group = "DapperVariablesError" },
    })
  end
  if #lines == 0 then
    -- Falling through to "tree" with no scopes yet means we are between
    -- the response and the first variables batch; show a loading hint.
    lines = { string.format(conventions.loading.format, "scopes") }
  end

  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  if snapshot.greyed then
    -- A `continued` event greys the WHOLE tree at once; per-line extras
    -- are still applied below for completeness, but the meta overlay
    -- visually unifies them.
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
  return paging_rows, row_nodes
end

return M
