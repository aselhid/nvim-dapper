## Why

Project rule §3.5 mandates that every visual primitive writing extmarks does so through a central, named namespace pool so cross-concern cleanup is possible without scanning. Phase 1 is about to grow several extmark-writing surfaces (inline values, source annotations, breakpoint signs, claim provenance, focused-annotation highlighting). Without the pool in place first, each view will call `nvim_create_namespace` ad-hoc, bulk cleanup will require scanning every tracked buffer, and the §3.5 rule will be unenforceable in review.

## What Changes

- Introduce a foundational `nvim-dapper.extmark_pool` module that owns all extmark namespace allocation for the plugin.
- Provide a typed allocator distinguishing two namespace scopes:
  - **Concern-scoped** — one namespace per logical concern (e.g. `inline-values`, `breakpoint-sign`), plugin-lifetime, allocated once on first request and memoized.
  - **Instance-scoped** — namespace bound to an owner lifecycle (e.g. one per investigation), explicitly retired by the caller.
- Bulk-clear operations for concern-scoped namespaces: `pool.clear(name)` across all tracked buffers, `pool.clear_in_buffer(name, buf)` for one buffer. Instance-scoped namespaces are cleared through `pool.retire(owner_id)`.
- Buffer-tracking: the pool records which buffers have ever received marks under a namespace so concern-level clear and owner retirement are O(tracked buffers) rather than O(all buffers). `pool.track(ns, buf)` is the explicit primitive; it rejects retired/manually constructed handles and refuses invalid buffer handles to close a `vim.schedule` / async-handler race window.
- A thin track-and-write helper `pool.set_extmark(ns, buf, line, col, opts)` with the same signature as `nvim_buf_set_extmark` (handle in place of namespace id) that pairs `track` with the mark write so consumers cannot forget the tracking step. `opts` is forwarded unchanged; the pool adds no styling or virtual-text surface — see design.md D8.
- Lifecycle management for instance-scoped allocations: `pool.retire(owner_id)` clears every instance namespace for that owner across its tracked buffers, drops the Lua-side handle, and resets memoization. The integer namespace id is stable per `(name, owner_id)` for the Neovim session — Neovim's `nvim_create_namespace` memoizes by name and gives no "free" primitive, so the retirement boundary is enforced by the bulk clear plus the dropped tracked set, not by id rotation. See design.md D5.
- Debug introspection API `pool.list()` reporting live namespaces, their scope, owner (if any), and tracked-buffer count — for diagnosing leaked marks.
- Contributing-rule update: direct `vim.api.nvim_create_namespace` calls outside the pool are forbidden, mirroring the existing session-manager boundary rules.

Out of scope (explicitly): any opinionated `nvim_buf_set_extmark` styling wrapper, virtual-text helpers, sign-column allocation, session/DAP/AI awareness, or persistence across Neovim sessions. The only allowed write helper is the thin `pool.set_extmark` discipline helper, which forwards Neovim's `opts` table unchanged after tracking the buffer. The pool issues IDs and clears them in bulk; consumers still own mark options and mark IDs.

## Capabilities

### New Capabilities
- `extmark-namespace-pool`: Central allocator and bulk-clear authority for all extmark namespaces in nvim-dapper. Covers concern-scoped vs instance-scoped allocation, buffer tracking for targeted cleanup, lifecycle retirement of instance-scoped namespaces, and an introspection surface for leak diagnosis.

### Modified Capabilities
<!-- None. The session-manager capability is not consumed by or coupled to the pool. -->

## Impact

- **New code:** `lua/nvim-dapper/extmark_pool/` module + tests under `tests/extmark_pool/`.
- **New docs:** `docs/extmark-pool.md` (API + scope model); section added to `docs/contributing.md` reinforcing the §3.5 rule and pointing at the pool.
- **Dependencies:** none beyond existing `vim.api`. No nvim-dap coupling. No session-manager coupling.
- **Downstream:** every future Phase 1 view that writes extmarks (inline values, breakpoint signs, source annotations, claim provenance, focused-annotation highlighting) will depend on this module. No existing module currently writes extmarks, so there is no migration burden.
- **CI:** add a lint/grep check over Lua source files that fails if `nvim_create_namespace` is called from anywhere outside `lua/nvim-dapper/extmark_pool/`.
