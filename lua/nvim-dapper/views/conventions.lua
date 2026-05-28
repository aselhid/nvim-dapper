--- Shared view-author conventions for nvim-dapper main-panel views.
---
--- This module is the SINGLE SOURCE OF TRUTH for the marker glyphs, indent
--- step, the six universal action names, empty-state names, loading
--- placeholder, jump-to-source policy, and the retry highlight group shared
--- by the variables / stack / breakpoints / watches views (and any future
--- panel view).
---
--- The module also owns idempotent installation of the type-aware
--- `DapperVariables*` highlight family via `hi default link`. The names are
--- preserved from variables-view's prior ownership of the family because
--- renaming them would break user re-links in colorschemes.
---
--- Ownership rules (enforced by `scripts/lint.lua`):
---   * No `require` of `dap`, the session manager, the extmark pool, the
---     panel module, or any view module. Only `vim.api`.
---   * No view re-derives the conventions surface locally — sibling views
---     consume this module as peers.
---
--- The returned table is frozen: any attempt to mutate a top-level field
--- (e.g. `conventions.tree = {}`) raises a clear error so the shared
--- surface cannot be corrupted at runtime.

local M_data = {
  tree = {
    indent_step       = 2,
    marker_collapsed  = "▸",
    marker_expanded   = "▾",
    indent_via_extmark = true,
    -- Documentation tag asserted by the view-conventions spec scenario
    -- "tree documents the indent-guide rendering rule".
    indent_guide_via  = "extmark",
  },

  -- The six universal action names. `load-more` is view-local (paging is
  -- not universal across tree views) and is intentionally NOT in this
  -- list. Per-view-specific actions (`add-watch`, `remove-watch`,
  -- `edit-watch-expression`, `toggle-enabled`, `remove`,
  -- `edit-condition`, `jump-to-frame`) live on their owning views'
  -- action modules.
  actions = {
    "expand",
    "collapse",
    "expand-all-children",
    "collapse-all-children",
    "jump-to-source",
    "retry",
  },

  empty_states = {
    ["no-session"]      = "No active debug session",
    ["session-pending"] = "Waiting for stopped event…",
    ["no-data"]         = "No variables in this frame",
    highlight_group     = "DapperVariablesMeta",
    centre_horizontally = true,
  },

  loading = {
    format             = "  loading %s…",
    highlight_group    = "DapperVariablesMeta",
    atomic_replace     = true,
    atomic_replacement = true,
  },

  jump_to_source = {
    action_name           = "jump-to-source",
    name                  = "jump-to-source",
    signature             = "function(ctx, node)",
    target                = "previously-focused-source-window",
    fallback              = "first-non-panel-window-in-tabpage",
    no_location_behaviour = "info-notify-no-op",
    fallback_order = {
      "stored-candidate",
      "first-non-panel-window",
      "new-horizontal-split",
    },
  },

  retry = {
    action_name           = "retry",
    name                  = "retry",
    signature             = "function(ctx, node)",
    highlight_group       = "DapperVariablesError",
    error_highlight_group = "DapperVariablesError",
  },

  -- Single-in-flight DAP request queue contract (add-repl-view §view-conventions).
  -- Each view that issues DAP requests enforces this: at most one request
  -- in flight at a time, serialised across all DAP command kinds the view
  -- issues (evaluate + variables from the same view do NOT run concurrently).
  fetch_policy = {
    max_in_flight            = 1,
    cross_command_serialised = true,
  },

  -- Generation-counter staleness contract. Each view bumps a monotonic
  -- counter on its own taxonomy of session events and captures the counter
  -- at request issue time; the response handler drops the response if the
  -- captured generation is strictly less than the current generation.
  staleness = {
    mechanism      = "generation-counter",
    drop_when      = "captured_gen < current_gen",
    taxonomy_owner = "view",
  },

  -- Terminate-time rendered-state retention convention. Views with across-
  -- session rendered state (REPL transcript, output log) accept a boolean
  -- `clear_on_terminate` option (default false = retain). Views that
  -- re-render from current adapter state each pause (variables, stack,
  -- breakpoints) MUST NOT expose this option.
  clear_on_terminate = {
    default    = false,
    applies_to = "views with across-session rendered state",
  },

  -- TextChanged guard pattern for views with a user-editable region inside
  -- an otherwise read-only buffer. Buffer is kept `modifiable = true`;
  -- a TextChanged + TextChangedI autocmd compares non-editable lines against
  -- authoritative internal state and re-renders via vim.schedule on divergence.
  editable_region = {
    mechanism       = "TextChanged-guard",
    modifiable      = true,
    recursion_guard = "reverting-flag",
    schedule_via    = "vim.schedule",
  },

  -- Highlight groups installed via `hi default link` at first require by
  -- `_install_highlights()` below. Listed here so consumers can read the
  -- canonical default-link table for documentation / introspection.
  highlights = {
    { group = "DapperVariablesString",   link = "String"          },
    { group = "DapperVariablesNumber",   link = "Number"          },
    { group = "DapperVariablesBoolean",  link = "Boolean"         },
    { group = "DapperVariablesFunction", link = "Function"        },
    { group = "DapperVariablesNullish",  link = "Constant"        },
    { group = "DapperVariablesObject",   link = "Type"            },
    { group = "DapperVariablesError",    link = "DiagnosticError" },
    { group = "DapperVariablesName",     link = "Identifier"      },
    { group = "DapperVariablesMeta",     link = "Comment"         },
  },
}

-- Deep copy that does not rely on `vim.deepcopy` (the module must be
-- requireable in non-Neovim contexts such as `lua scripts/lint.lua`).
local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, vv in pairs(v) do out[k] = deepcopy(vv) end
  return out
end

-- ─── Frozen-table proxy ────────────────────────────────────────────────────
--
-- Top-level access returns a fresh deep-copy of each child table, so sibling
-- views can iterate freely (LuaJIT's `ipairs` / `#` on a real Lua table just
-- works) while the shared surface itself cannot be mutated. `__newindex` on
-- the proxy rejects writes.

-- ─── Highlight default-link installation ───────────────────────────────────
--
-- `hi default link X Y` is itself idempotent against user re-links: a user
-- who has linked `DapperVariablesString` to `@string` in their colorscheme
-- is unaffected by re-install (the `default` modifier yields to any
-- concrete `hi link`). The `installed` flag is a documentation aid that
-- short-circuits the loop on the common re-require path.

local HIGHLIGHT_AUGROUP_NAME = "DapperViewConventionsHighlights"

local installed = false
local highlight_augroup = nil
local colorscheme_autocmd_installed = false

local function _install_highlights(force)
  if installed and not force then return end
  if not (vim and vim.cmd) then
    -- The module remains requireable from stock Lua (e.g. lint scripts);
    -- highlight installation is a no-op in that context.
    installed = true
    return
  end
  for _, entry in ipairs(M_data.highlights) do
    vim.cmd(string.format("hi default link %s %s", entry.group, entry.link))
  end
  installed = true
end

local function install_colorscheme_autocmd()
  if not (vim and vim.api and vim.api.nvim_create_autocmd) then return end
  if colorscheme_autocmd_installed then return end
  highlight_augroup = vim.api.nvim_create_augroup(HIGHLIGHT_AUGROUP_NAME, { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = highlight_augroup,
    callback = function()
      _install_highlights(true)
    end,
  })
  colorscheme_autocmd_installed = true
end

-- Test-only hook. Forcibly clears the type-aware highlight family and
-- re-runs the install so a test that has mucked with the groups (e.g.
-- via `nvim_set_hl(0, X, {})`, which puts X in a "cleared" state that
-- silently blocks `hi default link`) can return the module to its
-- pristine state. The `hi clear` step is what makes the public spec
-- scenario "_reset re-installs the defaults" honour-able; the gentle
-- `hi default link` on its own would not overcome an explicitly-cleared
-- group.
--
-- Matches the precedent set by `extmark_pool._reset()` and every view's
-- `_reset()`. Never invoked from the public path — production code uses
-- `_install_highlights()` directly, which is idempotent against user
-- re-links by Neovim's `hi default link` semantics.
local function _reset()
  if highlight_augroup ~= nil and vim and vim.api then
    pcall(vim.api.nvim_clear_autocmds, { group = highlight_augroup })
  end
  highlight_augroup = nil
  colorscheme_autocmd_installed = false
  if vim and vim.cmd then
    for _, entry in ipairs(M_data.highlights) do
      pcall(function() vim.cmd("hi clear " .. entry.group) end)
    end
  end
  installed = false
  _install_highlights()
  install_colorscheme_autocmd()
end

local function freeze(inner)
  local proxy = {}
  setmetatable(proxy, {
    __index = function(_, k)
      if k == "_install_highlights" then return _install_highlights end
      if k == "_reset" then return _reset end
      local v = inner[k]
      if type(v) == "table" then return deepcopy(v) end
      return v
    end,
    __newindex = function(_, k)
      error(string.format(
        "[nvim-dapper.views.conventions] conventions are frozen; cannot assign field %q",
        tostring(k)
      ), 2)
    end,
    __metatable = "frozen",
  })
  return proxy
end

local M = freeze(M_data)

-- Install at first require (singleton via Lua's `package.loaded` cache).
_install_highlights()
install_colorscheme_autocmd()

return M
