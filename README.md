# nvim-dapper

A debugging environment for Neovim, built on top of `nvim-dap`, targeting
JavaScript/TypeScript first via `vscode-js-debug`, with optional LLM-assisted
investigation as a layered feature.

> **Status:** Phase 1 in progress — session manager landed.

## Requirements

- Neovim 0.10+
- [nvim-dap](https://github.com/mfussenegger/nvim-dap) **≥ 0.8.0**
  (minimum version verified against commit `d5b09c2`, 2024-01; the
  `vscode-js-debug` smoke test is the canary for upstream drift)
- [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) (test runner)
- [vscode-js-debug](https://github.com/microsoft/vscode-js-debug) (smoke tests and JS/TS debugging)

## Session Manager

`lua/nvim-dapper/session/` is the first shipped capability.  It is the
single source of truth for live nvim-dap session state:

- **Typed event stream** — `session_started`, `session_terminated`, `stopped`,
  `continued`, `thread_changed`, `frame_changed`, `focus_changed`, `output`,
  `adapter_failed`, `attach_failed`.
- **Subscriber-keyed subscriptions** — `subscribe(id, handler)` /
  `unsubscribe(id)`.  Teardown is atomic per subscriber id, making
  mount/unmount listener-leak-free.
- **Pull accessors** — `current_session()`, `current_thread()`,
  `current_frame()`, `is_paused()`, `is_running()`.  Updated before each
  dispatch so handlers see the new state synchronously.
- **Multi-session aware** — observes all live nvim-dap sessions, follows
  nvim-dap's own focus policy (most recent `stopped` wins), emits
  `focus_changed` when focus shifts.
- **Infrastructure-failure events** — `adapter_failed` and `attach_failed`
  with discriminating `reason` fields; no silent failure.

See [`docs/session-manager.md`](docs/session-manager.md) for the full API,
event payload shape, and the thread focus model.

### Usage

```lua
local session = require("nvim-dapper.session")

-- Mount
session.subscribe("my-view", function(event)
  if event.kind == "stopped" then
    local frame = session.current_frame()  -- pull state inside handler
    -- render ...
  elseif event.kind == "session_terminated" then
    -- clear ...
  end
end)

-- Unmount
session.unsubscribe("my-view")
```

### Downstream Rules (CI-enforced)

- **Never** import `dap.listeners` or call `dap.session()` from outside
  `lua/nvim-dapper/session/`.
- **Never** read `event.data` from a `dapper.SessionEvent` outside
  `lua/nvim-dapper/session/`.
- **Never** call blocking primitives (`vim.fn.system`, `io.read`, …) from any
  function reachable from a handler.

See [`docs/contributing.md`](docs/contributing.md) for details.

## Running Tests

```sh
# Unit tests (no adapter required)
nvim --headless \
  -u tests/minimal_init.lua \
  -c "lua require('plenary.test_harness').test_directory('tests/session/', { sequential = true })" \
  -c "qa!"

# Smoke test (requires vscode-js-debug)
VSCODEJSDEBUG=/path/to/ms-vscode.js-debug/extension \
nvim --headless \
  -u tests/minimal_init.lua \
  -c "lua require('plenary.test_harness').test_directory('tests/session/', { sequential = true, pattern = 'smoke_spec' })" \
  -c "qa!"
```

## Roadmap

- **Phase 1:** Session manager ✓ → main panel → variables view → stack view
  → inline virtual text values
- **Phase 2:** Agent tool registry, `attach_and_pause_at` primitive,
  multi-session controller
