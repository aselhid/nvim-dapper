--- Buffer renderer for the console view.
---
--- Projects the merged entry vector into buffer lines plus extmarks:
---   * output entries  → one buffer line; virt-text pill prepended at col 0.
---   * repl entries    → echoed-expression line + loading/value/error/expandable
---                       subtree, with child rows via the variables-view-style
---                       tree renderer.
---
--- The prompt is always the buffer's last line. Active prompts store only the
--- expression text; disabled placeholders are emitted as plain buffer text so
--- on-disk inspectability is preserved.
---
--- No `DapperConsole*` / `DapperRepl*` highlight groups: type-aware spans use
--- the shared `DapperVariables*` family, category pills use `DapperOutput*`.

local conventions = require("nvim-dapper.views.conventions")
local prompt_mod  = require("nvim-dapper.views.console.prompt")

local api = vim.api
local M   = {}

local GLYPH       = prompt_mod.glyph()
local MARKER_OPEN = conventions.tree.marker_expanded
local MARKER_SHUT = conventions.tree.marker_collapsed
local INDENT_STEP = conventions.tree.indent_step
local LOAD_FORMAT = conventions.loading.format
local LOAD_HL     = conventions.loading.highlight_group
local EMPTY_HL    = conventions.empty_states.highlight_group

local CATEGORY_PREFIX = {
  stdout    = "[out] ",
  stderr    = "[err] ",
  console   = "[con] ",
  telemetry = "[tel] ",
}
local CATEGORY_HL = {
  stdout    = "DapperOutputStdout",
  stderr    = "DapperOutputStderr",
  console   = "DapperOutputConsole",
  telemetry = "DapperOutputTelemetry",
}
local function prefix_for(category)
  return CATEGORY_PREFIX[category] or ("[" .. tostring(category):sub(1, 3) .. "] ")
end
local function hl_for(category)
  return CATEGORY_HL[category] or "DapperOutputConsole"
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

local function echoed_line(expr)
  local line  = GLYPH .. expr
  local marks = {
    { col = 0,      end_col = #GLYPH, hl_group = "DapperVariablesMeta" },
    { col = #GLYPH, end_col = #line,  hl_group = "DapperVariablesName" },
  }
  return line, marks
end

local function loading_line(expr)
  local line  = string.format(LOAD_FORMAT, expr)
  local marks = { { col = 0, end_col = #line, hl_group = LOAD_HL } }
  return line, marks
end

local function render_value(v)
  local val   = tostring(v.result or ""):gsub("\r", ""):gsub("\n", " ")
  local hl    = value_hl(v)
  local marks = {}
  if hl then marks[1] = { col = 0, end_col = #val, hl_group = hl } end
  return val, marks
end

local function render_subtree_root(v, expanded)
  local marker = expanded and (MARKER_OPEN .. " ") or (MARKER_SHUT .. " ")
  local val    = tostring(v.result or ""):gsub("\r", ""):gsub("\n", " ")
  local line   = marker .. val
  local marks  = {
    { col = 0, end_col = #marker + #val, hl_group = "DapperVariablesObject" },
  }
  return line, marks
end

local function render_error(msg)
  local line  = tostring(msg):gsub("\r", ""):gsub("\n", " ")
  local marks = { { col = 0, end_col = #line, hl_group = "DapperVariablesError" } }
  return line, marks
end

-- ─── Child tree renderer ─────────────────────────────────────────────────────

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

-- ─── Build the projection ────────────────────────────────────────────────────

---Build the authoritative transcript line list (everything above the prompt)
---along with a parallel `marks` array, a `virt_prefix` table (line_idx -> {text,hl})
---for output pills, and a `row_meta` table mapping 1-based line numbers to
---{ kind, entry, ref?, child? } for cursor-dispatched actions.
local function build_projection(state)
  local lines       = {}
  local marks       = {}
  local virt_prefix = {}
  local row_meta    = {}
  local paging      = {}

  if #state.entries == 0 then
    local es = state.prompt_state == "no-session"
      and conventions.empty_states["no-session"]
      or  conventions.empty_states["no-data"]
    lines[1] = es
    marks[1] = { { col = 0, end_col = #es, hl_group = EMPTY_HL } }
    row_meta[1] = { kind = "empty" }
    return lines, marks, virt_prefix, row_meta, paging
  end

  for _, entry in ipairs(state.entries) do
    if entry.kind == "output" then
      local row = #lines + 1
      lines[row]       = entry.text
      marks[row]       = {}
      virt_prefix[row] = {
        text = prefix_for(entry.category),
        hl   = hl_for(entry.category),
      }
      row_meta[row] = { kind = "output", entry = entry }

    else  -- repl
      local el, em = echoed_line(entry.expr)
      lines[#lines + 1] = el
      marks[#marks + 1] = em
      row_meta[#lines]  = { kind = "repl-echo", entry = entry }

      if entry.error then
        local vl, vm = render_error(entry.error)
        lines[#lines + 1] = vl
        marks[#marks + 1] = vm
        row_meta[#lines]  = { kind = "repl-error", entry = entry }
      elseif entry.result == nil then
        local ll, lm = loading_line(entry.expr)
        lines[#lines + 1] = ll
        marks[#marks + 1] = lm
        row_meta[#lines]  = { kind = "repl-loading", entry = entry }
      else
        local r = entry.result
        local ref = type(r.variablesReference) == "number" and r.variablesReference or 0
        if ref > 0 then
          local expanded = entry.expanded[ref] == true
          local vl, vm = render_subtree_root(r, expanded)
          lines[#lines + 1] = vl
          marks[#marks + 1] = vm
          row_meta[#lines]  = { kind = "repl-root", entry = entry, ref = ref, expanded = expanded }
          if expanded then
            local before = #lines
            render_children(lines, marks, entry, ref, 1, paging)
            for r2 = before + 1, #lines do
              row_meta[r2] = row_meta[r2] or { kind = "repl-child", entry = entry }
            end
          end
        else
          local vl, vm = render_value(r)
          lines[#lines + 1] = vl
          marks[#marks + 1] = vm
          row_meta[#lines]  = { kind = "repl-value", entry = entry }
        end
      end
    end
  end

  return lines, marks, virt_prefix, row_meta, paging
end

---The transcript lines (no prompt). Used by the TextChanged guard.
---@param state table  entries.snapshot()
---@return string[]
function M.transcript_lines(state)
  local lines = select(1, build_projection(state))
  return lines
end

---Return the row_meta map for the entire buffer (transcript + prompt). Used
---by cursor-dispatched actions like jump-to-source. Keys are 1-based line
---numbers.
function M.row_meta(state, prompt_state)
  local _, _, _, rm = build_projection(state)
  -- The prompt line is the last buffer line; mark it explicitly.
  rm[#rm + 1] = { kind = "prompt", prompt_state = prompt_state }
  return rm
end

---Full buffer render.
---@param buf integer
---@param ns  table  pool namespace handle (.id field)
---@param state table  entries.snapshot()
---@param prompt_text string
---@return table  table containing paging_rows (line -> {entry_id, ref, total}) and row_meta
function M.render(buf, ns, state, prompt_text)
  if not api.nvim_buf_is_valid(buf) then return { paging = {}, row_meta = {} } end

  local lines, marks, virt_prefix, row_meta, paging = build_projection(state)
  local prompt_decorated = false

  -- Append the prompt line.
  local prompt_line
  if state.prompt_state == "running" then
    prompt_line = prompt_mod.disabled_running()
  elseif state.prompt_state == "no-session" then
    prompt_line = prompt_mod.disabled_no_session()
  else
    prompt_line = prompt_text or ""
    prompt_decorated = true
  end
  lines[#lines + 1] = prompt_line
  if prompt_decorated then
    marks[#marks + 1] = {}
  else
    marks[#marks + 1] = {
      { col = 0, end_col = #GLYPH, hl_group = "DapperVariablesMeta" },
    }
  end
  row_meta[#lines] = { kind = "prompt", prompt_state = state.prompt_state }

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  for i, ms in ipairs(marks) do
    for _, m in ipairs(ms) do
      api.nvim_buf_set_extmark(buf, ns.id, i - 1, m.col, {
        end_col  = m.end_col,
        hl_group = m.hl_group,
      })
    end
  end
  for row, pill in pairs(virt_prefix) do
    api.nvim_buf_set_extmark(buf, ns.id, row - 1, 0, {
      virt_text     = { { pill.text, pill.hl } },
      virt_text_pos = "inline",
      priority      = 100,
    })
  end
  if prompt_decorated then
    api.nvim_buf_set_extmark(buf, ns.id, #lines - 1, 0, {
      virt_text     = { { GLYPH, "DapperVariablesMeta" } },
      virt_text_pos = "inline",
      priority      = 100,
      right_gravity = false,
    })
  end

  vim.bo[buf].modifiable = (state.prompt_state == "active")

  return { paging = paging, row_meta = row_meta }
end

-- Expose builders for unit tests.
M._echoed_line         = echoed_line
M._loading_line        = loading_line
M._render_value        = render_value
M._render_subtree_root = render_subtree_root
M._render_error        = render_error

return M
