--- Named-action registry for the watches view.
---
--- Mirrors `nvim-dapper.views.variables.actions` verbatim in shape; the
--- watches view registers ten actions at setup (six universal from
--- `nvim-dapper.views.conventions`, one universal-but-view-local
--- `load-more`, and three view-local list-mutation actions
--- `add-watch` / `remove-watch` / `edit-watch-expression`).
---
--- Handlers run synchronously on the main thread. The view module is
--- responsible for resolving the tree-node identity at the cursor row
--- before invoking the handler; `_set_node_resolver` installs the
--- resolver at setup time.

local M = {}

---@type table<string, fun(ctx: table, node: table|nil)>
local handlers = {}

---@type fun(ctx: table): table|nil
local node_resolver = function(_ctx) return nil end

---@param name string
---@param handler fun(ctx: table, node: table|nil)
function M.action(name, handler)
  if type(name) ~= "string" or name == "" then
    error("[nvim-dapper.views.watches.actions] action: name must be a non-empty string", 2)
  end
  if type(handler) ~= "function" then
    error("[nvim-dapper.views.watches.actions] action: handler must be a function", 2)
  end
  handlers[name] = handler
end

---@param name string
---@param ctx table
---@param explicit_node table|nil
function M.dispatch(name, ctx, explicit_node)
  local h = handlers[name]
  if not h then
    error(string.format(
      "[nvim-dapper.views.watches.actions] dispatch: unknown action %q (registered: %s)",
      tostring(name), table.concat(M.list_actions(), ", ")
    ), 2)
  end
  local node = explicit_node
  if node == nil then node = node_resolver(ctx or {}) end
  return h(ctx, node)
end

---@return string[]  sorted alphabetically for stable assertions
function M.list_actions()
  local out = {}
  for k in pairs(handlers) do out[#out + 1] = k end
  table.sort(out)
  return out
end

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
