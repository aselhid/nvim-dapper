--- Prompt-line read/write helpers and TextChanged guard for the console view.
---
--- Active prompt buffer text is the user's expression only; the visible `> `
--- glyph is rendered as decoration by the tree renderer. This module protects
--- the transcript region (every line above the last) via a TextChanged /
--- TextChangedI autocmd that re-renders the buffer from authoritative state
--- when a non-prompt line diverges.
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

---Return the active prompt expression on the buffer's last line, trimmed.
---A leading legacy `> ` is stripped for callers that externally wrote a
---combined prompt line.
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

---Replace the buffer's last line with an empty expression.
---@param buf integer
function M.clear(buf)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { "" })
end

---Replace the prompt-line expression text.
---@param buf integer
---@param text string
function M.set(buf, text)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { text or "" })
end

---Install the TextChanged / TextChangedI guard on `buf` in `augroup`.
---
---`get_transcript_lines()` returns the authoritative list of buffer lines for
---the transcript region (everything above the prompt). `do_rerender(buf,
---prompt_text)` performs a full, authoritative buffer re-render from internal
---view state, optionally overriding the preserved prompt expression.
---
---@param buf integer
---@param augroup integer  nvim augroup id
---@param get_transcript_lines fun(): string[]
---@param do_rerender fun(buf: integer, prompt_text: string|nil)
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
          local prompt_text = nil
          if api.nvim_buf_is_valid(buf) then
            local current_count = api.nvim_buf_line_count(buf)
            prompt_text = (current_count == #auth + 1) and M.read(buf) or ""
          end
          do_rerender(buf, prompt_text)
          if api.nvim_buf_is_valid(buf) then
            local n = api.nvim_buf_line_count(buf)
            for _, win in ipairs(api.nvim_list_wins()) do
              if api.nvim_win_get_buf(win) == buf then
                local last = api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
                pcall(api.nvim_win_set_cursor, win, { n, #last })
              end
            end
          end
          reverting = false
        end)
        return
      end
    end,
  })

  return { reverting = function() return reverting end }
end

return M
