-- Test helper: filter out `breakpoint` events from session-manager event
-- streams. The session manager dispatches a `breakpoint` event right after
-- `session_started` to seed the breakpoints-view; tests whose subject is
-- subscriber lifecycle, view-fanout ordering, or non-breakpoint event flow
-- need to ignore that seed event so their assertions remain stable. See
-- breakpoints_spec.lua for tests that DO care about the breakpoint stream.

local M = {}

---Wrap an event handler so that any invocation whose arguments contain
---an event table with `kind == "breakpoint"` is silently dropped.
---Works for both 1-arg subscribe handlers (`function(ev) ... end`) and
---panel-view 3-arg `on_session_event` handlers (`function(buf, ev, ...)`).
---@param handler fun(...)
---@return fun(...)
function M.skip_bp(handler)
  return function(...)
    local n = select("#", ...)
    for i = 1, n do
      local a = select(i, ...)
      if type(a) == "table" and a.kind == "breakpoint" then return end
    end
    return handler(...)
  end
end

---Extract event `kind` strings from a recorded-events array, omitting
---`breakpoint` entries.
---@param recorded { kind: string }[]
---@return string[]
function M.kinds(recorded)
  local out = {}
  for _, e in ipairs(recorded) do
    if e.kind ~= "breakpoint" then out[#out + 1] = e.kind end
  end
  return out
end

return M
