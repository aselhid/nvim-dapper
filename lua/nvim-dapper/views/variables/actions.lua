--- Named-action registry for the variables view.
---
--- `view.action(name, handler)`  — register or replace a handler.
--- `view.dispatch(name, ctx)`    — invoke a registered handler with (ctx, node)
---                                 where `node` is resolved from the cursor row.
--- `view.list_actions()`         — return a fresh list of registered names.
---
--- Handlers run synchronously on the main thread. The view module is
--- responsible for resolving the tree-node identity at the cursor row before
--- invoking the handler; for this scaffold the resolver is a stub returning
--- nil (sections 5+ replace it with the real tree lookup).

local M = {}

---@type table<string, fun(ctx: table, node: table|nil)>
local handlers = {}

---@type fun(ctx: table): table|nil
local node_resolver = function(_ctx) return nil end

---@param name string
---@param handler fun(ctx: table, node: table|nil)
function M.action(name, handler)
  if type(name) ~= "string" or name == "" then
    error("[nvim-dapper.views.variables.actions] action: name must be a non-empty string", 2)
  end
  if type(handler) ~= "function" then
    error("[nvim-dapper.views.variables.actions] action: handler must be a function", 2)
  end
  handlers[name] = handler
end

---@param name string
---@param ctx table
function M.dispatch(name, ctx)
  local h = handlers[name]
  if not h then
    error(string.format(
      "[nvim-dapper.views.variables.actions] dispatch: unknown action %q (registered: %s)",
      tostring(name), table.concat(M.list_actions(), ", ")
    ), 2)
  end
  local node = node_resolver(ctx)
  return h(ctx, node)
end

---Return a fresh list of registered action names, sorted alphabetically.
---Order is alphabetical (not registration order) so tests can assert
---against a stable result without forcing any particular setup sequence.
---@return string[]
function M.list_actions()
  local out = {}
  for k in pairs(handlers) do out[#out + 1] = k end
  table.sort(out)
  return out
end

---Install the resolver used by `dispatch` to compute the node from the cursor.
---The view module wires this once at setup; tests may override.
---@param fn fun(ctx: table): table|nil
function M._set_node_resolver(fn)
  assert(type(fn) == "function", "node_resolver must be a function")
  node_resolver = fn
end

---PRIVATE. Test-only.
function M._reset()
  handlers = {}
  node_resolver = function(_ctx) return nil end
end

return M
