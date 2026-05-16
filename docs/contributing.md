# Contributing to nvim-dapper

## Handler Blocking Convention

Session manager handlers run **synchronously** on nvim-dap's event thread (the
Neovim main thread).  A handler that blocks stalls subsequent handlers and the
editor.

The CI lint (`lint-blocking-handlers`) rejects any of these primitives in the
syntactic body of a function literal passed to `manager.subscribe(...)`:

- `vim.fn.system`
- `vim.fn.systemlist`
- `io.read`
- `io.popen`
- `vim.wait` with a non-zero timeout argument

**The lint is shallow by design** (design D3): it inspects only the function
literal's body, not helper functions it calls.  Therefore the convention also
applies recursively:

> **Do not call any of the above primitives from any function reachable from a
> session-manager handler**, even indirectly.

If a future real incident justifies deeper call-graph analysis (e.g. a
luacheck custom rule that walks one level into helper functions), revisit the
lint implementation.

The complementary check is a 50 ms wall-clock backstop in the unit tests
(`5.25`).  That backstop is a sanity check for accidental tight loops; the
structural lint is the load-bearing enforcement.

## Downstream Isolation Rules

Every later Phase 1 capability (`add-main-panel`, `add-variables-view`,
`add-stack-view`, `add-inline-virtual-text-values`) and the Phase 2 agent tool
registry depend on `add-dap-session-manager`.  Two CI lint jobs enforce the
isolation boundary:

### 1. `lint-dap-isolation`

No file under `lua/nvim-dapper/` **outside** `lua/nvim-dapper/session/` may
reference `dap.listeners`, `require("dap").session`, or `dap.session()`.

**Why:** every Phase 1 view that hooked nvim-dap directly would accumulate
listener leaks on mount/unmount cycles and produce divergent "current frame"
state.  The session manager absorbs all of that complexity.

### 2. `lint-event-data`

No file under `lua/nvim-dapper/` **outside** `lua/nvim-dapper/session/` may
read the `.data` field on a `dapper.SessionEvent`.

**Why:** `.data` is an escape hatch holding raw nvim-dap payloads.  Any
information a downstream consumer needs must be promoted to a named field on
the event payload so the session module's API shape remains the authoritative
contract.

## Phase 1 View Proposals

Each Phase 1 view proposal (`add-main-panel`, etc.) must:

1. Reference `add-dap-session-manager` as a dependency in its proposal.
2. Consume session state exclusively through `require("nvim-dapper.session")`.
3. Subscribe on mount; unsubscribe on unmount.
4. Use pull accessors for the initial render (not a cached copy from an
   earlier event).

See `docs/session-manager.md` for the full public API and a worked example.

## Reserved Future Hook

A forthcoming Phase 1 stack/threads view will need user-driven thread
selection: `manager.set_focused_thread(session_id, thread_id)`.  Do not
implement this ahead of that proposal.  The semantics are documented in
`design.md` (§D8, "Reserved future hook") so the proposal can land without
re-litigating focus semantics.
