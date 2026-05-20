--- Tree data model + renderer for the breakpoints view.
---
--- Render shape (§7):
---   * One parent row per source path with at least one armed breakpoint,
---     children = breakpoints on that file. Source-file parents render
---     expanded by default.
---   * One "Function breakpoints" parent if any function breakpoints
---     exist, with each as a child.
---   * One "Exception filters" parent if any exception filters exist,
---     with each as a child.
---
--- Source-breakpoint child rows render:
---   * enabled glyph (●/○), verified glyph (✓/✗/blank),
---   * line number, lazy single-line source preview,
---   * trailing condition/hit_condition/log_message annotation in
---     `DapperVariablesMeta`, with `[log]` prefix for logpoints,
---   * disabled rows use `DapperBreakpointsDisabled`,
---   * failed-to-verify rows render `message` via `DapperVariablesError`.
---
--- The renderer is pure — it consumes a snapshot built by `init.lua` and
--- emits the per-line marks back to the caller. Buffer mutation happens
--- inside `M.render`, which the view module invokes from its `render`
--- entry point under the panel's modifiable-toggle convention.

local conventions = require("nvim-dapper.views.conventions")
local preview     = require("nvim-dapper.views.breakpoints.preview")

local api = vim.api

local M = {}

local EM_DASH = "—"

local GLYPH_ENABLED  = "●"
local GLYPH_DISABLED = "○"
local GLYPH_VERIFIED = "✓"
local GLYPH_FAILED   = "✗"
local GLYPH_PENDING  = " "

---Replace buffer contents with a single line in the meta highlight group.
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
      "[nvim-dapper.views.breakpoints.tree] render_empty_state: unknown state %q", tostring(state)
    ), 2)
  end
  if state == "no-data" then
    text = "No breakpoints armed"
  end
  set_single_line(buf, ns, text)
end

---Build a flat row list with all rendering metadata. Each row is a Lua
---table consumed by the action handlers (jump-to-source, toggle-enabled,
---remove, edit-condition) — its shape is the renderer's contract.
---
---Row kinds:
---   { kind = "source-parent", path = <string>, expanded = <bool> }
---   { kind = "source-bp",     path = <string>, bp = <BreakpointRecord> }
---   { kind = "fn-parent",     expanded = <bool> }
---   { kind = "fn-bp",         bp = <FunctionBreakpointRecord> }
---   { kind = "ex-parent",     expanded = <bool> }
---   { kind = "ex-filter",     filter = <ExceptionFilterRecord> }
---   { kind = "empty" }
---
---@param snapshot table  { source_bps, fn_bps, ex_filters, expansion, show_disabled, errors }
---@return table[]  rows
function M.build_rows(snapshot)
  local rows = {}
  local source_bps  = snapshot.source_bps   or {}
  local fn_bps      = snapshot.fn_bps       or {}
  local ex_filters  = snapshot.ex_filters   or {}
  local expansion   = snapshot.expansion    or {}
  local show_disabled = snapshot.show_disabled
  if show_disabled == nil then show_disabled = true end

  -- Group source breakpoints by source path, filtering disabled if needed.
  local by_path = {}
  local path_order = {}
  for _, bp in ipairs(source_bps) do
    if show_disabled or bp.enabled then
      if not by_path[bp.source_path] then
        by_path[bp.source_path] = {}
        path_order[#path_order + 1] = bp.source_path
      end
      table.insert(by_path[bp.source_path], bp)
    end
  end
  table.sort(path_order)

  for _, path in ipairs(path_order) do
    local exp = expansion.paths[path]
    if exp == nil then exp = true end  -- expanded by default
    rows[#rows + 1] = {
      kind = "source-parent", path = path, expanded = exp,
      count = #by_path[path],
    }
    if exp then
      local children = by_path[path]
      table.sort(children, function(a, b) return (a.line or 0) < (b.line or 0) end)
      for _, bp in ipairs(children) do
        rows[#rows + 1] = { kind = "source-bp", path = path, bp = bp }
      end
    end
  end

  -- Function breakpoints.
  local fn_filtered = {}
  for _, bp in ipairs(fn_bps) do
    if show_disabled or bp.enabled then fn_filtered[#fn_filtered + 1] = bp end
  end
  if #fn_filtered > 0 then
    local exp = expansion.fn
    if exp == nil then exp = true end
    rows[#rows + 1] = {
      kind = "fn-parent", expanded = exp, count = #fn_filtered,
    }
    if exp then
      for _, bp in ipairs(fn_filtered) do
        rows[#rows + 1] = { kind = "fn-bp", bp = bp }
      end
    end
  end

  -- Exception filters.
  local ex_filtered = {}
  for _, f in ipairs(ex_filters) do
    if show_disabled or f.enabled then ex_filtered[#ex_filtered + 1] = f end
  end
  if #ex_filtered > 0 then
    local exp = expansion.ex
    if exp == nil then exp = true end
    rows[#rows + 1] = {
      kind = "ex-parent", expanded = exp, count = #ex_filtered,
    }
    if exp then
      for _, f in ipairs(ex_filtered) do
        rows[#rows + 1] = { kind = "ex-filter", filter = f }
      end
    end
  end

  if #rows == 0 then
    rows[#rows + 1] = { kind = "empty" }
  end
  return rows
end

---Compose the line text + marks for a single source-breakpoint row.
---Returns body string and a list of { col, end_col, hl_group } marks.
local function compose_source_bp(bp, indent, errors)
  local enabled_glyph  = bp.enabled and GLYPH_ENABLED or GLYPH_DISABLED
  local verified_glyph
  if bp.verified == true then
    verified_glyph = GLYPH_VERIFIED
  elseif bp.verified == false then
    verified_glyph = GLYPH_FAILED
  else
    verified_glyph = GLYPH_PENDING
  end
  local line_str = tostring(bp.line or "?")

  -- Lazy source preview lookup.
  local prev_text
  if bp.source_path and type(bp.line) == "number" then
    local got, status = preview.get_line(bp.source_path, bp.line)
    if status == "ready" then
      prev_text = (got or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if prev_text == "" then prev_text = " " end
    elseif status == "unreadable" then
      prev_text = EM_DASH
    else
      prev_text = "…"
    end
  else
    prev_text = ""
  end

  -- Trailing annotation (condition / hit_condition / log_message).
  local ann_parts = {}
  if type(bp.log_message) == "string" and bp.log_message ~= "" then
    ann_parts[#ann_parts + 1] = "[log] " .. bp.log_message
  end
  if type(bp.condition) == "string" and bp.condition ~= "" then
    ann_parts[#ann_parts + 1] = "when " .. bp.condition
  end
  if type(bp.hit_condition) == "string" and bp.hit_condition ~= "" then
    ann_parts[#ann_parts + 1] = "hits " .. bp.hit_condition
  end
  local annotation = (#ann_parts > 0) and ("  " .. table.concat(ann_parts, "  ")) or ""

  local err_text
  if bp.verified == false and type(bp.message) == "string" and bp.message ~= "" then
    err_text = "  " .. bp.message
  elseif errors and bp.id and errors[bp.id] then
    err_text = "  " .. errors[bp.id]
  end

  local primary = enabled_glyph .. " " .. verified_glyph .. " " .. line_str .. "  " .. prev_text
  local body = indent .. primary .. annotation .. (err_text or "")

  local marks = {}
  local primary_hl = bp.enabled and nil or "DapperBreakpointsDisabled"
  if primary_hl then
    marks[#marks + 1] = { col = #indent, end_col = #indent + #primary, hl_group = primary_hl }
  end
  if annotation ~= "" then
    local a_start = #indent + #primary
    marks[#marks + 1] = { col = a_start, end_col = a_start + #annotation, hl_group = "DapperVariablesMeta" }
  end
  if err_text then
    local e_start = #indent + #primary + #annotation
    marks[#marks + 1] = { col = e_start, end_col = e_start + #err_text, hl_group = "DapperVariablesError" }
  end
  return body, marks
end

---Render the snapshot into `buf`. Returns the row table so action
---handlers can resolve cursor→row.
---@param buf integer
---@param ns dapper.Namespace
---@param snapshot table
---@return table[] rows
function M.render(buf, ns, snapshot)
  if not api.nvim_buf_is_valid(buf) then return {} end
  local rows = M.build_rows(snapshot)

  local indent_step = conventions.tree.indent_step
  local marker_open = conventions.tree.marker_expanded
  local marker_shut = conventions.tree.marker_collapsed
  local child_indent = string.rep(" ", indent_step)

  local lines, mark_lists = {}, {}

  for _, row in ipairs(rows) do
    local body
    local marks = {}
    if row.kind == "source-parent" then
      local marker = row.expanded and marker_open or marker_shut
      local label = string.format("%s %s  (%d)", marker, row.path, row.count)
      body = label
      marks[#marks + 1] = {
        col = #marker + 1, end_col = #marker + 1 + #row.path,
        hl_group = "DapperVariablesName",
      }
      local count_start = #marker + 1 + #row.path
      marks[#marks + 1] = {
        col = count_start, end_col = #body,
        hl_group = "DapperVariablesMeta",
      }
    elseif row.kind == "source-bp" then
      body, marks = compose_source_bp(row.bp, child_indent, snapshot.errors)
    elseif row.kind == "fn-parent" then
      local marker = row.expanded and marker_open or marker_shut
      body = string.format("%s Function breakpoints  (%d)", marker, row.count)
      local lab = "Function breakpoints"
      marks[#marks + 1] = {
        col = #marker + 1, end_col = #marker + 1 + #lab,
        hl_group = "DapperVariablesName",
      }
      local count_start = #marker + 1 + #lab
      marks[#marks + 1] = { col = count_start, end_col = #body, hl_group = "DapperVariablesMeta" }
    elseif row.kind == "fn-bp" then
      local bp = row.bp
      local enabled_glyph  = bp.enabled and GLYPH_ENABLED or GLYPH_DISABLED
      local verified_glyph
      if bp.verified == true then verified_glyph = GLYPH_VERIFIED
      elseif bp.verified == false then verified_glyph = GLYPH_FAILED
      else verified_glyph = GLYPH_PENDING end
      local name = bp.name or "?"
      local primary = enabled_glyph .. " " .. verified_glyph .. " " .. name
      local ann = (type(bp.condition) == "string" and bp.condition ~= "")
        and ("  when " .. bp.condition) or ""
      body = child_indent .. primary .. ann
      if not bp.enabled then
        marks[#marks + 1] = {
          col = #child_indent, end_col = #child_indent + #primary,
          hl_group = "DapperBreakpointsDisabled",
        }
      end
      if ann ~= "" then
        local a_start = #child_indent + #primary
        marks[#marks + 1] = { col = a_start, end_col = a_start + #ann, hl_group = "DapperVariablesMeta" }
      end
    elseif row.kind == "ex-parent" then
      local marker = row.expanded and marker_open or marker_shut
      body = string.format("%s Exception filters  (%d)", marker, row.count)
      local lab = "Exception filters"
      marks[#marks + 1] = {
        col = #marker + 1, end_col = #marker + 1 + #lab,
        hl_group = "DapperVariablesName",
      }
      local count_start = #marker + 1 + #lab
      marks[#marks + 1] = { col = count_start, end_col = #body, hl_group = "DapperVariablesMeta" }
    elseif row.kind == "ex-filter" then
      local f = row.filter
      local enabled_glyph = f.enabled and GLYPH_ENABLED or GLYPH_DISABLED
      local label = f.label or f.filter_id or "?"
      local primary = enabled_glyph .. " " .. label
      local ann = (type(f.condition) == "string" and f.condition ~= "")
        and ("  when " .. f.condition) or ""
      body = child_indent .. primary .. ann
      if not f.enabled then
        marks[#marks + 1] = {
          col = #child_indent, end_col = #child_indent + #primary,
          hl_group = "DapperBreakpointsDisabled",
        }
      end
      if ann ~= "" then
        local a_start = #child_indent + #primary
        marks[#marks + 1] = { col = a_start, end_col = a_start + #ann, hl_group = "DapperVariablesMeta" }
      end
    else
      body = "No breakpoints armed"
      marks[#marks + 1] = { col = 0, end_col = #body, hl_group = conventions.empty_states.highlight_group }
    end
    lines[#lines + 1] = body
    mark_lists[#mark_lists + 1] = marks
  end

  local was_modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)
  for i, marks in ipairs(mark_lists) do
    for _, m in ipairs(marks) do
      api.nvim_buf_set_extmark(buf, ns.id, i - 1, m.col, {
        end_col  = m.end_col,
        hl_group = m.hl_group,
      })
    end
  end
  vim.bo[buf].modifiable = was_modifiable
  return rows
end

return M
