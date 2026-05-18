--- Fetch scheduler + lazy/viewport-aware policy for the variables view.
---
--- Sections 5 (session-event handler), 6 (fetch scheduler), 7 (lazy
--- variables), and 8 (paging) all live here. This scaffold implements only
--- the minimum surface required by section 4 lifecycle tests:
---
---   - `request_initial_scopes(ctx)` — schedule one `scopes` request on the
---     next `vim.schedule` tick, stamped with the current generation.
---   - `bump_generation()` / `current_generation()` — monotonic counter.
---
--- The serial fetch queue, the window-of-interest debounce, the response
--- handler, and the stale-response rejection logic are stubbed and raise
--- "not yet implemented" if invoked.

local M = {}

local generation = 0

function M.bump_generation()
  generation = generation + 1
  return generation
end

function M.current_generation()
  return generation
end

---Schedule a single `scopes` request for `frame_id` on the next vim.schedule
---tick. The response handler is a no-op placeholder in this scaffold (section
---5 wires it to the tree model); the request is still issued so §3.4
---request-count tests pass.
---
---The DAP call is written as one expression — `require("dap").session():request(...)`
---— because the dap-isolation lint allows exactly that shape from view files
---and nothing else. Any refactor that introduces an intermediate local for the
---session handle will fail CI.
---@param frame_id integer
function M.request_initial_scopes(frame_id)
  local gen = generation
  vim.schedule(function()
    pcall(function()
      require("dap").session():request("scopes", { frameId = frame_id }, function(_err, _body)
        if gen ~= generation then return end
      end)
    end)
  end)
end

-- ─── Stubs for sections 5/6/7/8 ─────────────────────────────────────────────

function M.on_session_event(_ctx, _event)
  error("[nvim-dapper.views.variables.fetch] on_session_event: not yet implemented (section 5)", 2)
end

function M.recompute_window_of_interest(_ctx)
  error("[nvim-dapper.views.variables.fetch] recompute_window_of_interest: not yet implemented (section 6)", 2)
end

function M.expand_node(_ctx, _node)
  error("[nvim-dapper.views.variables.fetch] expand_node: not yet implemented (sections 6/7)", 2)
end

function M.load_more(_ctx, _node)
  error("[nvim-dapper.views.variables.fetch] load_more: not yet implemented (section 8)", 2)
end

function M.retry(_ctx, _node)
  error("[nvim-dapper.views.variables.fetch] retry: not yet implemented (section 9)", 2)
end

---PRIVATE. Test-only.
function M._reset()
  generation = 0
end

return M
