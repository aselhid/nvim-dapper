--- Prompt-line read/write helpers and TextChanged guard for the REPL view.
---
--- The REPL buffer is `modifiable = true` (the prompt must be editable).
--- This module protects the transcript region (all lines above the last)
--- via a TextChanged / TextChangedI autocmd that re-renders the buffer from
--- authoritative state when a non-prompt line diverges.
---
--- Per conventions `editable_region`:
---   mechanism     = "TextChanged-guard"
---   modifiable    = true
---   recursion_guard = "reverting-flag"
---   schedule_via  = "vim.schedule"

local api = vim.api
local M = {}

local GLYPH = "> "

-- ─── Prompt read / write ────────────────────────────────────────────────────

---Return the text typed after `> ` on the buffer's last line, trimmed.
---@param buf integer
---@return string
function M.read(buf)
  if not api.nvim_buf_is_valid(buf) then return "" end
  local count = api.nvim_buf_line_count(buf)
  local line = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
  if line:sub(1, #GLYPH) == GLYPH then
    return vim.trim(line:sub(#GLYPH + 1))
  end
  return vim.trim(line)
end

---Replace the buffer's last line with `> ` in one nvim_buf_set_lines call.
---@param buf integer
function M.clear(buf)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { GLYPH })
end

---Replace the text after `> ` on the buffer's last line (for history recall).
---@param buf integer
---@param text string
function M.set(buf, text)
  if not api.nvim_buf_is_valid(buf) then return end
  local count = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, count - 1, count, false, { GLYPH .. (text or "") })
end

---Return the raw prompt glyph so callers can build the prompt line.
---@return string
function M.glyph() return GLYPH end

-- ─── TextChanged guard ──────────────────────────────────────────────────────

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
---@return { reverting: fun():boolean }  introspection handle for tests
function M.install_guard(buf, augroup, get_transcript_lines, do_rerender)
  local reverting = false

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group  = augroup,
    buffer = buf,
    callback = function()
      if reverting then return end
      if not api.nvim_buf_is_valid(buf) then return end
      local count = api.nvim_buf_line_count(buf)
      -- Lines 0..(count-2) are the transcript; line (count-1) is the prompt.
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
      -- Guard the prompt prefix: restore "> " if the user deleted into it.
      local pline = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
      if pline:sub(1, #GLYPH) ~= GLYPH then
        reverting = true
        vim.schedule(function()
          if api.nvim_buf_is_valid(buf) then
            local n   = api.nvim_buf_line_count(buf)
            local cur = api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
            -- Strip any partial glyph chars left at the front, recover user text.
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
