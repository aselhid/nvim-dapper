--- Tree data model + renderer for the stack view.
---
--- Renders thread rows as parents above their frames, using the shared
--- conventions surface. Frame rows render `name` and `source.path
--- (basename) :line` using the `DapperVariables*` highlight family — no
--- parallel `DapperStack*` group is introduced. The currently focused
--- frame row is emphasised via an extmark in the view's pool namespace.
---
--- Empty-state lines (`no-session`, `session-pending`, `no-data`) and
--- per-thread loading placeholders use `DapperVariablesMeta`. Error rows
--- use `DapperVariablesError`.

local conventions = require("nvim-dapper.views.conventions")

local api = vim.api

local M = {}

---Set the buffer to one line in the meta highlight group.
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
      "[nvim-dapper.views.stack.tree] render_empty_state: unknown state %q",
      tostring(state)
    ), 2)
  end
  if state == "no-data" then
    text = "No stack frames"
  end
  set_single_line(buf, ns, text)
end

---@param buf integer
---@param ns dapper.Namespace
function M.render_loading(buf, ns)
  set_single_line(buf, ns, "  loading stack…")
end

---Extract a short, displayable basename from a source path.
local function basename(path)
  if type(path) ~= "string" or path == "" then return "" end
  return path:match("([^/\\]+)$") or path
end

---Build a list of row records describing the rendered tree. Each record
---carries enough state for action handlers to resolve the cursor-line to
---a meaningful node (thread row, frame row, load-more row, error row).
---@param snapshot table
---@param focused_frame_id integer|nil
---@return table[]      one row record per buffer line
local function build_rows(snapshot, focused_frame_id)
  local rows = {}
  local indent_step = conventions.tree.indent_step
  local marker_open = conventions.tree.marker_expanded
  local marker_shut = conventions.tree.marker_collapsed
  local pad = string.rep(" ", indent_step)

  for _, tid in ipairs(snapshot.thread_order) do
    local trow = snapshot.threads[tid]
    if trow then
      local marker = trow.expanded and (marker_open .. " ") or (marker_shut .. " ")
      local label = string.format("Thread %d", tid)
      if trow.is_focused then
        label = label .. " (focused)"
      end
      rows[#rows + 1] = {
        kind      = "thread",
        thread_id = tid,
        line_text = marker .. label,
        marker_w  = #marker,
        is_focused = trow.is_focused,
      }
      if trow.expanded then
        if trow.error then
          rows[#rows + 1] = {
            kind      = "thread-error",
            thread_id = tid,
            line_text = pad .. "error: " .. tostring(trow.error),
            err_col   = #pad,
          }
        elseif trow.loading and #trow.frames == 0 then
          rows[#rows + 1] = {
            kind      = "thread-loading",
            thread_id = tid,
            line_text = pad .. "loading…",
          }
        else
          for _, f in ipairs(trow.frames) do
            local name = tostring(f.name or "?")
            local src  = (f.source and basename(f.source.path)) or ""
            local lnum = f.line and tostring(f.line) or "?"
            local body = pad .. name
            local meta = ""
            if src ~= "" then
              meta = string.format("  %s:%s", src, lnum)
              body = body .. meta
            end
            local is_focused_frame = trow.is_focused
              and focused_frame_id ~= nil
              and f.id == focused_frame_id
            rows[#rows + 1] = {
              kind            = "frame",
              thread_id       = tid,
              frame           = f,
              line_text       = body,
              name_col        = #pad,
              name_end        = #pad + #name,
              meta_col        = #pad + #name,
              is_focused_frame = is_focused_frame,
              has_source      = (f.source ~= nil and type(f.source.path) == "string"),
            }
          end
          if trow.has_more then
            local remaining
            if trow.total_frames ~= nil then
              remaining = math.max(0, trow.total_frames - #trow.frames)
              rows[#rows + 1] = {
                kind      = "load-more",
                thread_id = tid,
                line_text = pad .. string.format("Load more (%d remaining)", remaining),
                meta_col  = #pad,
              }
            else
              rows[#rows + 1] = {
                kind      = "load-more",
                thread_id = tid,
                line_text = pad .. "Load more (?)",
                meta_col  = #pad,
              }
            end
          end
        end
      end
    end
  end

  return rows
end

---Render the tree. Returns the row records for action-handler use.
---@param buf integer
---@param ns dapper.Namespace
---@param snapshot table
---@param focused_frame_id integer|nil
---@return table[]
function M.render_tree(buf, ns, snapshot, focused_frame_id)
  if not api.nvim_buf_is_valid(buf) then return {} end

  if next(snapshot.threads) == nil then
    M.render_empty_state(buf, ns, "no-data")
    return {}
  end

  local rows = build_rows(snapshot, focused_frame_id)
  if #rows == 0 then
    M.render_empty_state(buf, ns, "no-data")
    return {}
  end

  local lines = {}
  for i, r in ipairs(rows) do lines[i] = r.line_text end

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
    for i, r in ipairs(rows) do
      if r.kind == "thread" then
        local end_col = #r.line_text
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, r.marker_w or 0, {
          end_col  = end_col,
          hl_group = "DapperVariablesName",
        })
      elseif r.kind == "frame" then
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, r.name_col, {
          end_col  = r.name_end,
          hl_group = "DapperVariablesName",
        })
        if #r.line_text > r.name_end then
          api.nvim_buf_set_extmark(buf, ns.id, i - 1, r.name_end, {
            end_col  = #r.line_text,
            hl_group = "DapperVariablesMeta",
          })
        end
        if r.is_focused_frame then
          -- Emphasise the focused frame row via a virt_text marker in
          -- the meta highlight group. No new highlight group introduced.
          api.nvim_buf_set_extmark(buf, ns.id, i - 1, 0, {
            virt_text     = { { "► ", "DapperVariablesMeta" } },
            virt_text_pos = "overlay",
          })
        end
      elseif r.kind == "thread-error" then
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, r.err_col, {
          end_col  = #r.line_text,
          hl_group = "DapperVariablesError",
        })
      elseif r.kind == "thread-loading" then
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, 0, {
          end_col  = #r.line_text,
          hl_group = "DapperVariablesMeta",
        })
      elseif r.kind == "load-more" then
        api.nvim_buf_set_extmark(buf, ns.id, i - 1, r.meta_col, {
          end_col  = #r.line_text,
          hl_group = "DapperVariablesMeta",
        })
      end
    end
  end
  vim.bo[buf].modifiable = was_modifiable
  return rows
end

return M
