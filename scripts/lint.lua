-- scripts/lint.lua
-- Scope-aware static checks for nvim-dapper. Replaces the four shell-grep
-- lints that lived in .github/workflows/ci.yml. Token-based, not pattern-
-- based: strings and comments do not produce false positives, and the
-- handler-body checks only scan code inside subscribe(_, function(...) ... end)
-- callbacks.
--
-- Usage:
--   lua scripts/lint.lua lua/nvim-dapper
-- Exits non-zero with a diagnostic line per violation:
--   <path>:<line>: <rule>: <message>
--
-- Run with stock Lua 5.1+ (no nvim or busted required).

local M = {}

---------------------------------------------------------------------------
-- 1. Tokenizer
---------------------------------------------------------------------------

local KEYWORDS = {}
for _, kw in ipairs({
  "and","break","do","else","elseif","end","false","for","function","goto",
  "if","in","local","nil","not","or","repeat","return","then","true","until","while",
}) do KEYWORDS[kw] = true end

local function tokenize(src)
  local tokens = {}
  local i, n = 1, #src
  local line = 1

  local function add(kind, value)
    tokens[#tokens + 1] = { kind = kind, value = value, line = line }
  end

  while i <= n do
    local c = src:sub(i, i)

    if c == " " or c == "\t" or c == "\r" then
      i = i + 1

    elseif c == "\n" then
      line = line + 1
      i = i + 1

    -- long comment: --[==*[ ... ]==*]
    elseif src:sub(i, i + 3) == "--[[" or src:sub(i, i + 4):match("^%-%-%[=") then
      local _, e, equals = src:find("^%-%-%[(=*)%[", i)
      if e then
        local close = "%]" .. equals .. "%]"
        local s2, e2 = src:find(close, e + 1)
        if not s2 then i = n + 1
        else
          for j = i, e2 do if src:sub(j, j) == "\n" then line = line + 1 end end
          i = e2 + 1
        end
      else
        -- fall through to line-comment path
        while i <= n and src:sub(i, i) ~= "\n" do i = i + 1 end
      end

    -- line comment
    elseif c == "-" and src:sub(i + 1, i + 1) == "-" then
      while i <= n and src:sub(i, i) ~= "\n" do i = i + 1 end

    -- long string
    elseif c == "[" and (src:sub(i + 1, i + 1) == "[" or src:sub(i + 1, i + 1) == "=") then
      local _, e, equals = src:find("^%[(=*)%[", i)
      if e then
        local close = "%]" .. equals .. "%]"
        local s2, e2 = src:find(close, e + 1)
        if not s2 then i = n + 1
        else
          for j = i, e2 do if src:sub(j, j) == "\n" then line = line + 1 end end
          add("string", "")
          i = e2 + 1
        end
      else
        add("punct", "[")
        i = i + 1
      end

    -- short string
    elseif c == '"' or c == "'" then
      local quote = c
      local j = i + 1
      while j <= n do
        local ch = src:sub(j, j)
        if ch == "\\" then j = j + 2
        elseif ch == quote then break
        elseif ch == "\n" then line = line + 1; j = j + 1
        else j = j + 1 end
      end
      add("string", "")
      i = (j <= n) and (j + 1) or (n + 1)

    -- number
    elseif c:match("%d") or (c == "." and src:sub(i + 1, i + 1):match("%d")) then
      local s, e = src:find("^[%w%.]+", i)
      add("number", src:sub(s, e))
      i = e + 1

    -- identifier / keyword
    elseif c:match("[%a_]") then
      local s, e = src:find("^[%w_]+", i)
      local word = src:sub(s, e)
      if KEYWORDS[word] then add("kw", word) else add("id", word) end
      i = e + 1

    -- multi-char punctuation
    else
      local two = src:sub(i, i + 1)
      if two == "==" or two == "~=" or two == "<=" or two == ">="
         or two == ".." or two == "::" then
        add("punct", two); i = i + 2
      elseif src:sub(i, i + 2) == "..." then
        add("punct", "..."); i = i + 3
      else
        add("punct", c); i = i + 1
      end
    end
  end

  return tokens
end

---------------------------------------------------------------------------
-- 2. Helpers
---------------------------------------------------------------------------

-- Match a sequence of token kinds/values starting at index i.
-- pattern: list of { kind = ..., value = ... } (value optional). Returns the
-- index after the last matched token, or nil.
local function match_seq(tokens, i, pattern)
  for j, want in ipairs(pattern) do
    local t = tokens[i + j - 1]
    if not t then return nil end
    if want.kind and t.kind ~= want.kind then return nil end
    if want.value and t.value ~= want.value then return nil end
  end
  return i + #pattern
end

-- Pre-process the token stream to mark which `do` keywords are statement
-- terminators (paired with a preceding for/while) vs. bare-block openers.
local function classify_do_tokens(tokens)
  local statement_do = {}  -- indices of `do` tokens that are NOT new openers
  local pending = false    -- true while inside a for/while header
  for i, t in ipairs(tokens) do
    if t.kind == "kw" then
      if t.value == "for" or t.value == "while" then
        pending = true
      elseif t.value == "do" and pending then
        statement_do[i] = true
        pending = false
      elseif pending and (t.value == "end" or t.value == "then" or t.value == "function"
                         or t.value == "if" or t.value == "repeat") then
        -- header ended without finding do (shouldn't happen in valid Lua, but
        -- be defensive).
        pending = false
      end
    end
  end
  return statement_do
end

-- Find the matching `end` (or `until`) for the opener keyword at
-- tokens[opener_idx]. Uses the statement_do classification to skip
-- `for/while ... do` terminator do-keywords.
local function find_block_end(tokens, statement_do, opener_idx)
  local stack = {}
  local opener = tokens[opener_idx]
  if opener.value == "repeat" then
    stack[#stack + 1] = "until"
  else
    stack[#stack + 1] = "end"
  end
  local i = opener_idx + 1
  while tokens[i] do
    local t = tokens[i]
    if t.kind == "kw" then
      if t.value == "function" or t.value == "if" then
        stack[#stack + 1] = "end"
      elseif t.value == "for" or t.value == "while" then
        stack[#stack + 1] = "end"
      elseif t.value == "do" then
        if not statement_do[i] then
          stack[#stack + 1] = "end"
        end
        -- else: it's the terminator for an outer for/while we already pushed.
      elseif t.value == "repeat" then
        stack[#stack + 1] = "until"
      elseif t.value == "end" then
        if stack[#stack] == "end" then stack[#stack] = nil end
        if #stack == 0 then return i end
      elseif t.value == "until" then
        if stack[#stack] == "until" then stack[#stack] = nil end
        if #stack == 0 then return i end
      end
    end
    i = i + 1
  end
  return nil
end

---------------------------------------------------------------------------
-- 3. Subscribe-callback discovery
---------------------------------------------------------------------------

-- Find all inline subscribe handler bodies in the token stream.
-- Returns a list of { param = "<event-param-name>", start = i, finish = j }
-- where [start, finish] spans the function body tokens (exclusive of the
-- opening `function(<param>)` and closing `end`).
--
-- Recognised call shapes:
--   <anything>.subscribe(<string>, function(<id>) ... end)
--   subscribe(<string>, function(<id>) ... end)
-- The leading receiver and the string literal arg are not strictly required;
-- we trigger off the keyword pair "subscribe" "(" then locate a `function`
-- token inside the argument list at depth 1, then track its body.
local function find_subscribe_bodies(tokens)
  local bodies = {}
  local statement_do = classify_do_tokens(tokens)

  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "subscribe"
       and tokens[i + 1] and tokens[i + 1].kind == "punct" and tokens[i + 1].value == "(" then
      -- Walk the argument list until we find `function ( ID )` at paren depth 1.
      local depth = 1
      local j = i + 2
      while tokens[j] and depth > 0 do
        local tj = tokens[j]
        if tj.kind == "punct" and tj.value == "(" then depth = depth + 1
        elseif tj.kind == "punct" and tj.value == ")" then
          depth = depth - 1
          if depth == 0 then break end
        elseif tj.kind == "kw" and tj.value == "function" and depth == 1 then
          -- function ( ID )
          local after = match_seq(tokens, j + 1, {
            { kind = "punct", value = "(" },
            { kind = "id" },
            { kind = "punct", value = ")" },
          })
          if after then
            local param = tokens[j + 2].value
            local end_idx = find_block_end(tokens, statement_do, j)
            if end_idx then
              bodies[#bodies + 1] = {
                param = param,
                start = after,         -- first body token
                finish = end_idx - 1,  -- last body token (before `end`)
              }
              j = end_idx  -- skip past
            end
          else
            -- function with zero or multi-arg or no-paren: still scan body
            -- but with no param binding (so param-name check finds nothing).
            local end_idx = find_block_end(tokens, statement_do, j)
            if end_idx then
              bodies[#bodies + 1] = { param = nil, start = j + 1, finish = end_idx - 1 }
              j = end_idx
            end
          end
        end
        j = j + 1
      end
    end
  end

  return bodies
end

---------------------------------------------------------------------------
-- 4. Rules
---------------------------------------------------------------------------

local function rule_dap_isolation(tokens, in_session_module, in_view_module)
  if in_session_module then return {} end
  local violations = {}

  -- Helper: does the token sequence starting at index k match the narrow
  -- `().request(` continuation that views are allowed to use after
  -- `require("dap").session`? i.e. tokens are `(` `)` `:` `request` `(`.
  local function is_request_call_continuation(k)
    local t1, t2, t3, t4, t5 = tokens[k], tokens[k + 1], tokens[k + 2], tokens[k + 3], tokens[k + 4]
    return t1 and t1.kind == "punct" and t1.value == "("
       and t2 and t2.kind == "punct" and t2.value == ")"
       and t3 and t3.kind == "punct" and t3.value == ":"
       and t4 and t4.kind == "id"    and t4.value == "request"
       and t5 and t5.kind == "punct" and t5.value == "("
  end

  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "dap" then
      local nxt = tokens[i + 1]
      local nxt2 = tokens[i + 2]
      if nxt and nxt.kind == "punct" and nxt.value == "."
         and nxt2 and nxt2.kind == "id" then
        if nxt2.value == "listeners" or nxt2.value == "session" then
          violations[#violations + 1] = {
            line = t.line,
            rule = "dap-isolation",
            msg = "dap." .. nxt2.value .. " is private to the session module",
          }
        end
      end
    end
    -- require("dap").listeners / require("dap").session
    if t.kind == "id" and t.value == "require" then
      -- require ( "dap" ) . { listeners | session }
      local pat = match_seq(tokens, i + 1, {
        { kind = "punct", value = "(" },
        { kind = "string" },
        { kind = "punct", value = ")" },
        { kind = "punct", value = "." },
        { kind = "id" },
      })
      if pat then
        local field = tokens[i + 5]
        if field and (field.value == "listeners" or field.value == "session") then
          -- Narrow allowance for views (modified `dap-session-manager` spec):
          -- `require("dap").session():request(<expr>, <expr>, <expr>)` is the
          -- ONE shape view files may use. Any other field access on
          -- `require("dap").session()` or use of `require("dap").listeners`
          -- from a view file remains rejected.
          local allowed = false
          if in_view_module and field.value == "session"
             and is_request_call_continuation(i + 6) then
            allowed = true
          end
          if not allowed then
            violations[#violations + 1] = {
              line = t.line,
              rule = "dap-isolation",
              msg = "require('dap')." .. field.value .. " is private to the session module"
                .. (in_view_module
                    and " (views may only use require('dap').session():request(...))"
                    or ""),
            }
          end
        end
      end
    end
  end

  return violations
end

local function rule_event_data(tokens, in_session_module, bodies)
  -- Only enforced outside the session module: downstream code must not read
  -- the .data escape-hatch field of an event parameter.
  if in_session_module then return {} end
  local violations = {}

  for _, body in ipairs(bodies) do
    local param = body.param
    if param then
      for i = body.start, body.finish do
        local t = tokens[i]
        if t and t.kind == "id" and t.value == param then
          local dot = tokens[i + 1]
          local field = tokens[i + 2]
          if dot and dot.kind == "punct" and dot.value == "."
             and field and field.kind == "id" and field.value == "data" then
            violations[#violations + 1] = {
              line = t.line,
              rule = "event-data",
              msg = "event." .. field.value
                .. " is a raw nvim-dap escape hatch; promote needed fields to named event payload fields",
            }
          end
        end
      end
    end
  end

  return violations
end

local function rule_blocking_handlers(tokens, bodies)
  -- Forbid blocking primitives inside subscribe callback bodies. We deliberately
  -- do NOT chase function calls — deep call-graph analysis is out of scope per
  -- design D3. The rule catches inline blocking primitives only.
  local violations = {}

  local function check_range(start_i, finish_i)
    local i = start_i
    while i <= finish_i do
      local t = tokens[i]
      if t and t.kind == "id" then
        -- vim.fn.system / vim.fn.systemlist
        if t.value == "vim" then
          local p1 = tokens[i + 1]
          local id1 = tokens[i + 2]
          local p2 = tokens[i + 3]
          local id2 = tokens[i + 4]
          if p1 and p1.value == "." and id1 and id1.value == "fn"
             and p2 and p2.value == "." and id2
             and (id2.value == "system" or id2.value == "systemlist") then
            violations[#violations + 1] = {
              line = t.line, rule = "blocking-handler",
              msg = "vim.fn." .. id2.value .. " is blocking; not allowed inside a subscribe handler body",
            }
          elseif p1 and p1.value == "." and id1 and id1.value == "wait" then
            -- vim.wait( <number-literal-that-is-not-zero> ...
            local lp = tokens[i + 3]
            local arg = tokens[i + 4]
            if lp and lp.value == "(" and arg and arg.kind == "number" then
              local v = tonumber(arg.value)
              if v and v > 0 then
                violations[#violations + 1] = {
                  line = t.line, rule = "blocking-handler",
                  msg = "vim.wait(>0) is blocking; not allowed inside a subscribe handler body",
                }
              end
            end
          end
        elseif t.value == "io" then
          local p1 = tokens[i + 1]
          local id1 = tokens[i + 2]
          if p1 and p1.value == "." and id1
             and (id1.value == "read" or id1.value == "popen") then
            violations[#violations + 1] = {
              line = t.line, rule = "blocking-handler",
              msg = "io." .. id1.value .. " is blocking; not allowed inside a subscribe handler body",
            }
          end
        end
      end
      i = i + 1
    end
  end

  for _, body in ipairs(bodies) do
    check_range(body.start, body.finish)
  end

  return violations
end

local function rule_namespace_isolation(tokens, in_pool_module)
  -- Project rule §3.5: nvim_create_namespace must only be called from the
  -- extmark_pool module. A grep is sufficient — the API is a single
  -- identifier-shaped name with no overload to disambiguate.
  if in_pool_module then return {} end
  local violations = {}
  for _, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "nvim_create_namespace" then
      violations[#violations + 1] = {
        line = t.line,
        rule = "namespace-isolation",
        msg = "nvim_create_namespace is private to lua/nvim-dapper/extmark_pool/; allocate via pool.concern/pool.instance",
      }
    end
  end
  return violations
end

-- Textual scan: capture `require("X")` targets in a file and flag forbidden
-- ones inside the pool module. Token kind "string" elides content, so a
-- pattern-based second pass over the source is the simplest path.
local function rule_extmark_pool_imports(src, in_pool_module)
  if not in_pool_module then return {} end
  local violations = {}
  local FORBIDDEN_EXACT = {
    ["dap"] = true,
    ["nvim-dapper.session"] = true,
  }
  local FORBIDDEN_PREFIX = {
    "nvim%-dapper%.session%.",
    "nvim%-dapper%.ai",      -- any AI module
    "nvim%-dapper%..*%.ai",  -- nested AI modules
  }
  local line = 1
  local prev = 1
  local i = 1
  while true do
    local s, e, _q, mod = src:find("require%s*%(?%s*([\"'])([^\"']+)%1%)?", i)
    if not s then break end
    -- count newlines from prev to s.
    for j = prev, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    prev = s
    local bad = FORBIDDEN_EXACT[mod] or false
    if not bad then
      for _, pat in ipairs(FORBIDDEN_PREFIX) do
        if mod:match("^" .. pat) then bad = true; break end
      end
    end
    if bad then
      violations[#violations + 1] = {
        line = line,
        rule = "extmark-pool-imports",
        msg = "extmark_pool must not require(" .. mod .. "); only vim.* and the pool itself are allowed",
      }
    end
    i = e + 1
  end
  return violations
end

-- Task 13.1: window/buffer-creation primitives are panel-owned. Reject calls
-- to `nvim_open_win`, `nvim_create_buf`, `nvim_win_set_buf`, and the split
-- commands `:split` / `:vsplit` from any Lua file under `lua/nvim-dapper/**/*.lua`
-- outside `lua/nvim-dapper/panel/`. A file may opt out by beginning with a
-- top-of-file `-- @allow-window-api` magic comment.
local function rule_window_ownership(src, tokens, in_panel_module)
  if in_panel_module then return {} end
  -- Magic-comment opt-out: must appear on one of the first three non-empty lines.
  local head_lines = 0
  local saw_optout = false
  for line in src:gmatch("[^\n]*") do
    if line:match("^%s*$") then
      -- ignore blank
    else
      head_lines = head_lines + 1
      if line:find("@allow%-window%-api", 1) then saw_optout = true end
      if head_lines >= 3 then break end
    end
  end
  if saw_optout then return {} end

  local violations = {}
  local FORBIDDEN_IDS = {
    nvim_open_win    = true,
    nvim_create_buf  = true,
    nvim_win_set_buf = true,
  }
  for _, t in ipairs(tokens) do
    if t.kind == "id" and FORBIDDEN_IDS[t.value] then
      violations[#violations + 1] = {
        line = t.line,
        rule = "window-ownership",
        msg  = t.value .. " is panel-owned; views must register via panel.register_view rather than create windows or scratch buffers directly",
      }
    end
  end
  -- Split commands: scan source textually for vim.cmd("split") / vim.cmd("vsplit")
  -- / vim.cmd[[botright split]] etc. Token kind "string" elides content, so we
  -- do a second pass over the source. Match `vim.cmd` followed by an opener
  -- (paren or string-literal bracket) and look at the captured payload.
  local line = 1
  local idx = 1
  while true do
    local s, e = src:find("vim%.cmd%s*[(%[]", idx)
    if not s then break end
    for j = idx, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    -- Look ahead for the payload string up to closing paren/bracket.
    local payload = src:sub(e, e + 200)
    if payload:match("[\"'%[][^\"'%]]-%f[%w]v?split%f[%W]") then
      violations[#violations + 1] = {
        line = line,
        rule = "window-ownership",
        msg  = "vim.cmd split/vsplit is panel-owned; views must register via panel.register_view",
      }
    end
    idx = e + 1
  end
  return violations
end

-- View-files-may-not-alias-dap rule. Token-stream rule_dap_isolation catches
-- `dap.session` / `dap.listeners` and `require("dap").session/.listeners`
-- (with a narrow allowance for the exact `require("dap").session():request(...)`
-- chain), but the tokenizer elides string contents so it can't see what
-- module is being required when bound to a local. Without this rule,
-- `local d = require("dap"); d.session():request(...)` passes silently
-- because `d.session` doesn't trigger the literal-`dap.session` check.
--
-- In view files, the only permitted shape is the literal chain. Storing
-- `require("dap")` in a local — under any name — opens the door for that
-- local to be reached for any field. Forbid the binding outright.
local function rule_view_no_dap_alias(src, in_view_module)
  if not in_view_module then return {} end
  local violations = {}
  local line = 1
  local prev = 1
  local i = 1
  while true do
    -- Match: local <id> = require ( "dap" )  (with optional spaces, both quote styles)
    local s, e, ident = src:find(
      "local%s+([%w_]+)%s*=%s*require%s*%(%s*[\"'](dap)[\"']%s*%)",
      i
    )
    if not s then break end
    for j = prev, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    prev = s
    violations[#violations + 1] = {
      line = line,
      rule = "dap-isolation",
      msg = "views may not alias require('dap') to a local ('" .. ident ..
            "'); the only allowed shape is require('dap').session():request(...)",
    }
    i = e + 1
  end
  return violations
end

-- View-no-keymaps rule (add-variables-view spec): keybinds are owned by
-- `add-debugger-keybinds`. Reject `vim.keymap.set`,
-- `vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, and `:map`-family
-- commands from any file under `lua/nvim-dapper/views/`.
-- keymap-isolation rule (add-debugger-keybinds §7). Every `vim.keymap.set`,
-- `vim.api.nvim_set_keymap`, `vim.api.nvim_buf_set_keymap`, and `:map`-family
-- command in the plugin is owned by `lua/nvim-dapper/keymaps/`. All other
-- files under `lua/nvim-dapper/` must publish named actions and call
-- `require("nvim-dapper.keymaps").apply_*` to install bindings.
local function rule_keymap_isolation(src, tokens, in_keymaps_module)
  if in_keymaps_module then return {} end
  local advice = " — install bindings via require(\"nvim-dapper.keymaps\").apply_view_keymaps / apply_global_keymaps"
  local violations = {}
  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      local p2 = tokens[i + 3]
      local id2 = tokens[i + 4]
      if p1 and p1.value == "." and id1 and id1.value == "keymap"
         and p2 and p2.value == "." and id2 and id2.value == "set" then
        violations[#violations + 1] = {
          line = t.line, rule = "keymap-isolation",
          msg = "vim.keymap.set is owned by nvim-dapper.keymaps" .. advice,
        }
      end
    end
    if t.kind == "id"
       and (t.value == "nvim_buf_set_keymap" or t.value == "nvim_set_keymap") then
      violations[#violations + 1] = {
        line = t.line, rule = "keymap-isolation",
        msg = t.value .. " is owned by nvim-dapper.keymaps" .. advice,
      }
    end
  end
  -- :map-family commands inside vim.cmd("…")
  local line = 1
  local idx = 1
  while true do
    local s, e = src:find("vim%.cmd%s*[(%[]", idx)
    if not s then break end
    for j = idx, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    local payload = src:sub(e, e + 200)
    if payload:match("[\"'%[]%s*[invocxstl]?n?o?r?e?map%f[%W]")
       or payload:match("[\"'%[]%s*map%f[%W]") then
      violations[#violations + 1] = {
        line = line, rule = "keymap-isolation",
        msg = "vim.cmd :map-family commands are owned by nvim-dapper.keymaps" .. advice,
      }
    end
    idx = e + 1
  end
  return violations
end

-- view-conventions ownership rules (extract-view-conventions-module §5).
--
-- Rule A (conventions-shadow): no file under `lua/nvim-dapper/` (outside the
-- conventions module file itself) may re-derive the six published conventions
-- fields. Detection: at least 5 of the 6 field names appear as the LHS of
-- table-key or assignment statements in the same file. Reading the fields
-- via `conventions.tree`, `conventions.actions`, etc. is fine — those are
-- dot-accesses, not key definitions, so the heuristic doesn't trip.
--
-- The exemption is the canonical conventions source file at
-- `lua/nvim-dapper/views/conventions.lua` (or, if it later becomes a
-- directory, anything under `lua/nvim-dapper/views/conventions/`).
local CONVENTIONS_FIELDS = {
  "tree", "actions", "empty_states", "loading", "jump_to_source", "retry",
}

local function is_conventions_module(path)
  return path:match("/nvim%-dapper/views/conventions%.lua$") ~= nil
      or path:find("/nvim%-dapper/views/conventions/") ~= nil
end

local function rule_conventions_shadow(tokens, path)
  -- The rule applies under `lua/nvim-dapper/` — inlined here because the
  -- `is_nvim_dapper_lua` helper is declared further down in the driver
  -- section and lexical scoping would not capture it.
  if not path:find("/lua/nvim%-dapper/") then return {} end
  if is_conventions_module(path) then return {} end
  local hits = {}            -- field -> first-seen line number
  for i, t in ipairs(tokens) do
    if t.kind == "id" then
      for _, field in ipairs(CONVENTIONS_FIELDS) do
        if t.value == field then
          -- LHS of an assignment: next token is `=` (NOT `==`).
          local nxt = tokens[i + 1]
          if nxt and nxt.kind == "punct" and nxt.value == "=" then
            hits[field] = hits[field] or t.line
          end
        end
      end
    end
  end
  local distinct = 0
  for _ in pairs(hits) do distinct = distinct + 1 end
  if distinct < 5 then return {} end
  local first_line = math.huge
  local first_field = nil
  for field, line in pairs(hits) do
    if line < first_line then first_line = line; first_field = field end
  end
  return { {
    line = first_line,
    rule = "conventions-shadow",
    msg = "file re-derives the view-conventions surface (saw "
       .. distinct .. " of 6 fields including "
       .. tostring(first_field) .. "); require nvim-dapper.views.conventions instead",
  } }
end

-- Rule B (old-conventions-path): the legacy
-- `require("nvim-dapper.views.variables.conventions")` path is dead.
-- Reject it from any source or test file. The new path is
-- `nvim-dapper.views.conventions`.
local function rule_old_conventions_path(src)
  local violations = {}
  local line = 1
  local prev = 1
  local i = 1
  while true do
    local s, e = src:find(
      "require%s*%(?%s*[\"']nvim%-dapper%.views%.variables%.conventions[\"']%)?",
      i
    )
    if not s then break end
    for j = prev, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    prev = s
    violations[#violations + 1] = {
      line = line,
      rule = "old-conventions-path",
      msg = "require('nvim-dapper.views.variables.conventions') is dead; use require('nvim-dapper.views.conventions')",
    }
    i = e + 1
  end
  return violations
end

-- Task 13.2: the main panel must observe DAP state through the session
-- manager only. Reject `require("dap")`, `require("dap.listeners")`, and
-- `require("dap").session()` (or .session field access) from any file under
-- `lua/nvim-dapper/panel/main/`.
local function rule_panel_no_dap(src, in_panel_main)
  if not in_panel_main then return {} end
  local violations = {}
  local line = 1
  local prev = 1
  local i = 1
  while true do
    local s, e, _q, mod = src:find("require%s*%(?%s*([\"'])([^\"']+)%1%)?", i)
    if not s then break end
    for j = prev, s - 1 do
      if src:sub(j, j) == "\n" then line = line + 1 end
    end
    prev = s
    if mod == "dap" or mod:match("^dap%.") then
      violations[#violations + 1] = {
        line = line,
        rule = "panel-no-dap",
        msg  = "panel/main must not require(" .. mod .. "); session state goes through nvim-dapper.session",
      }
    end
    i = e + 1
  end
  return violations
end

-- watches-view ownership rules (add-watches-view spec §"CI enforcement of
-- view ownership"). Two rules:
--
-- A. `watches-no-parallel-hl`: files under `lua/nvim-dapper/views/watches/`
--    MUST NOT introduce or link a highlight group whose name begins with
--    `DapperWatches`. The shared `DapperVariables*` family is the canonical
--    surface for typed-value rendering and is owned by the conventions
--    module. We text-grep the source for the literal substring
--    `DapperWatches` — the substring should not appear in any legitimate
--    code path inside the watches view.
--
-- B. `watches-no-fs-api`: files under `lua/nvim-dapper/views/watches/` MUST
--    NOT call `vim.fn.readfile`, `io.open`, `io.read`, or `vim.fn.system`.
--    The only permitted read path is `vim.uv.fs_open` + `fs_fstat` +
--    `fs_read` (used by `persist.lua` exclusively); the only permitted
--    write path is `vim.uv.fs_open` + `fs_write` + `fs_close` + `fs_rename`.
local function is_watches_view_module(path)
  return path:find("/nvim%-dapper/views/watches/") ~= nil
      or path:match("/nvim%-dapper/views/watches%.lua$") ~= nil
end

local function is_breakpoints_view_module(path)
  return path:find("/nvim%-dapper/views/breakpoints/") ~= nil
      or path:match("/nvim%-dapper/views/breakpoints%.lua$") ~= nil
end

local function is_stack_view_module(path)
  return path:find("/nvim%-dapper/views/stack/") ~= nil
      or path:match("/nvim%-dapper/views/stack%.lua$") ~= nil
end

local function rule_watches_no_parallel_hl(src, in_watches)
  if not in_watches then return {} end
  local violations = {}
  -- Highlight contexts we forbid. Each pattern matches code that
  -- defines, links, or references a `DapperWatches*` group.
  --   A. `hi default link DapperWatches<X> ...`        — vim.cmd / vim.api.nvim_command
  --   B. `hi link DapperWatches<X> ...`                 — same
  --   C. `nvim_set_hl(_, "DapperWatches<X>", ...)`      — table arg target
  --   D. `hl_group = "DapperWatches<X>"`                 — extmark opt
  --   E. `link = "DapperWatches<X>"`                     — nvim_set_hl table val
  local PATTERNS = {
    "hi%s+default%s+link%s+DapperWatches[%w_]*",
    "hi%s+link%s+DapperWatches[%w_]*",
    "nvim_set_hl%s*%([^,]*,%s*[\"']DapperWatches[%w_]*[\"']",
    "hl_group%s*=%s*[\"']DapperWatches[%w_]*[\"']",
    "link%s*=%s*[\"']DapperWatches[%w_]*[\"']",
  }
  for _, pat in ipairs(PATTERNS) do
    local line = 1
    local prev = 1
    local i = 1
    while true do
      local s, e = src:find(pat, i)
      if not s then break end
      for j = prev, s - 1 do
        if src:sub(j, j) == "\n" then line = line + 1 end
      end
      prev = s
      violations[#violations + 1] = {
        line = line,
        rule = "watches-no-parallel-hl",
        msg  = "DapperWatches* highlight group is forbidden; render via the shared DapperVariables* family from views/conventions.lua",
      }
      i = e + 1
    end
  end
  return violations
end

local function rule_watches_no_fs_api(tokens, in_watches)
  if not in_watches then return {} end
  local violations = {}
  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      local p2 = tokens[i + 3]
      local id2 = tokens[i + 4]
      if p1 and p1.value == "." and id1 and id1.value == "fn"
         and p2 and p2.value == "." and id2
         and (id2.value == "readfile" or id2.value == "system") then
        violations[#violations + 1] = {
          line = t.line,
          rule = "watches-no-fs-api",
          msg  = "vim.fn." .. id2.value .. " is forbidden under views/watches/; persist.lua reads/writes via vim.uv.fs_*",
        }
      end
    end
    if t.kind == "id" and t.value == "io" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      if p1 and p1.value == "." and id1
         and (id1.value == "open" or id1.value == "read") then
        violations[#violations + 1] = {
          line = t.line,
          rule = "watches-no-fs-api",
          msg  = "io." .. id1.value .. " is forbidden under views/watches/; persist.lua reads/writes via vim.uv.fs_*",
        }
      end
    end
  end
  return violations
end

-- breakpoints-view ownership rules (add-breakpoints-view spec §"CI
-- enforcement of view ownership"). Three rules:
--
-- A. `breakpoints-no-parallel-hl`: files under
--    `lua/nvim-dapper/views/breakpoints/` MAY introduce a single new
--    highlight group `DapperBreakpointsDisabled`; any OTHER
--    `DapperBreakpoints*` reference is forbidden. Verified/unverified is
--    rendered via glyphs; failed-to-verify uses `DapperVariablesError`.
--
-- B. `breakpoints-no-fs-api`: forbid `vim.fn.readfile`, `io.open`,
--    `io.read`, `vim.fn.system`. The permitted read path is the
--    async `vim.uv.fs_*` shape used by `preview.lua`.
--
-- C. `breakpoints-no-signs`: source-buffer sign rendering is the subject
--    of the separate `add-breakpoints-signs` proposal. Files under
--    `views/breakpoints/` must not call `vim.fn.sign_define`,
--    `vim.fn.sign_place`, or `vim.fn.sign_unplace`.
local function rule_breakpoints_no_parallel_hl(src, in_breakpoints)
  if not in_breakpoints then return {} end
  local violations = {}
  local PATTERNS = {
    "hi%s+default%s+link%s+DapperBreakpoints([%w_]*)",
    "hi%s+link%s+DapperBreakpoints([%w_]*)",
    "nvim_set_hl%s*%([^,]*,%s*[\"']DapperBreakpoints([%w_]*)[\"']",
    "hl_group%s*=%s*[\"']DapperBreakpoints([%w_]*)[\"']",
    "link%s*=%s*[\"']DapperBreakpoints([%w_]*)[\"']",
  }
  for _, pat in ipairs(PATTERNS) do
    local line = 1
    local prev = 1
    local i = 1
    while true do
      local s, e, suffix = src:find(pat, i)
      if not s then break end
      for j = prev, s - 1 do
        if src:sub(j, j) == "\n" then line = line + 1 end
      end
      prev = s
      if suffix ~= "Disabled" then
        violations[#violations + 1] = {
          line = line,
          rule = "breakpoints-no-parallel-hl",
          msg  = "DapperBreakpoints" .. (suffix or "") ..
                 " is forbidden under views/breakpoints/; only DapperBreakpointsDisabled is permitted (verified/unverified uses glyphs, failed uses DapperVariablesError)",
        }
      end
      i = e + 1
    end
  end
  return violations
end

local function rule_breakpoints_no_fs_api(tokens, in_breakpoints)
  if not in_breakpoints then return {} end
  local violations = {}
  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      local p2 = tokens[i + 3]
      local id2 = tokens[i + 4]
      if p1 and p1.value == "." and id1 and id1.value == "fn"
         and p2 and p2.value == "." and id2
         and (id2.value == "readfile" or id2.value == "system") then
        violations[#violations + 1] = {
          line = t.line,
          rule = "breakpoints-no-fs-api",
          msg  = "vim.fn." .. id2.value .. " is forbidden under views/breakpoints/; preview reads via vim.uv.fs_*",
        }
      end
    end
    if t.kind == "id" and t.value == "io" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      if p1 and p1.value == "." and id1
         and (id1.value == "open" or id1.value == "read") then
        violations[#violations + 1] = {
          line = t.line,
          rule = "breakpoints-no-fs-api",
          msg  = "io." .. id1.value .. " is forbidden under views/breakpoints/; preview reads via vim.uv.fs_*",
        }
      end
    end
  end
  return violations
end

-- repl-view ownership rules (add-repl-view spec §"CI enforcement of view
-- ownership"). Two rules:
--
-- A. `repl-no-parallel-hl`: files under `lua/nvim-dapper/views/repl/` MUST
--    NOT introduce or link any highlight group whose name begins with
--    `DapperRepl`. The shared `DapperVariables*` family is the canonical
--    surface.
--
-- B. `repl-no-fs-api`: ALL filesystem read AND write primitives are banned
--    from `lua/nvim-dapper/views/repl/` — the REPL view persists no state
--    to disk in v1 (design D5). Both reads AND writes are forbidden
--    (stronger than watches-view's lint which permits fs_read for persist.lua).
local function is_repl_view_module(path)
  return path:find("/nvim%-dapper/views/repl/") ~= nil
      or path:match("/nvim%-dapper/views/repl%.lua$") ~= nil
end

local function rule_repl_no_parallel_hl(src, in_repl)
  if not in_repl then return {} end
  local violations = {}
  local PATTERNS = {
    "hi%s+default%s+link%s+DapperRepl[%w_]*",
    "hi%s+link%s+DapperRepl[%w_]*",
    "nvim_set_hl%s*%([^,]*,%s*[\"']DapperRepl[%w_]*[\"']",
    "hl_group%s*=%s*[\"']DapperRepl[%w_]*[\"']",
    "link%s*=%s*[\"']DapperRepl[%w_]*[\"']",
  }
  for _, pat in ipairs(PATTERNS) do
    local line = 1; local prev = 1; local i = 1
    while true do
      local s, e = src:find(pat, i)
      if not s then break end
      for j = prev, s - 1 do
        if src:sub(j, j) == "\n" then line = line + 1 end
      end
      prev = s
      violations[#violations + 1] = {
        line = line, rule = "repl-no-parallel-hl",
        msg  = "DapperRepl* highlight group is forbidden under views/repl/; render via the shared DapperVariables* family",
      }
      i = e + 1
    end
  end
  return violations
end

local function rule_repl_no_fs_api(tokens, in_repl)
  if not in_repl then return {} end
  local violations = {}
  -- vim.fn.readfile / vim.fn.writefile / vim.fn.delete / vim.fn.system
  local VIM_FN_FORBIDDEN = {
    readfile = true, writefile = true, delete = true, system = true,
  }
  -- vim.uv.fs_open / fs_write / fs_unlink / fs_rename
  local VIM_UV_FORBIDDEN = {
    fs_open = true, fs_write = true, fs_unlink = true, fs_rename = true,
  }
  -- io.open / io.read / io.write
  local IO_FORBIDDEN = { open = true, read = true, write = true }

  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i+1]; local id1 = tokens[i+2]
      local p2 = tokens[i+3]; local id2 = tokens[i+4]
      if p1 and p1.value == "." and id1 and p2 and p2.value == "." and id2 then
        if id1.value == "fn" and VIM_FN_FORBIDDEN[id2.value] then
          violations[#violations + 1] = {
            line = t.line, rule = "repl-no-fs-api",
            msg  = "vim.fn." .. id2.value .. " is forbidden under views/repl/ (no persistence in v1)",
          }
        elseif (id1.value == "uv" or id1.value == "loop") and VIM_UV_FORBIDDEN[id2.value] then
          violations[#violations + 1] = {
            line = t.line, rule = "repl-no-fs-api",
            msg  = "vim.uv." .. id2.value .. " is forbidden under views/repl/ (no persistence in v1)",
          }
        end
      end
    end
    if t.kind == "id" and t.value == "io" then
      local p1 = tokens[i+1]; local id1 = tokens[i+2]
      if p1 and p1.value == "." and id1 and IO_FORBIDDEN[id1.value] then
        violations[#violations + 1] = {
          line = t.line, rule = "repl-no-fs-api",
          msg  = "io." .. id1.value .. " is forbidden under views/repl/ (no persistence in v1)",
        }
      end
    end
  end
  return violations
end

-- stack-view ownership rules (add-stack-view spec §"CI enforcement of view
-- ownership"). Files under `lua/nvim-dapper/views/stack/` MUST NOT
-- introduce or link any highlight group whose name begins with
-- `DapperStack`. The shared `DapperVariables*` family is the canonical
-- surface for tree rendering and is owned by the conventions module.
local function rule_stack_no_parallel_hl(src, in_stack)
  if not in_stack then return {} end
  local violations = {}
  local PATTERNS = {
    "hi%s+default%s+link%s+DapperStack[%w_]*",
    "hi%s+link%s+DapperStack[%w_]*",
    "nvim_set_hl%s*%([^,]*,%s*[\"']DapperStack[%w_]*[\"']",
    "hl_group%s*=%s*[\"']DapperStack[%w_]*[\"']",
    "link%s*=%s*[\"']DapperStack[%w_]*[\"']",
  }
  for _, pat in ipairs(PATTERNS) do
    local line = 1
    local prev = 1
    local i = 1
    while true do
      local s, e = src:find(pat, i)
      if not s then break end
      for j = prev, s - 1 do
        if src:sub(j, j) == "\n" then line = line + 1 end
      end
      prev = s
      violations[#violations + 1] = {
        line = line,
        rule = "stack-no-parallel-hl",
        msg  = "DapperStack* highlight group is forbidden under views/stack/; render via the shared DapperVariables* family from views/conventions.lua",
      }
      i = e + 1
    end
  end
  return violations
end

local function rule_breakpoints_no_signs(tokens, in_breakpoints)
  if not in_breakpoints then return {} end
  local violations = {}
  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i + 1]
      local id1 = tokens[i + 2]
      local p2 = tokens[i + 3]
      local id2 = tokens[i + 4]
      if p1 and p1.value == "." and id1 and id1.value == "fn"
         and p2 and p2.value == "." and id2
         and (id2.value == "sign_define" or id2.value == "sign_place" or id2.value == "sign_unplace") then
        violations[#violations + 1] = {
          line = t.line,
          rule = "breakpoints-no-signs",
          msg  = "vim.fn." .. id2.value .. " is forbidden under views/breakpoints/; source-buffer signs belong to add-breakpoints-signs (separate proposal)",
        }
      end
    end
  end
  return violations
end

-- output-view ownership rules (add-output-view spec §"CI enforcement of view
-- ownership"). One rule:
--
-- `output-no-fs-api`: ALL filesystem read AND write primitives are banned from
-- `lua/nvim-dapper/views/output/` — the output view persists no state to disk.
local function is_output_view_module(path)
  return path:find("/nvim%-dapper/views/output/") ~= nil
      or path:match("/nvim%-dapper/views/output%.lua$") ~= nil
end

local function rule_output_no_fs_api(tokens, in_output)
  if not in_output then return {} end
  local violations = {}
  local VIM_FN_FORBIDDEN = {
    readfile = true, writefile = true, delete = true, system = true,
  }
  local VIM_UV_FORBIDDEN = {
    fs_open = true, fs_write = true, fs_unlink = true, fs_rename = true,
  }
  local IO_FORBIDDEN = { open = true, read = true, write = true }

  for i, t in ipairs(tokens) do
    if t.kind == "id" and t.value == "vim" then
      local p1 = tokens[i+1]; local id1 = tokens[i+2]
      local p2 = tokens[i+3]; local id2 = tokens[i+4]
      if p1 and p1.value == "." and id1 and p2 and p2.value == "." and id2 then
        if id1.value == "fn" and VIM_FN_FORBIDDEN[id2.value] then
          violations[#violations + 1] = {
            line = t.line, rule = "output-no-fs-api",
            msg  = "vim.fn." .. id2.value .. " is forbidden under views/output/ (no persistence)",
          }
        elseif (id1.value == "uv" or id1.value == "loop") and VIM_UV_FORBIDDEN[id2.value] then
          violations[#violations + 1] = {
            line = t.line, rule = "output-no-fs-api",
            msg  = "vim.uv." .. id2.value .. " is forbidden under views/output/ (no persistence)",
          }
        end
      end
    end
    if t.kind == "id" and t.value == "io" then
      local p1 = tokens[i+1]; local id1 = tokens[i+2]
      if p1 and p1.value == "." and id1 and IO_FORBIDDEN[id1.value] then
        violations[#violations + 1] = {
          line = t.line, rule = "output-no-fs-api",
          msg  = "io." .. id1.value .. " is forbidden under views/output/ (no persistence)",
        }
      end
    end
  end
  return violations
end

---------------------------------------------------------------------------
-- 5. Driver
---------------------------------------------------------------------------

local function read_file(path)
  local f, err = io.open(path, "r")
  if not f then return nil, err end
  local s = f:read("*a")
  f:close()
  return s
end

local function walk_lua_files(root, out)
  -- Use ls/find via io.popen since stock lua has no directory traversal.
  local cmd = string.format("find %q -name '*.lua' -type f -print", root)
  local p = io.popen(cmd, "r")
  if not p then return end
  for line in p:lines() do
    out[#out + 1] = line
  end
  p:close()
end

local function is_session_module(path)
  return path:find("/nvim%-dapper/session/") ~= nil
end

local function is_extmark_pool_module(path)
  return path:find("/nvim%-dapper/extmark_pool/") ~= nil
end

-- Task 13.1 scope: `lua/nvim-dapper/**/*.lua`. The window-ownership rule
-- exempts files under `lua/nvim-dapper/panel/`.
local function is_panel_module(path)
  return path:find("/nvim%-dapper/panel/") ~= nil
end

local function is_panel_main_module(path)
  return path:find("/nvim%-dapper/panel/main/") ~= nil
end

local function is_view_module(path)
  return path:find("/nvim%-dapper/views/") ~= nil
end

-- The single nvim-dapper.keymaps module owns every keymap installation
-- in the plugin (add-debugger-keybinds §7).
local function is_keymaps_module(path)
  return path:find("/nvim%-dapper/keymaps/") ~= nil
end

local function is_nvim_dapper_lua(path)
  return path:find("/lua/nvim%-dapper/") ~= nil
end

local function lint_file(path)
  local src, err = read_file(path)
  if not src then
    io.stderr:write(string.format("cannot read %s: %s\n", path, tostring(err)))
    return 1
  end
  local tokens = tokenize(src)
  local bodies = find_subscribe_bodies(tokens)
  local in_sess = is_session_module(path)
  local in_pool = is_extmark_pool_module(path)

  local all = {}
  for _, v in ipairs(rule_dap_isolation(tokens, in_sess, is_view_module(path))) do all[#all + 1] = v end
  for _, v in ipairs(rule_event_data(tokens, in_sess, bodies)) do all[#all + 1] = v end
  for _, v in ipairs(rule_blocking_handlers(tokens, bodies)) do all[#all + 1] = v end
  for _, v in ipairs(rule_namespace_isolation(tokens, in_pool)) do all[#all + 1] = v end
  for _, v in ipairs(rule_extmark_pool_imports(src, in_pool)) do all[#all + 1] = v end
  if is_nvim_dapper_lua(path) then
    local in_panel = is_panel_module(path)
    for _, v in ipairs(rule_window_ownership(src, tokens, in_panel)) do all[#all + 1] = v end
  end
  for _, v in ipairs(rule_panel_no_dap(src, is_panel_main_module(path))) do all[#all + 1] = v end
  for _, v in ipairs(rule_keymap_isolation(src, tokens, is_keymaps_module(path))) do all[#all + 1] = v end
  for _, v in ipairs(rule_view_no_dap_alias(src, is_view_module(path))) do all[#all + 1] = v end
  for _, v in ipairs(rule_conventions_shadow(tokens, path)) do all[#all + 1] = v end
  for _, v in ipairs(rule_old_conventions_path(src)) do all[#all + 1] = v end
  local in_watches = is_watches_view_module(path)
  for _, v in ipairs(rule_watches_no_parallel_hl(src, in_watches)) do all[#all + 1] = v end
  for _, v in ipairs(rule_watches_no_fs_api(tokens, in_watches)) do all[#all + 1] = v end
  local in_breakpoints = is_breakpoints_view_module(path)
  for _, v in ipairs(rule_breakpoints_no_parallel_hl(src, in_breakpoints)) do all[#all + 1] = v end
  for _, v in ipairs(rule_breakpoints_no_fs_api(tokens, in_breakpoints)) do all[#all + 1] = v end
  for _, v in ipairs(rule_breakpoints_no_signs(tokens, in_breakpoints)) do all[#all + 1] = v end
  local in_stack = is_stack_view_module(path)
  for _, v in ipairs(rule_stack_no_parallel_hl(src, in_stack)) do all[#all + 1] = v end
  local in_repl = is_repl_view_module(path)
  for _, v in ipairs(rule_repl_no_parallel_hl(src, in_repl)) do all[#all + 1] = v end
  for _, v in ipairs(rule_repl_no_fs_api(tokens, in_repl)) do all[#all + 1] = v end
  local in_output = is_output_view_module(path)
  for _, v in ipairs(rule_output_no_fs_api(tokens, in_output)) do all[#all + 1] = v end

  table.sort(all, function(a, b) return a.line < b.line end)
  for _, v in ipairs(all) do
    io.stderr:write(string.format("%s:%d: %s: %s\n", path, v.line, v.rule, v.msg))
  end
  return #all
end

function M.main(args)
  local roots = {}
  for _, a in ipairs(args) do roots[#roots + 1] = a end
  if #roots == 0 then roots[1] = "lua" end

  local files = {}
  for _, r in ipairs(roots) do walk_lua_files(r, files) end
  table.sort(files)

  local total = 0
  for _, f in ipairs(files) do
    total = total + lint_file(f)
  end

  if total > 0 then
    io.stderr:write(string.format("\n%d lint violation(s)\n", total))
    os.exit(1)
  end
end

-- Test hooks — surfaced on the returned module so a busted spec can drive
-- individual rule functions without re-sourcing the file. Underscore-prefixed
-- to mark them as not part of the public CLI contract.
M._test_hooks = {
  tokenize                  = tokenize,
  rule_conventions_shadow   = rule_conventions_shadow,
  rule_old_conventions_path = rule_old_conventions_path,
  rule_repl_no_fs_api       = rule_repl_no_fs_api,
}

-- Allow `lua scripts/lint.lua <root...>` invocation.
if arg and arg[0] and arg[0]:match("lint%.lua$") then
  M.main(arg)
end

return M
