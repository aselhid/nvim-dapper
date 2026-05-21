--- Buffer renderer for the output view.
---
--- Writes one line per entry (raw text only). Category prefixes are rendered
--- as virtual-text extmarks; no prefix characters appear in the buffer text.

local conventions = require("nvim-dapper.views.conventions")

local api = vim.api
local M   = {}

-- conventions.empty_states has no output-specific key, so this text is intentionally local.
local EMPTY_TEXT = "No output."
local EMPTY_HL   = conventions.empty_states.highlight_group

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

-- ─── Public API ──────────────────────────────────────────────────────────────

---Total number of lines the renderer will produce for `entries`.
---@param entries dapper.output.Entry[]
---@return integer
function M.transcript_lines(entries)
  return math.max(1, #entries)  -- always at least 1 (empty-state line)
end

---Return the entry for a given 1-based buffer line number, or nil.
---@param entries dapper.output.Entry[]
---@param row     integer  1-based
---@return dapper.output.Entry|nil
function M.entry_at_line(entries, row)
  return entries[row]
end

---Render `entries` into `buf` using namespace `ns`.
---@param buf     integer
---@param ns      integer
---@param entries dapper.output.Entry[]
function M.render(buf, ns, entries)
  if not api.nvim_buf_is_valid(buf) then return end

  api.nvim_buf_clear_namespace(buf, ns.id, 0, -1)

  vim.bo[buf].modifiable = true

  if #entries == 0 then
    api.nvim_buf_set_lines(buf, 0, -1, false, { EMPTY_TEXT })
    -- Apply empty-state highlight over the whole line.
    api.nvim_buf_set_extmark(buf, ns.id, 0, 0, {
      end_col   = #EMPTY_TEXT,
      hl_group  = EMPTY_HL,
      priority  = 100,
    })
    vim.bo[buf].modifiable = false
    return
  end

  local lines = {}
  for _, entry in ipairs(entries) do
    lines[#lines + 1] = entry.text
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  for i, entry in ipairs(entries) do
    local row   = i - 1   -- 0-based
    local prefix = prefix_for(entry.category)
    local hl     = hl_for(entry.category)
    api.nvim_buf_set_extmark(buf, ns.id, row, 0, {
      virt_text     = { { prefix, hl } },
      virt_text_pos = "inline",
      priority      = 100,
    })
  end

  vim.bo[buf].modifiable = false
end

return M
