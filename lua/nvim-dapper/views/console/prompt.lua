--- Prompt-line read/write helpers and TextChanged guard for the console view.
---
--- The console buffer is `modifiable = true` (the prompt must be editable).
--- This module protects the transcript region (every line above the last)
--- via a TextChanged / TextChangedI autocmd that re-renders the buffer from
--- authoritative state when a non-prompt line diverges.
---
--- Per conventions `editable_region`:
---   mechanism       = "TextChanged-guard"
---   modifiable      = true
---   recursion_guard = "reverting-flag"
---   schedule_via    = "vim.schedule"

local api = vim.api
local M = {}

local GLYPH = "> "

local DISABLED_RUNNING    = GLYPH .. "(session running)"
local DISABLED_NO_SESSION = GLYPH .. "(no active session)"

---@return string
function M.glyph() return GLYPH end
function M.disabled_running()    return DISABLED_RUNNING end
function M.disabled_no_session() return DISABLED_NO_SESSION end

---True iff `line` is one of the disabled-prompt placeholder strings.
function M.is_placeholder_line(line)
  return line == DISABLED_RUNNING or line == DISABLED_NO_SESSION
end

---Return the text typed after `> ` on the buffer's last line, trimmed.
---If the last line is a disabled placeholder, returns "".
---@param buf integer
---@return string
function M.read(buf)
  if not api.nvim_buf_is_valid(buf) then return "" end
  local count = api.nvim_buf_line_count(buf)
  local line = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
  if M.is_placeholder_line(line) then return "" end
  if line:sub(1, #GLYPH) == GLYPH then
    return vim.trim(line:sub(#GLYPH + 1))
  end
  return vim.trim(line)
end

---Replace the buffer's last line with `> `.
---@param buf integer
function M.clear(buf)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { GLYPH })
end

---Replace the prompt-line text with `> ` + `text`.
---@param buf integer
---@param text string
function M.set(buf, text)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { GLYPH .. (text or "") })
end

---Install the TextChanged / TextChangedI guard on `buf` in `augroup`.
---
---`get_transcript_lines()` returns the authoritative list of buffer lines for
---the transcript region (everything above the prompt). `do_rerender(buf)`
---performs a full, authoritative buffer re-render from internal view state.
---
---@param buf integer
---@param augroup integer  nvim augroup id
---@param get_transcript_lines fun(): string[]
---@param do_rerender fun(buf: integer)
---@return { reverting: fun():boolean }
function M.install_guard(buf, augroup, get_transcript_lines, do_rerender)
  local reverting = false

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group  = augroup,
    buffer = buf,
    callback = function()
      if reverting then return end
      if not api.nvim_buf_is_valid(buf) then return end
      local count = api.nvim_buf_line_count(buf)
      local buf_transcript = api.nvim_buf_get_lines(buf, 0, count - 1, false)
      local auth = get_transcript_lines()
      local same = (#buf_transcript == #auth)
      if same then
        for i, l in ipairs(buf_transcript) do
          if l ~= auth[i] then same = false; break end
        end
      end
      if not same then
        reverting = true
        vim.schedule(function()
          do_rerender(buf)
          reverting = false
        end)
        return
      end
      -- Guard the prompt prefix when in active state. Disabled-state
      -- placeholders are never editable in practice (rendered as plain text,
      -- user edits trip the transcript-region path above), so the prefix
      -- guard handles only the "active prompt" case.
      local pline = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
      if M.is_placeholder_line(pline) then return end
      if pline:sub(1, #GLYPH) ~= GLYPH then
        reverting = true
        vim.schedule(function()
          if api.nvim_buf_is_valid(buf) then
            local n   = api.nvim_buf_line_count(buf)
            local cur = api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
            local user_text = cur:gsub("^[>%s]*", "")
            local restored  = GLYPH .. user_text
            api.nvim_buf_set_lines(buf, n - 1, n, false, { restored })
            for _, win in ipairs(api.nvim_list_wins()) do
              if api.nvim_win_get_buf(win) == buf then
                pcall(api.nvim_win_set_cursor, win, { n, #restored })
              end
            end
          end
          reverting = false
        end)
      end
    end,
  })

  return { reverting = function() return reverting end }
end

return M
