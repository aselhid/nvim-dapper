--- Reusable view-author conventions for nvim-dapper Group A views.
---
--- This module is the SINGLE SOURCE OF TRUTH for the marker glyphs, indent
--- step, the six convention action names, empty-state wordings, loading
--- placeholder, jump-to-source policy, and the retry highlight group used by
--- the variables view and (by reference) the sibling stack/breakpoints/
--- watches views.
---
--- The returned table is frozen: any attempt to mutate it (e.g. an accidental
--- write from a sibling view) raises a clear error so the shared surface
--- cannot be corrupted at runtime.

local M_data = {
  tree = {
    indent_step       = 2,
    marker_collapsed  = "▸",
    marker_expanded   = "▾",
    indent_via_extmark = true,
  },

  -- The six convention action names. `load-more` is view-local (paging is not
  -- universal across tree views) and is intentionally NOT in this list.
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
    format          = "  loading %s…",
    highlight_group = "DapperVariablesMeta",
    atomic_replace  = true,
  },

  jump_to_source = {
    action_name           = "jump-to-source",
    target                = "previously-focused-source-window",
    fallback              = "first-non-panel-window-in-tabpage",
    no_location_behaviour = "info-notify-no-op",
  },

  retry = {
    action_name     = "retry",
    highlight_group = "DapperVariablesError",
  },

  -- Highlight groups installed via `hi default link` on first mount.
  -- Listed here so consumers can read the canonical default-link table.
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
-- requireable in non-Neovim contexts such as `lua scripts/lint.lua` parsing).
local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, vv in pairs(v) do out[k] = deepcopy(vv) end
  return out
end

-- Shape: the top-level table is a proxy whose __index returns a fresh
-- deep-copy of each child, so sibling views can iterate freely (LuaJIT's
-- ipairs / # on a real Lua table just works) while the shared surface
-- itself cannot be mutated. __newindex on the proxy rejects writes.
local function freeze(inner)
  local proxy = {}
  setmetatable(proxy, {
    __index = function(_, k)
      local v = inner[k]
      if type(v) == "table" then return deepcopy(v) end
      return v
    end,
    __newindex = function(_, k)
      error(string.format(
        "[nvim-dapper.views.variables.conventions] conventions are frozen; cannot assign field %q",
        tostring(k)
      ), 2)
    end,
    __metatable = "frozen",
  })
  return proxy
end

return freeze(M_data)
