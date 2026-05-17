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

## Namespace Discipline

Project rule §3.5: all extmark namespaces in nvim-dapper are allocated
through `lua/nvim-dapper/extmark_pool/`. Direct calls to
`vim.api.nvim_create_namespace` from anywhere else are forbidden so that
bulk cleanup operations stay O(tracked buffers), not O(all buffers).

Two CI lint jobs enforce the boundary:

### 1. `namespace-isolation`

No file under `lua/nvim-dapper/` **outside** `lua/nvim-dapper/extmark_pool/`
may reference `nvim_create_namespace`. Use `pool.concern(name)` for
plugin-lifetime namespaces and `pool.instance(name, owner_id)` for
namespaces bound to an owner lifecycle.

**Why:** without a central allocator, each view would call
`nvim_create_namespace` ad-hoc, bulk cleanup would need to scan every
tracked buffer, and the §3.5 rule would be unenforceable in review.

### 2. `extmark-pool-imports`

Files under `lua/nvim-dapper/extmark_pool/` may not `require` `dap`, the
session manager, or any AI module. The pool's only runtime dependency is
`vim.api`.

**Why:** coupling the pool to any of those would re-introduce the same
scanning problem at a different layer, and would prevent reuse of the
pool from infrastructure that runs before the session manager initialises.

### Phase 1 View Rules

Each Phase 1 view that writes extmarks must:

1. Allocate via `pool.concern(name)` or `pool.instance(name, owner_id)`.
2. Prefer `pool.set_extmark(ns, buf, line, col, opts)` for single-mark
   writes; use `pool.track(ns, buf)` + raw `nvim_buf_set_extmark` only
   when fine-grained control is required.
3. Clear via `pool.clear(name)` / `pool.clear_in_buffer(name, buf)` for
   concern-scoped namespaces, or `pool.retire(owner_id)` for instance
   namespaces. Never call `nvim_buf_clear_namespace` against a pool-owned
   id directly — going through the pool keeps the tracked set consistent.

See [`docs/extmark-pool.md`](extmark-pool.md) for the full API.

## Reserved Future Hook

A forthcoming Phase 1 stack/threads view will need user-driven thread
selection: `manager.set_focused_thread(session_id, thread_id)`.  Do not
implement this ahead of that proposal.  The semantics are documented in
`design.md` (§D8, "Reserved future hook") so the proposal can land without
re-litigating focus semantics.
