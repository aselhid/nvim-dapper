--- Console view for the nvim-dapper main panel.
---
--- Renders DAP `OUTPUT` events and `evaluate`-driven REPL transcript entries
--- in one chronological scroll region with a pinned `> ` prompt at the last
--- line. Replaces the retired `output` and `repl` views.
---
--- Registers with the main panel as view id "console" (name "Console",
--- filetype "dapper-console").

local api = vim.api

local conventions = require("nvim-dapper.views.conventions")
local entries_mod = require("nvim-dapper.views.console.entries")
local fetch       = require("nvim-dapper.views.console.fetch")
local prompt_mod  = require("nvim-dapper.views.console.prompt")
local tree        = require("nvim-dapper.views.console.tree")

local SUBSCRIBER_ID = "console-view"
local CONCERN_NAME  = "console-view"
local VIEW_ID       = "console"
local VIEW_NAME     = "Console"

local M = {}

-- ─── Lazy module accessors ──────────────────────────────────────────────────

local function get_panel()   return require("nvim-dapper.panel.main") end
local function get_session() return require("nvim-dapper.session") end
local function get_pool()    return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  max_entries        = 500,
  clear_on_terminate = false,
  debounce_ms        = 16,
  show_categories    = {
    stdout    = true,
    stderr    = true,
    console   = true,
    telemetry = false,
  },
  page_size          = 100,
  history_size       = 100,
}

local CONFIG_VALIDATORS = {
  max_entries        = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  clear_on_terminate = function(v) return type(v) == "boolean" end,
  debounce_ms        = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  page_size          = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  history_size       = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  show_categories    = function(v)
    if type(v) ~= "table" then return false end
    local known = { stdout = true, stderr = true, console = true, telemetry = true }
    for key, val in pairs(v) do
      if not known[key] then
        error(string.format(
          "[nvim-dapper.views.console] setup: unknown show_categories key %q (valid keys: stdout, stderr, console, telemetry)",
          tostring(key)
        ), 4)
      end
      if type(val) ~= "boolean" then return false end
    end
    return true
  end,
}

local LEGACY_KEYS = {
  max_lines              = "max_entries",
  max_transcript_entries = "max_entries",
}

local config = vim.deepcopy(CONFIG_DEFAULTS)
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.console] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if LEGACY_KEYS[k] then
      error(string.format(
        "[nvim-dapper.views.console] setup: option %q was renamed to %q in the output+repl→console merge",
        k, LEGACY_KEYS[k]
      ), 3)
    end
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.console] setup: unknown option %q (valid keys: %s)",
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
        "[nvim-dapper.views.console] setup: invalid value for %q: %s",
        k, tostring(v)
      ), 3)
    end
    resolved[k] = v
  end
  if opts.show_categories then
    local merged = vim.deepcopy(CONFIG_DEFAULTS.show_categories)
    for cat, val in pairs(opts.show_categories) do merged[cat] = val end
    resolved.show_categories = merged
  end
  config = resolved
end

-- ─── Per-view runtime state ─────────────────────────────────────────────────

local namespace          = nil
local subscribed         = false
local registered         = false
local source_win_candidate = nil
local guard_augroup      = nil
local current_buf        = nil
local last_row_meta      = {}

-- ─── Named-action registry ──────────────────────────────────────────────────

local handlers = {}

local function action(name, handler)
  if type(name) ~= "string" or name == "" then
    error("[nvim-dapper.views.console] action: name must be a non-empty string", 2)
  end
  handlers[name] = handler
end

local function dispatch(name, ctx, explicit_node)
  local h = handlers[name]
  if not h then
    error(string.format(
      "[nvim-dapper.views.console] dispatch: unknown action %q (registered: %s)",
      tostring(name), table.concat(M.list_actions(), ", ")
    ), 2)
  end
  return h(ctx, explicit_node)
end

function M.action(name, handler)         return action(name, handler) end
function M.dispatch(name, ctx, node)     return dispatch(name, ctx, node) end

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
  return prompt_mod.read(buf)
end

local function do_rerender(buf, prompt_text)
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  if namespace == nil then return end
  local state = fetch.snapshot()
  local pt    = prompt_text
  if pt == nil then pt = prompt_mod.read(buf) end
  local out   = tree.render(buf, namespace, state, pt)
  last_row_meta = out.row_meta or {}
end

local function get_transcript_lines()
  return tree.transcript_lines(fetch.snapshot())
end

local function row_meta_at(buf, win)
  if not (buf and api.nvim_buf_is_valid(buf)) then return nil end
  if not (win and api.nvim_win_is_valid(win)) then return nil end
  local row = api.nvim_win_get_cursor(win)[1]
  return last_row_meta[row]
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  current_buf = buf

  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "console", keymaps_opt)

  fetch._inject({
    panel   = get_panel(),
    session = get_session(),
    config  = config,
  })

  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      fetch.on_session_event(event)
    end)
    subscribed = true
  end

  vim.bo[buf].buftype    = "nofile"
  vim.bo[buf].bufhidden  = "hide"
  vim.bo[buf].swapfile   = false
  vim.bo[buf].modifiable = true
  vim.bo[buf].filetype   = "dapper-console"

  guard_augroup = guard_augroup
    or api.nvim_create_augroup("DapperConsoleGuard_" .. tostring(buf), { clear = true })
  api.nvim_clear_autocmds({ group = guard_augroup })
  prompt_mod.install_guard(buf, guard_augroup, get_transcript_lines, do_rerender)

  -- Initial prompt-state derivation.
  local sess = get_session()
  if sess.current_session() == nil then
    fetch._set_prompt_state("no-session")
  elseif not sess.is_paused() then
    fetch._set_prompt_state("running")
  else
    fetch._set_prompt_state("active")
  end
  local out = tree.render(buf, namespace, fetch.snapshot(), "")
  last_row_meta = out.row_meta or {}
end

local function on_unmount(_buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  if guard_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = guard_augroup })
  end
  fetch._clear_refs()
  if namespace ~= nil then
    get_pool().clear(CONCERN_NAME)
  end
  namespace   = nil
  current_buf = nil
  last_row_meta = {}
end

local function on_focus(buf, ctx)
  current_buf = buf
  local panel_win = ctx and ctx.win
  local prev_win  = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0
     and prev_win ~= panel_win
     and api.nvim_win_is_valid(prev_win)
     and api.nvim_win_get_tabpage(prev_win) == api.nvim_win_get_tabpage(panel_win or 0)
  then
    source_win_candidate = prev_win
  end
  if panel_win and api.nvim_win_is_valid(panel_win) and api.nvim_buf_is_valid(buf) then
    local count = api.nvim_buf_line_count(buf)
    local line  = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
    pcall(api.nvim_win_set_cursor, panel_win, { count, #line })
  end
end

local function on_blur(_buf, _ctx)
  if current_buf and api.nvim_buf_is_valid(current_buf) then
    local count = api.nvim_buf_line_count(current_buf)
    local last  = api.nvim_buf_get_lines(current_buf, count - 1, count, false)[1] or ""
    if not prompt_mod.is_placeholder_line(last) then
      fetch.set_prompt_text(prompt_mod.read(current_buf))
    end
  end
end

local function render(buf, ctx)
  assert(namespace ~= nil, "[nvim-dapper.views.console] render: namespace not allocated")
  current_buf = buf
  local state = fetch.snapshot()
  local pt    = current_prompt_text(buf)
  local out   = tree.render(buf, namespace, state, pt)
  last_row_meta = out.row_meta or {}

  if ctx and ctx.win and api.nvim_win_is_valid(ctx.win) then
    local count = api.nvim_buf_line_count(buf)
    if state.prompt_state == "active" then
      local line = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
      pcall(api.nvim_win_set_cursor, ctx.win, { count, #line })
    end
  end
end

-- ─── jump-to-source helper ──────────────────────────────────────────────────

local function open_source(ctx, path, line, col)
  local panel_win = ctx and ctx.win or 0
  local target = source_win_candidate
  if not target
     or not api.nvim_win_is_valid(target)
     or target == panel_win
     or api.nvim_win_get_tabpage(target) ~= api.nvim_win_get_tabpage(panel_win) then
    target = nil
    for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(panel_win))) do
      if w ~= panel_win then target = w; break end
    end
  end
  if target == nil then
    vim.notify("[nvim-dapper] Console: no candidate source window", vim.log.levels.INFO)
    return
  end
  api.nvim_set_current_win(target)
  vim.cmd("keepalt edit " .. vim.fn.fnameescape(path))
  pcall(api.nvim_win_set_cursor, target, { line or 1, math.max(0, (col or 1) - 1) })
end

-- ─── Action handlers ────────────────────────────────────────────────────────

local function register_actions()
  action("expand", function(_ctx, node)
    if node == nil then return end
    local eid = node.__entry_id
    local ref = node.variablesReference
    if type(ref) ~= "number" or ref <= 0 or eid == nil then return end
    fetch.expand_node(eid, ref, node.indexedVariables)
  end)

  action("collapse", function(_ctx, node)
    if node == nil then return end
    local eid = node.__entry_id
    local ref = node.variablesReference
    if type(ref) ~= "number" or ref <= 0 or eid == nil then return end
    fetch.collapse_node(eid, ref)
  end)

  action("expand-all-children",   function(_ctx, node) fetch.expand_all_children(node)   end)
  action("collapse-all-children", function(_ctx, node) fetch.collapse_all_children(node) end)

  action("jump-to-source", function(ctx, node)
    -- Explicit node from a caller (variables-tree composition) takes priority.
    if node ~= nil then
      if node.__entry_root or node.__is_prompt then
        vim.notify("[nvim-dapper] Console: entry expressions have no source location", vim.log.levels.INFO)
        return
      end
      local src  = node.source and type(node.source.path) == "string" and node.source.path or nil
      if src == nil then
        vim.notify("[nvim-dapper] Console: no source location available", vim.log.levels.INFO)
        return
      end
      return open_source(ctx, src, node.line or 1, node.column or 1)
    end
    -- Else: read from the row under the cursor.
    local buf = current_buf
    local meta = row_meta_at(buf, ctx and ctx.win or nil)
    if meta == nil then return end
    if meta.kind == "output" then
      local e = meta.entry
      if e and e.source and type(e.source.path) == "string" then
        return open_source(ctx, e.source.path, e.line or 1, e.column or 1)
      end
      vim.notify("[nvim-dapper] Console: no source location for this line", vim.log.levels.INFO)
      return
    end
    if meta.kind == "prompt"
       or meta.kind == "repl-echo"
       or meta.kind == "repl-value"
       or meta.kind == "repl-root"
       or meta.kind == "repl-error"
       or meta.kind == "repl-loading"
       or meta.kind == "empty" then
      vim.notify("[nvim-dapper] Console: no source location for this row", vim.log.levels.INFO)
      return
    end
    -- repl-child: no node provided means we have no var data here; treat as
    -- "no source available" rather than navigating arbitrarily.
    vim.notify("[nvim-dapper] Console: no source location available", vim.log.levels.INFO)
  end)

  action("retry", function(_ctx, node)
    if node == nil then return end
    fetch.retry(node.__entry_id, node.__retry_ref)
  end)

  action("load-more", function(_ctx, node)
    if node == nil then return end
    fetch.load_more(node.__entry_id, node.variablesReference)
  end)

  action("submit", function(_ctx, _node)
    local buf = current_buf
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local expr = prompt_mod.read(buf)
    if vim.trim(expr) == "" then return end
    local eid = fetch.submit(expr)
    if eid == nil then return end
    fetch.history_push(expr)
    fetch.reset_history_ptr()
    -- Atomic re-render with cleared prompt.
    vim.bo[buf].modifiable = true
    local out = tree.render(buf, namespace, fetch.snapshot(), "")
    last_row_meta = out.row_meta or {}
  end)

  action("prompt-backspace", function(ctx, _node)
    local bs = api.nvim_replace_termcodes("<BS>", true, false, true)
    local win = ctx and ctx.win or api.nvim_get_current_win()
    local buf = current_buf
    if not (buf and api.nvim_buf_is_valid(buf)) then return bs end
    if not (win and api.nvim_win_is_valid(win)) then return bs end
    if api.nvim_win_get_buf(win) ~= buf then return bs end

    local state = fetch.snapshot()
    if state.prompt_state ~= "active" then return bs end

    local row, col = unpack(api.nvim_win_get_cursor(win))
    local prompt_row = api.nvim_buf_line_count(buf)
    if row == prompt_row and col == 0 then
      return ""
    end
    return bs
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

  action("clear-console", function(_ctx, _node)
    fetch.clear_console()
    local buf = current_buf
    if buf and api.nvim_buf_is_valid(buf) and namespace ~= nil then
      local pt = prompt_mod.read(buf)
      local out = tree.render(buf, namespace, fetch.snapshot(), pt)
      last_row_meta = out.row_meta or {}
    end
  end)
end

-- ─── Highlight groups ───────────────────────────────────────────────────────

local function define_highlights()
  api.nvim_set_hl(0, "DapperOutputStdout",    { default = true, link = "Normal" })
  api.nvim_set_hl(0, "DapperOutputStderr",    { default = true, link = "DiagnosticError" })
  api.nvim_set_hl(0, "DapperOutputConsole",   { default = true, link = "Comment" })
  api.nvim_set_hl(0, "DapperOutputTelemetry", { default = true, link = "NonText" })
end

-- ─── Public API ─────────────────────────────────────────────────────────────

function M.setup(opts)
  opts = opts or {}
  if opts.keymaps ~= nil then
    keymaps_opt = opts.keymaps
    opts = vim.tbl_extend("force", {}, opts)
    opts.keymaps = nil
  end
  validate_and_apply_opts(opts)
  define_highlights()

  if not registered then
    register_actions()
    get_panel().register_view({
      id         = VIEW_ID,
      name       = VIEW_NAME,
      pane       = "right",
      render     = render,
      on_mount   = on_mount,
      on_unmount = on_unmount,
      on_focus   = on_focus,
      on_blur    = on_blur,
    })
    registered = true
  end
end

function M.config() return vim.deepcopy(config) end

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
  namespace = nil
  source_win_candidate = nil
  current_buf = nil
  last_row_meta = {}
  registered = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

M._conventions = conventions

return M
