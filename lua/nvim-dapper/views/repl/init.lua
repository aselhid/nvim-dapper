--- REPL view for the nvim-dapper main panel.
---
--- Renders a two-region buffer: an append-only transcript of submitted
--- expressions and their results, followed by a single-line in-buffer
--- `> ` prompt. Registers with the main panel as view id "repl".
---
--- See `openspec/changes/add-repl-view/` for the full spec and design.
---
--- Sections in tasks.md:
---   1.  Scaffolding & lint surface     (this file + siblings)
---   2.  Prompt module & TextChanged    → prompt.lua
---   3.  Named-action surface           (this file)
---   4.  Panel registration & lifecycle (this file)
---   5.  Session-event handler          → fetch.lua
---   6.  Submission pipeline            → fetch.lua
---   7.  Result rendering & tree        → tree.lua
---   8.  Per-entry loading & atomic     → tree.lua
---   9.  Paged child fetching           → fetch.lua, tree.lua
---  10.  History recall                 → fetch.lua (this file wires actions)
---  11.  Transcript bounding            → fetch.lua
---  12.  Jump-to-source                 (this file)
---  13.  Configuration & reset hook     (this file)
---  14.  End-to-end & §3.4             → tests/views/repl/

local api = vim.api

local conventions = require("nvim-dapper.views.conventions")
local fetch       = require("nvim-dapper.views.repl.fetch")
local prompt_mod  = require("nvim-dapper.views.repl.prompt")
local tree        = require("nvim-dapper.views.repl.tree")

local SUBSCRIBER_ID = "repl-view"
local CONCERN_NAME  = "repl-view"
local VIEW_ID       = "repl"
local VIEW_NAME     = "REPL"

local M = {}

-- ─── Lazy module accessors ──────────────────────────────────────────────────

local function get_panel()   return require("nvim-dapper.panel.main") end
local function get_session() return require("nvim-dapper.session") end
local function get_pool()    return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  page_size              = 100,
  max_transcript_entries = 500,
  history_size           = 100,
  debounce_ms            = 16,
  clear_on_terminate     = false,
}

local CONFIG_VALIDATORS = {
  page_size              = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  max_transcript_entries = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  history_size           = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  debounce_ms            = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  clear_on_terminate     = function(v) return type(v) == "boolean" end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

-- User-supplied keymap overrides for this view; pulled off `opts.keymaps`
-- in `M.setup` and consumed by `on_mount`.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.repl] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.repl] setup: unknown option %q (valid keys: %s)",
        tostring(k),
        table.concat(vim.tbl_keys(CONFIG_DEFAULTS), ", ")
      ), 3)
    end
  end
  local resolved = vim.deepcopy(CONFIG_DEFAULTS)
  for k, default in pairs(CONFIG_DEFAULTS) do
    local v = opts[k]
    if v == nil then v = default end
    if not CONFIG_VALIDATORS[k](v) then
      error(string.format(
        "[nvim-dapper.views.repl] setup: invalid value for %q: %s",
        k, tostring(v)
      ), 3)
    end
    resolved[k] = v
  end
  config = resolved
end

-- ─── Per-view runtime state ─────────────────────────────────────────────────

local namespace          = nil
local subscribed         = false
local registered         = false
local source_win_candidate = nil
local guard_handle       = nil
local guard_augroup      = nil
local current_buf        = nil   -- buffer the view is currently mounted in

-- ─── Named-action registry ──────────────────────────────────────────────────

local handlers = {}

local function action(name, handler)
  if type(name) ~= "string" or name == "" then
    error("[nvim-dapper.views.repl] action: name must be a non-empty string", 2)
  end
  handlers[name] = handler
end

local function dispatch(name, ctx, explicit_node)
  local h = handlers[name]
  if not h then
    error(string.format(
      "[nvim-dapper.views.repl] dispatch: unknown action %q (registered: %s)",
      tostring(name), table.concat(M.list_actions(), ", ")
    ), 2)
  end
  return h(ctx, explicit_node)
end

function M.action(name, handler)  return action(name, handler) end
function M.dispatch(name, ctx, node) return dispatch(name, ctx, node) end

function M.list_actions()
  local out = {}
  for k in pairs(handlers) do out[#out + 1] = k end
  table.sort(out)
  return out
end

-- ─── Buffer helpers ─────────────────────────────────────────────────────────

local function current_prompt_text(buf)
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return fetch.snapshot().prompt_text or ""
  end
  -- If the buffer's last line is a disabled-state placeholder (e.g.
  -- "> (no active session)" / "> (session running)") it is NOT user input —
  -- it was written by a previous render while prompt_state was disabled.
  -- Treat it as empty so a transition back to "active" does not re-embed
  -- the placeholder text as the new prompt's content.
  local count = api.nvim_buf_line_count(buf)
  local last  = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
  if tree.is_placeholder_line(last) then
    return fetch.snapshot().prompt_text or ""
  end
  return prompt_mod.read(buf)
end

local function do_rerender(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  if namespace == nil then return end
  local state = fetch.snapshot()
  local pt    = prompt_mod.read(buf)
  tree.render(buf, namespace, state, pt)
end

local function get_transcript_lines()
  return tree.transcript_lines(fetch.snapshot())
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  current_buf = buf

  -- 1. Pool namespace.
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "repl", keymaps_opt)

  -- 2. Inject references into fetch.
  fetch._inject({
    panel   = get_panel(),
    session = get_session(),
    config  = config,
  })

  -- 3. Subscribe (re-subscribe on remount).
  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      fetch.on_session_event(event)
    end)
    subscribed = true
  end

  -- 4. Set buffer options.
  vim.bo[buf].buftype   = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile  = false
  vim.bo[buf].modifiable = true
  vim.bo[buf].filetype   = "dapper-repl"

  -- 5. Install TextChanged guard.
  guard_augroup = guard_augroup
    or api.nvim_create_augroup("DapperReplGuard_" .. tostring(buf), { clear = true })
  api.nvim_clear_autocmds({ group = guard_augroup })
  guard_handle = prompt_mod.install_guard(
    buf, guard_augroup,
    get_transcript_lines,
    do_rerender
  )

  -- 6. Initial render.
  local state = fetch.snapshot()
  local sess  = get_session()
  if sess.current_session() == nil then
    fetch._set_prompt_state("no-session")
  elseif not sess.is_paused() then
    fetch._set_prompt_state("running")
  else
    fetch._set_prompt_state("active")
  end
  tree.render(buf, namespace, fetch.snapshot(), "")
end

local function on_unmount(buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  if guard_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = guard_augroup })
  end
  fetch._clear_refs()
  get_pool().clear(CONCERN_NAME)
  namespace = nil
  current_buf = nil
  guard_handle = nil
end

local function on_focus(buf, ctx)
  current_buf = buf
  local panel_win = ctx and ctx.win
  local prev_win = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0
     and prev_win ~= panel_win
     and api.nvim_win_is_valid(prev_win)
     and api.nvim_win_get_tabpage(prev_win) == api.nvim_win_get_tabpage(panel_win or 0)
  then
    source_win_candidate = prev_win
  end

  -- Position cursor at end of prompt line.
  if panel_win and api.nvim_win_is_valid(panel_win) and api.nvim_buf_is_valid(buf) then
    local count = api.nvim_buf_line_count(buf)
    local line  = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or "> "
    pcall(api.nvim_win_set_cursor, panel_win, { count, #line })
  end
end

local function on_blur(_buf, _ctx)
  -- Preserve the prompt text in state so it survives focus/blur — but never
  -- capture a disabled-state placeholder line as the user's draft, otherwise
  -- a later transition back to "active" would re-emit it as the new prompt.
  if current_buf and api.nvim_buf_is_valid(current_buf) then
    local count = api.nvim_buf_line_count(current_buf)
    local last  = api.nvim_buf_get_lines(current_buf, count - 1, count, false)[1] or ""
    if not tree.is_placeholder_line(last) then
      fetch.set_prompt_text(prompt_mod.read(current_buf))
    end
  end
end

-- ─── Render callback invoked by the panel ───────────────────────────────────

local function render(buf, ctx)
  assert(namespace ~= nil, "[nvim-dapper.views.repl] render: namespace not allocated")
  current_buf = buf
  local state = fetch.snapshot()
  local pt = current_prompt_text(buf)
  tree.render(buf, namespace, state, pt)

  if ctx and ctx.win and api.nvim_win_is_valid(ctx.win) then
    -- Keep cursor at prompt line.
    local count = api.nvim_buf_line_count(buf)
    local state2 = fetch.snapshot()
    if state2.prompt_state == "active" then
      local line = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or "> "
      pcall(api.nvim_win_set_cursor, ctx.win, { count, #line })
    end
  end
end

-- ─── Action handlers ────────────────────────────────────────────────────────

local function register_actions()
  -- Universal tree actions.
  action("expand", function(_ctx, node)
    if node == nil then return end
    local entry_id = node.__entry_id
    local ref      = node.variablesReference
    if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
    fetch.expand_node(entry_id, ref, node.indexedVariables)
  end)

  action("collapse", function(_ctx, node)
    if node == nil then return end
    local entry_id = node.__entry_id
    local ref      = node.variablesReference
    if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
    fetch.collapse_node(entry_id, ref)
  end)

  action("expand-all-children",   function(_ctx, node) fetch.expand_all_children(node)   end)
  action("collapse-all-children", function(_ctx, node) fetch.collapse_all_children(node) end)

  action("jump-to-source", function(ctx, node)
    if node == nil then
      -- Prompt line or entry root.
      vim.notify("[nvim-dapper] REPL: no source location for this row", vim.log.levels.INFO)
      return
    end
    if node.__entry_root or node.__is_prompt then
      vim.notify("[nvim-dapper] REPL: entry expressions have no source location", vim.log.levels.INFO)
      return
    end
    -- Child variable row: use conventions fallback order.
    local src  = node.source and type(node.source.path) == "string" and node.source.path or nil
    local line = node.line   or 1
    local col  = node.column or 1
    if src == nil then
      vim.notify("[nvim-dapper] REPL: no source location available", vim.log.levels.INFO)
      return
    end
    local panel_win = ctx and ctx.win or 0
    local target = source_win_candidate
    if not target
       or not api.nvim_win_is_valid(target)
       or target == panel_win
       or api.nvim_win_get_tabpage(target) ~= api.nvim_win_get_tabpage(panel_win)
    then
      target = nil
      for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(panel_win))) do
        if w ~= panel_win then target = w; break end
      end
    end
    if target == nil then
      vim.notify("[nvim-dapper] REPL: no candidate source window", vim.log.levels.INFO)
      return
    end
    api.nvim_set_current_win(target)
    vim.cmd("keepalt edit " .. vim.fn.fnameescape(src))
    pcall(api.nvim_win_set_cursor, target, { line, math.max(0, col - 1) })
  end)

  action("retry", function(_ctx, node)
    if node == nil then return end
    fetch.retry(node.__entry_id, node.__retry_ref)
  end)

  action("load-more", function(_ctx, node)
    if node == nil then return end
    fetch.load_more(node.__entry_id, node.variablesReference)
  end)

  -- REPL-specific actions.
  action("submit", function(_ctx, _node)
    local buf = current_buf
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local expr = prompt_mod.read(buf)
    if vim.trim(expr) == "" then return end

    local entry_id = fetch.submit(expr)
    if entry_id == nil then return end  -- no-op (notified inside submit)

    -- Push history and reset pointer.
    fetch.history_push(expr)
    fetch.reset_history_ptr()

    -- Atomic single-call: append echoed line + loading line + clear prompt.
    local state = fetch.snapshot()
    vim.bo[buf].modifiable = true
    tree.render(buf, namespace, state, "")
  end)

  action("recall-previous", function(_ctx, _node)
    local buf = current_buf
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local text = fetch.recall_previous()
    if text == nil then text = "" end
    prompt_mod.set(buf, text)
  end)

  action("recall-next", function(_ctx, _node)
    local buf = current_buf
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local text = fetch.recall_next()
    if text == nil then text = "" end
    prompt_mod.set(buf, text)
  end)

  action("clear-transcript", function(_ctx, _node)
    fetch.clear_transcript()
    -- Redraw preserves prompt text but does NOT clear it (D9).
    local buf = current_buf
    if buf and api.nvim_buf_is_valid(buf) and namespace ~= nil then
      local pt = prompt_mod.read(buf)
      tree.render(buf, namespace, fetch.snapshot(), pt)
    end
  end)
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}
  if opts.keymaps ~= nil then
    keymaps_opt = opts.keymaps
    opts = vim.tbl_extend("force", {}, opts)
    opts.keymaps = nil
  end
  validate_and_apply_opts(opts)

  if not registered then
    register_actions()
    get_panel().register_view({
      id         = VIEW_ID,
      name       = VIEW_NAME,
      render     = render,
      on_mount   = on_mount,
      on_unmount = on_unmount,
      on_focus   = on_focus,
      on_blur    = on_blur,
    })
    registered = true
  end
end

function M.config()
  return vim.deepcopy(config)
end

---PRIVATE. Test-only.
function M._reset()
  if subscribed then
    pcall(function() get_session().unsubscribe(SUBSCRIBER_ID) end)
    subscribed = false
  end
  pcall(function() get_pool().clear(CONCERN_NAME) end)
  if guard_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = guard_augroup })
    guard_augroup = nil
  end
  fetch._reset()
  handlers = {}
  keymaps_opt = nil
  namespace         = nil
  source_win_candidate = nil
  guard_handle      = nil
  current_buf       = nil
  registered        = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

return M
