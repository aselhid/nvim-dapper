--- Merged entry vector for the console view.
---
--- Holds the single ordered list of console entries. Two kinds:
---
---   * "output" — one line of program output (one DAP OUTPUT sub-line).
---       fields: kind="output", category, text, source, line, column,
---               arrival_seq, id
---
---   * "repl"   — one REPL submission with its evolving result subtree.
---       fields: kind="repl", expr, frame_id, session_id, gen, id,
---               result, error, variables_by_ref, children_meta, expanded,
---               arrival_seq
---
--- Both kinds share the same monotonic `arrival_seq`. FIFO eviction is
--- across kinds: oldest entry goes first regardless of category.
---
--- The store also owns:
---   * `prompt_state` ("no-session" | "active" | "running")
---   * `prompt_text`  (preserved across focus/blur)
---
--- This module is pure state — it does not issue DAP requests, does not
--- schedule redraws. fetch.lua owns those.

local M = {}

local next_id     = 1
local next_seq    = 1
local entries     = {}              -- ordered array
local by_id       = {}              -- id -> entry
local max_entries = 500
local prompt_state = "no-session"
local prompt_text  = ""

-- ─── Configuration ──────────────────────────────────────────────────────────

function M.set_max_entries(n) max_entries = n end

-- ─── Accessors ──────────────────────────────────────────────────────────────

function M.snapshot()
  return {
    entries      = entries,
    entries_by_id = by_id,
    prompt_state = prompt_state,
    prompt_text  = prompt_text,
  }
end

function M.list() return entries end
function M.get(id) return by_id[id] end
function M.count() return #entries end

function M.prompt_state() return prompt_state end
function M.set_prompt_state(s) prompt_state = s end

function M.prompt_text() return prompt_text end
function M.set_prompt_text(t) prompt_text = t or "" end

-- ─── Mutation ───────────────────────────────────────────────────────────────

local function alloc_id()
  local id = next_id
  next_id = next_id + 1
  return id
end

local function alloc_seq()
  local s = next_seq
  next_seq = next_seq + 1
  return s
end

local function evict_oldest()
  if #entries == 0 then return end
  local old = table.remove(entries, 1)
  by_id[old.id] = nil
end

local function add(entry)
  while #entries >= max_entries do evict_oldest() end
  entries[#entries + 1] = entry
  by_id[entry.id] = entry
end

---Append a new output entry. Returns the entry.
---@param category string
---@param text string
---@param source table|nil
---@param line integer|nil
---@param column integer|nil
function M.append_output(category, text, source, line, column)
  local entry = {
    kind        = "output",
    id          = alloc_id(),
    arrival_seq = alloc_seq(),
    category    = category,
    text        = text,
    source      = source,
    line        = line,
    column      = column,
  }
  add(entry)
  return entry
end

---Append a new REPL entry in loading state. Returns the entry.
---@param expr string
---@param frame_id integer|nil
---@param session_id any|nil
---@param gen integer
function M.append_repl(expr, frame_id, session_id, gen)
  local entry = {
    kind             = "repl",
    id               = alloc_id(),
    arrival_seq      = alloc_seq(),
    expr             = expr,
    frame_id         = frame_id,
    session_id       = session_id,
    gen              = gen,
    result           = nil,
    error            = nil,
    variables_by_ref = {},
    children_meta    = {},
    expanded         = {},
  }
  add(entry)
  return entry
end

---Clear every entry (both kinds).
function M.clear()
  entries = {}
  by_id   = {}
end

-- ─── Reset ──────────────────────────────────────────────────────────────────

function M._reset()
  entries      = {}
  by_id        = {}
  next_id      = 1
  next_seq     = 1
  max_entries  = 500
  prompt_state = "no-session"
  prompt_text  = ""
end

return M
