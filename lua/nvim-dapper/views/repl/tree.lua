--- Transcript-region layout, prompt line, type-aware extmarks for the REPL view.
---
--- Renders the two-region buffer:
---   1. Transcript region: echoed expressions + values/loading/errors + subtrees.
---   2. Prompt region: exactly one line `> ` + user text at the last line.
---
--- No `DapperRepl*` highlight groups are introduced. All rendering uses the
--- shared `DapperVariables*` family from `nvim-dapper.views.conventions`.

local conventions = require("nvim-dapper.views.conventions")
local prompt_mod  = require("nvim-dapper.views.repl.prompt")

local api = vim.api
local M   = {}

local GLYPH           = prompt_mod.glyph()    -- "> "
local MARKER_OPEN     = conventions.tree.marker_expanded   -- ▾
local MARKER_SHUT     = conventions.tree.marker_collapsed  -- ▸
local INDENT_STEP     = conventions.tree.indent_step       -- 2
local LOAD_FORMAT     = conventions.loading.format         -- "  loading %s…"
local LOAD_HL         = conventions.loading.highlight_group  -- DapperVariablesMeta
local EMPTY_HL        = conventions.empty_states.highlight_group

local DISABLED_RUNNING    = GLYPH .. "(session running)"
local DISABLED_NO_SESSION = GLYPH .. "(no active session)"

---Return true if `line` exactly matches one of the disabled-state placeholder
---prompt lines emitted by render(). Used by init.lua to avoid treating the
---placeholder as user-typed input when re-reading the buffer across a
---state transition (e.g. "no-session" → "active" after a new session starts).
---@param line string
---@return boolean
function M.is_placeholder_line(line)
  return line == DISABLED_RUNNING or line == DISABLED_NO_SESSION
end

-- ─── Type-aware highlight ────────────────────────────────────────────────────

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
  local val = tostring(v.result or v.value or "")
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

-- ─── Line builders ──────────────────────────────────────────────────────────

---@class dapper.repl.Mark
---@field col     integer
---@field end_col integer
---@field hl_group string

---Build the echoed-expression line: `> <expr>`.
---Returns the line string and marks table.
---@param expr string
---@return string, dapper.repl.Mark[]
function M.echoed_line(expr)
  local line  = GLYPH .. expr
  local marks = {
    { col = 0,       end_col = #GLYPH,  hl_group = "DapperVariablesMeta" },
    { col = #GLYPH,  end_col = #line,   hl_group = "DapperVariablesName" },
  }
  return line, marks
end

---Build the loading placeholder line for an entry.
---@param expr string
---@return string, dapper.repl.Mark[]
function M.loading_line(expr)
  local line  = string.format(LOAD_FORMAT, expr)
  local marks = { { col = 0, end_col = #line, hl_group = LOAD_HL } }
  return line, marks
end

---Build a scalar-value line.
---@param v table  DAP EvaluateResponse body
---@return string, dapper.repl.Mark[]
function M.render_value(v)
  local val  = tostring(v.result or ""):gsub("\r", ""):gsub("\n", " ")
  local hl   = value_hl(v)
  local marks = {}
  if hl then
    marks[1] = { col = 0, end_col = #val, hl_group = hl }
  end
  return val, marks
end

---Build the entry-root expandable-subtree line when variablesReference > 0.
---@param v table  DAP EvaluateResponse body
---@param expanded boolean
---@return string, dapper.repl.Mark[]
function M.render_subtree_root(v, expanded)
  local marker = expanded and (MARKER_OPEN .. " ") or (MARKER_SHUT .. " ")
  local val    = tostring(v.result or ""):gsub("\r", ""):gsub("\n", " ")
  local line   = marker .. val
  local marks  = {
    { col = 0, end_col = #marker + #val, hl_group = "DapperVariablesObject" },
  }
  return line, marks
end

---Build an error row.
---@param msg string
---@return string, dapper.repl.Mark[]
function M.render_error(msg)
  local line  = tostring(msg):gsub("\r", ""):gsub("\n", " ")
  local marks = { { col = 0, end_col = #line, hl_group = "DapperVariablesError" } }
  return line, marks
end

-- ─── Child tree renderer ─────────────────────────────────────────────────────

---Append child variable rows for the given entry/ref into lines/marks arrays.
---@param lines string[]
---@param marks table[]
---@param entry table  dapper.repl.Entry
---@param ref   integer  variablesReference
---@param depth integer  indentation depth (1 for top-level children)
---@param paging table<integer, table>  populated with load-more row data
local function render_children(lines, marks, entry, ref, depth, paging)
  local children = entry.variables_by_ref[ref] or {}
  local meta     = entry.children_meta[ref]
  local pad      = string.rep(" ", INDENT_STEP * depth)

  for _, v in ipairs(children) do
    local has_children = type(v.variablesReference) == "number" and v.variablesReference > 0
    local marker = ""
    if has_children then
      marker = (entry.expanded[v.variablesReference])
        and (MARKER_OPEN .. " ") or (MARKER_SHUT .. " ")
    end
    local name = v.name or "?"
    local val  = tostring(v.value or ""):gsub("\r", ""):gsub("\n", " ")
    local body = pad .. marker .. name .. " = " .. val
    local ms   = {}
    local ns   = #pad + #marker
    ms[#ms + 1] = { col = ns, end_col = ns + #name, hl_group = "DapperVariablesName" }
    local hl = value_hl(v)
    if hl then
      local vs = ns + #name + 3
      ms[#ms + 1] = { col = vs, end_col = vs + #val, hl_group = hl }
    end
    lines[#lines + 1] = body
    marks[#marks + 1] = ms
    if has_children and entry.expanded[v.variablesReference] then
      local cm = entry.children_meta[v.variablesReference]
      if cm and cm.error then
        local ep = string.rep(" ", INDENT_STEP * (depth + 1))
        local el = ep .. tostring(cm.error)
        lines[#lines + 1] = el
        marks[#marks + 1] = { { col = #ep, end_col = #el, hl_group = "DapperVariablesError" } }
      else
        render_children(lines, marks, entry, v.variablesReference, depth + 1, paging)
      end
    end
  end

  if meta then
    if meta.error then
      local ep = pad .. tostring(meta.error)
      lines[#lines + 1] = ep
      marks[#marks + 1] = { { col = 0, end_col = #ep, hl_group = "DapperVariablesError" } }
    elseif meta.has_more then
      local remaining = (meta.total or 0) - #children
      if remaining < 0 then remaining = 0 end
      local body = pad .. string.format("Load more (%d remaining)", remaining)
      lines[#lines + 1] = body
      marks[#marks + 1] = { { col = #pad, end_col = #body, hl_group = "DapperVariablesMeta" } }
      paging[#lines] = { entry_id = entry.id, ref = ref, total = meta.total }
    end
  end
end

-- ─── Main render ─────────────────────────────────────────────────────────────

---Compute the authoritative transcript lines from the current state.
---Used by both the full render and the TextChanged guard.
---@param state table  fetch state snapshot
---@return string[]  transcript lines (no prompt)
function M.transcript_lines(state)
  local lines = {}
  local marks = {}  -- dummy, for the guard path that only needs lines
  local paging = {}
  if #state.entries == 0 then
    local es = state.prompt_state == "no-session"
      and conventions.empty_states["no-session"]
      or  conventions.empty_states["no-data"]
    lines[1] = es
    return lines
  end
  for _, entry in ipairs(state.entries) do
    local el, em = M.echoed_line(entry.expr)
    lines[#lines + 1] = el; marks[#marks + 1] = em
    if entry.error then
      local vl, vm = M.render_error(entry.error)
      lines[#lines + 1] = vl; marks[#marks + 1] = vm
    elseif entry.result == nil then
      local ll, lm = M.loading_line(entry.expr)
      lines[#lines + 1] = ll; marks[#marks + 1] = lm
    else
      local r = entry.result
      local ref = type(r.variablesReference) == "number" and r.variablesReference or 0
      if ref > 0 then
        local expanded = entry.expanded[ref] == true
        local vl, vm = M.render_subtree_root(r, expanded)
        lines[#lines + 1] = vl; marks[#marks + 1] = vm
        if expanded then
          render_children(lines, marks, entry, ref, 1, paging)
        end
      else
        local vl, vm = M.render_value(r)
        lines[#lines + 1] = vl; marks[#marks + 1] = vm
      end
    end
  end
  return lines
end

---Full buffer render. Called by the panel's render callback and by the
---TextChanged guard's revert path.
---@param buf integer
---@param ns  table  dapper.Namespace
---@param state table
---@param prompt_text string
---@return table<integer, table>  paging_rows map (line_number -> {entry_id, ref, total})
function M.render(buf, ns, state, prompt_text)
  if not api.nvim_buf_is_valid(buf) then return {} end

  local lines  = {}
  local extras = {}
  local paging = {}

  local function push(line, ms)
    lines[#lines + 1] = line
    extras[#extras + 1] = ms or {}
  end

  if #state.entries == 0 then
    local es = state.prompt_state == "no-session"
      and conventions.empty_states["no-session"]
      or  conventions.empty_states["no-data"]
    push(es, { { col = 0, end_col = #es, hl_group = EMPTY_HL } })
  else
    for _, entry in ipairs(state.entries) do
      local el, em = M.echoed_line(entry.expr)
      push(el, em)
      if entry.error then
        local vl, vm = M.render_error(entry.error)
        push(vl, vm)
      elseif entry.result == nil then
        local ll, lm = M.loading_line(entry.expr)
        push(ll, lm)
      else
        local r = entry.result
        local ref = type(r.variablesReference) == "number" and r.variablesReference or 0
        if ref > 0 then
          local expanded = entry.expanded[ref] == true
          local vl, vm = M.render_subtree_root(r, expanded)
          push(vl, vm)
          if expanded then
            render_children(lines, extras, entry, ref, 1, paging)
          end
        else
          local vl, vm = M.render_value(r)
          push(vl, vm)
        end
      end
    end
  end

  -- Prompt line.
  local prompt_line
  if state.prompt_state == "running" then
    prompt_line = DISABLED_RUNNING
  elseif state.prompt_state == "no-session" then
    prompt_line = DISABLED_NO_SESSION
  else
    prompt_line = GLYPH .. (prompt_text or "")
  end
  push(prompt_line, {
    { col = 0, end_col = #GLYPH, hl_group = "DapperVariablesMeta" },
  })

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  for i, ms in ipairs(extras) do
    for _, m in ipairs(ms) do
      api.nvim_buf_set_extmark(buf, ns.id, i - 1, m.col, {
        end_col  = m.end_col,
        hl_group = m.hl_group,
      })
    end
  end

  return paging
end

return M
