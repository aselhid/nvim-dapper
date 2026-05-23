--- Inline-values view for nvim-dapper.
---
--- Subscribes to the session manager, fetches scopes/variables for the
--- focused frame on `stopped`, and renders value annotations as `virt_text`
--- extmarks at the eol of matching source buffers while the debugger is paused.
---
--- Annotations are cleared on `continued`, `session_terminated`,
--- `adapter_failed`, and `attach_failed` events. They are re-populated on
--- the next `stopped`, `frame_changed`, or `focus_changed` event.
---
--- One extmark namespace is allocated via the central pool under concern name
--- `"inline-values"`. The namespace is shared across all annotated source
--- buffers and cleared via `pool.clear("inline-values")`.
---
--- Public API:
---   setup(opts)  -- call once from plugin init; idempotent
---   _reset()     -- test-harness reset; restores initial state
---
--- See `openspec/changes/add-inline-virtual-text-values/` for spec and design.

local api = vim.api

require("nvim-dapper.views.conventions")  -- installs highlight defaults (side effect)

local SUBSCRIBER_ID = "inline-values"
local CONCERN_NAME  = "inline-values"
local AUGROUP_NAME  = "nvim_dapper_inline_values"

local M = {}

-- ─── Lazy module accessors ──────────────────────────────────────────────────

local function get_session() return require("nvim-dapper.session") end
local function get_pool()    return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  enabled   = true,
  max_vars  = 50,
  max_lines = 10000,
}

local CONFIG_VALIDATORS = {
  enabled   = function(v) return type(v) == "boolean" end,
  max_vars  = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  max_lines = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.inline_values] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.inline_values] setup: unknown option %q (valid keys: enabled, max_vars, max_lines)",
        tostring(k)
      ), 3)
    end
  end
  local resolved = vim.deepcopy(CONFIG_DEFAULTS)
  for k, default in pairs(CONFIG_DEFAULTS) do
    local v = opts[k]
    if v == nil then v = default end
    if not CONFIG_VALIDATORS[k](v) then
      error(string.format(
        "[nvim-dapper.views.inline_values] setup: invalid value for %q: %s",
        k, tostring(v)
      ), 3)
    end
    resolved[k] = v
  end
  config = resolved
end

-- ─── State ──────────────────────────────────────────────────────────────────

---@type dapper.Namespace|nil
local namespace = nil

---@type boolean
local subscribed = false

---@type integer  monotonic staleness guard
local generation = 0

---@type integer|nil
local augroup = nil

---@type table|nil
local pending_context = nil

---@type string|nil
local scheduled_refresh_key = nil

-- ─── Namespace management ───────────────────────────────────────────────────

local function ensure_namespace()
  if namespace ~= nil then return end
  namespace = get_pool().concern(CONCERN_NAME)
end

-- ─── Type-aware value highlight ─────────────────────────────────────────────

local TYPE_HIGHLIGHTS = {
  number   = "DapperVariablesNumber",
  integer  = "DapperVariablesNumber",
  float    = "DapperVariablesNumber",
  double   = "DapperVariablesNumber",
  boolean  = "DapperVariablesBoolean",
  bool     = "DapperVariablesBoolean",
  string   = "DapperVariablesString",
  ["function"] = "DapperVariablesFunction",
  closure  = "DapperVariablesFunction",
  ["nil"]  = "DapperVariablesNullish",
  null     = "DapperVariablesNullish",
  undefined = "DapperVariablesNullish",
}

local function value_hl(var_type)
  if type(var_type) ~= "string" or var_type == "" then
    return "DapperVariablesObject"
  end
  return TYPE_HIGHLIGHTS[var_type:lower()] or "DapperVariablesObject"
end

-- ─── Source-buffer matching ─────────────────────────────────────────────────

local function normalize_path(path)
  if type(path) ~= "string" or path == "" then return nil end
  return vim.fn.resolve(vim.fn.fnamemodify(path, ":p"))
end

local function buffer_matches_path(buf, norm_source)
  if not norm_source or not api.nvim_buf_is_valid(buf) then return false end
  local bname = api.nvim_buf_get_name(buf)
  if bname == "" then return false end
  local ok, listed = pcall(api.nvim_get_option_value, "buflisted", { buf = buf })
  if not ok or not listed then return false end
  return normalize_path(bname) == norm_source
end

local function matching_listed_buffers(norm_source)
  local matching_bufs = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if buffer_matches_path(buf, norm_source) then
      matching_bufs[#matching_bufs + 1] = buf
    end
  end
  return matching_bufs
end

local function clear_pending_context()
  pending_context = nil
  scheduled_refresh_key = nil
end

local function context_is_current(ctx)
  if not ctx or ctx.generation ~= generation then return false end
  local session = get_session()
  if not session.is_paused() then return false end
  if session.current_frame() ~= ctx.frame_id then return false end
  if ctx.session_id ~= nil and session.current_session() ~= ctx.session_id then return false end
  return true
end

-- ─── Line scanner ───────────────────────────────────────────────────────────

-- For each variable name scan `lines` for the first whole-word occurrence in
-- frame-line order: stopped line through EOF, then nearest preceding lines.
-- Returns a table keyed by 0-indexed line number, values are ordered lists of
-- variable records whose first match falls on that line.
local function scan_lines(lines, variables, frame_line)
  local line_to_vars = {}
  local start_line = 1
  if type(frame_line) == "number" and frame_line == math.floor(frame_line) then
    start_line = math.min(math.max(frame_line, 1), #lines)
  end

  for _, var in ipairs(variables) do
    local name = var.name
    if type(name) == "string" and name ~= "" then
      -- Escape any pattern magic characters in the name, then apply word boundaries.
      local escaped = name:gsub("([%(%)%.%%%+%-%*%?%[%^%$%]])", "%%%1")
      local pattern  = "%f[%w_]" .. escaped .. "%f[^%w_]"

      local function record_if_found(i)
        local line = lines[i]
        if line:find(pattern) then
          local idx = i - 1  -- convert to 0-indexed
          if line_to_vars[idx] == nil then
            line_to_vars[idx] = {}
          end
          line_to_vars[idx][#line_to_vars[idx] + 1] = var
          return true
        end
        return false
      end

      local found = false
      for i = start_line, #lines do
        if record_if_found(i) then
          found = true
          break
        end
      end
      if not found then
        for i = start_line - 1, 1, -1 do
          if record_if_found(i) then break end
        end
      end
    end
  end
  return line_to_vars
end

-- ─── Extmark placement ──────────────────────────────────────────────────────

local function place_annotations(buf, line_to_vars)
  local pool = get_pool()
  for line_0, vars in pairs(line_to_vars) do
    -- Each variable contributes "  <name>" in DapperVariablesName, " = " in
    -- DapperVariablesMeta, and "<value>" in the type-appropriate highlight.
    -- The two leading spaces on every variable serve as the inter-variable
    -- separator when multiple variables land on the same line.
    local chunks = {}
    for _, var in ipairs(vars) do
      chunks[#chunks + 1] = { "  " .. tostring(var.name), "DapperVariablesName" }
      chunks[#chunks + 1] = { " = ", "DapperVariablesMeta" }
      chunks[#chunks + 1] = { tostring(var.value or ""), value_hl(var.type) }
    end
    pool.set_extmark(namespace, buf, line_0, 0, {
      virt_text     = chunks,
      virt_text_pos = "eol",
    })
  end
end

-- ─── Annotation pipeline ────────────────────────────────────────────────────

-- Kick off the request chain for `frame_id`. All DAP calls happen inside
-- vim.schedule so the session-manager dispatch loop is never blocked. The
-- captured `gen` is checked at every async boundary; stale responses are
-- silently dropped without mutating state.
local function annotate_frame(frame_id, opts)
  opts = opts or {}
  local gen       = generation
  local max_vars  = config.max_vars
  local max_lines = config.max_lines
  local session_id = opts.session_id

  vim.schedule(function()
    if gen ~= generation then return end
    -- Step 1: stackTrace to discover the frame's source path.
    local thread_id = get_session().current_thread()
    if thread_id == nil then return end
    local ok, err = pcall(function()
      require("dap").session():request("stackTrace", {
        threadId   = thread_id,
        startFrame = 0,
        levels     = 50,
      }, function(st_err, st_body)
        if gen ~= generation then return end
        if st_err or not st_body then return end
        local source_path = nil
        local frame_line = nil
        for _, frame in ipairs(st_body.stackFrames or {}) do
          if frame.id == frame_id and frame.source then
            source_path = frame.source.path
            frame_line = frame.line
            break
          end
        end
        if source_path == nil then return end

        -- Step 2: find loaded buffers whose path matches the frame source.
        local norm_source = normalize_path(source_path)
        if norm_source == nil then return end
        local matching_bufs = matching_listed_buffers(norm_source)
        if #matching_bufs == 0 then
          if opts.remember_missing and gen == generation then
            pending_context = {
              generation  = gen,
              frame_id    = frame_id,
              session_id  = session_id or get_session().current_session(),
              thread_id   = thread_id,
              source_path = norm_source,
            }
          end
          return
        end
        pending_context = nil

        -- Step 3: scopes request.
        local ok3, err3 = pcall(function()
          require("dap").session():request("scopes", { frameId = frame_id }, function(sc_err, sc_body)
            if gen ~= generation then return end
            if sc_err or not sc_body or not sc_body.scopes then return end

            -- Collect non-expensive scope refs.
            local scope_refs = {}
            for _, scope in ipairs(sc_body.scopes) do
              if not scope.expensive
                  and type(scope.variablesReference) == "number"
                  and scope.variablesReference > 0 then
                scope_refs[#scope_refs + 1] = scope.variablesReference
              end
            end
            if #scope_refs == 0 then return end

            -- Step 4: variables requests (one per scope, parallel).
            -- Collect all variables before placing extmarks so same-line
            -- variables from different scopes are concatenated correctly.
            local all_variables = {}
            local pending       = #scope_refs

            local function on_all_done()
              if gen ~= generation then return end
              for _, buf in ipairs(matching_bufs) do
                if api.nvim_buf_is_valid(buf) then
                  local ok_place, err_place = pcall(function()
                    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
                    if #lines > max_lines then return end
                    local line_to_vars = scan_lines(lines, all_variables, frame_line)
                    place_annotations(buf, line_to_vars)
                  end)
                  if not ok_place then
                    vim.notify(
                      "[nvim-dapper.views.inline_values] place_annotations error: " .. tostring(err_place),
                      vim.log.levels.DEBUG
                    )
                  end
                end
              end
            end

            for _, var_ref in ipairs(scope_refs) do
              local ok4, err4 = pcall(function()
                require("dap").session():request("variables", {
                  variablesReference = var_ref,
                  start              = 0,
                  count              = max_vars,
                }, function(v_err, v_body)
                  if gen ~= generation then
                    pending = pending - 1
                    if pending == 0 then on_all_done() end
                    return
                  end
                  if not v_err and v_body and v_body.variables then
                    for i, v in ipairs(v_body.variables) do
                      if i > max_vars then break end
                      all_variables[#all_variables + 1] = v
                    end
                  end
                  pending = pending - 1
                  if pending == 0 then on_all_done() end
                end)
              end)
              if not ok4 then
                pending = pending - 1
                if pending == 0 then on_all_done() end
              end
            end
          end)
        end)
        if not ok3 then
          vim.notify(
            "[nvim-dapper.views.inline_values] scopes request error: " .. tostring(err3),
            vim.log.levels.DEBUG
          )
        end
      end)
    end)
    if not ok then
      vim.notify(
        "[nvim-dapper.views.inline_values] stackTrace request error: " .. tostring(err),
        vim.log.levels.DEBUG
      )
    end
  end)
end

-- ─── Buffer availability events ─────────────────────────────────────────────

local function pending_key(ctx)
  return tostring(ctx.generation) .. "\n" .. tostring(ctx.frame_id) .. "\n" .. ctx.source_path
end

local function on_buffer_available(buf)
  local ctx = pending_context
  if not context_is_current(ctx) then return end
  if not buffer_matches_path(buf, ctx.source_path) then return end

  local key = pending_key(ctx)
  if scheduled_refresh_key == key then return end
  scheduled_refresh_key = key

  vim.schedule(function()
    if scheduled_refresh_key == key then
      scheduled_refresh_key = nil
    end
    if not context_is_current(ctx) then return end
    if #matching_listed_buffers(ctx.source_path) == 0 then return end
    annotate_frame(ctx.frame_id, {
      session_id = ctx.session_id,
      remember_missing = false,
    })
  end)
end

local function clear_augroup()
  if augroup ~= nil then
    pcall(api.nvim_del_augroup_by_id, augroup)
    augroup = nil
  end
end

local function ensure_augroup()
  clear_augroup()
  augroup = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  api.nvim_create_autocmd({ "BufReadPost", "BufWinEnter", "BufEnter" }, {
    group = augroup,
    callback = function(args)
      on_buffer_available(args.buf)
    end,
  })
end

-- ─── Session event handler ───────────────────────────────────────────────────

local function on_session_event(event)
  local kind = event.kind

  if kind == "stopped"
      or kind == "frame_changed"
      or kind == "focus_changed" then
    generation = generation + 1
    clear_pending_context()
    -- Clear any prior annotations before re-fetching. Two consecutive `stopped`
    -- events without an intervening `continued` (e.g. multi-threaded adapter)
    -- otherwise leak stale marks from the previous frame's source.
    get_pool().clear(CONCERN_NAME)
    local frame_id = get_session().current_frame()
    if frame_id == nil then return end
    annotate_frame(frame_id, {
      session_id = event.session_id,
      remember_missing = true,
    })

  elseif kind == "continued" or kind == "session_terminated"
      or kind == "adapter_failed" or kind == "attach_failed" then
    generation = generation + 1
    clear_pending_context()
    get_pool().clear(CONCERN_NAME)
  end
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---Configure and activate the inline-values module.
---@param opts table|nil  Optional keys: enabled (boolean), max_vars (integer ≥ 1), max_lines (integer ≥ 1)
function M.setup(opts)
  -- Idempotent: a second setup is a no-op (no config re-apply, no double-subscribe,
  -- no double-allocate). Callers that need to reconfigure must call `_reset()` first.
  if subscribed then return end

  validate_and_apply_opts(opts or {})

  if not config.enabled then
    clear_augroup()
    clear_pending_context()
    return
  end

  ensure_namespace()
  ensure_augroup()
  get_session().subscribe(SUBSCRIBER_ID, on_session_event)
  subscribed = true
end

---Return a snapshot of the resolved config (test-introspection).
function M.config()
  return vim.deepcopy(config)
end

---PRIVATE. Test-only: restore the module to its pre-setup state.
function M._reset()
  if subscribed then
    pcall(function() get_session().unsubscribe(SUBSCRIBER_ID) end)
    subscribed = false
  end
  clear_augroup()
  clear_pending_context()
  pcall(function() get_pool().clear(CONCERN_NAME) end)
  generation = 0
  namespace  = nil
  config     = vim.deepcopy(CONFIG_DEFAULTS)
end

return M
