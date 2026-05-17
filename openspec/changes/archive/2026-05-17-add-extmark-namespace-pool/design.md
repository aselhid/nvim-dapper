## Context

Project rule §3.5 requires every extmark-writing primitive to allocate its namespace through a central pool so that cross-concern cleanup is possible without scanning every buffer. No such pool exists yet, and no module in `lua/nvim-dapper/` currently writes extmarks — so this change is greenfield foundational work, not a migration.

The pool is a peer of the session manager, not a consumer of it. UI views (inline values, breakpoint signs, claim provenance, source annotations, focused-annotation highlighting) will consume *both* independently. The pool deliberately knows nothing about DAP sessions, threads, frames, or AI claims; coupling it to any of those would re-introduce the same scanning problem at a different layer.

Constraint: the API must be ergonomic enough that view authors reach for it instinctively rather than calling `vim.api.nvim_create_namespace` directly. A CI grep is the enforcement floor, but the API surface is the actual incentive.

## Goals / Non-Goals

**Goals:**
- Single allocator for all nvim-dapper extmark namespaces.
- Distinguish plugin-lifetime *concern-scoped* namespaces from owner-lifetime *instance-scoped* namespaces at the type level, so callers cannot accidentally leak instance namespaces.
- O(tracked-buffers) bulk clear per namespace, never O(all-buffers).
- Predictable retirement of instance-scoped namespaces with no dangling marks after retire returns.
- Introspection sufficient to diagnose a leak in a live session (`pool.list()`).
- Zero coupling to nvim-dap, the session manager, or any AI surface.

**Non-Goals:**
- Opinionated wrapping of `nvim_buf_set_extmark`, virtual-text helpers, sign-column allocation, or highlight-group registration. The pool may provide a thin `set_extmark` discipline helper that forwards `opts` unchanged; styling and mark semantics remain the consumer's responsibility.
- Persistence across Neovim sessions. Namespaces are recreated fresh on plugin load.
- Per-mark lifecycle. Mark IDs are the consumer's problem; only namespace IDs are pooled.
- Tracking which marks exist in which buffers at the mark-ID level. Tracking lives at the *buffer-set per namespace* level — enough for bulk clear, no more.
- Coordinating extmark IDs *within* a namespace is out of scope at this layer; view-level helpers can add it if a real need emerges.

## Decisions

### D1. Two scope kinds expressed as distinct constructors

`pool.concern(name)` returns a `Namespace` handle for a plugin-lifetime, memoized namespace. Repeated calls with the same `name` return the same handle.

`pool.instance(name, owner_id)` returns a fresh `Namespace` handle scoped to `owner_id`. The same `(name, owner_id)` pair returns the same handle until `pool.retire(owner_id)` is called.

**Input constraint on `name` and `owner_id`:** neither argument may contain `:`. The pool composes its Neovim-level registry name as `"nvim-dapper:" .. name` (concern) or `"nvim-dapper:" .. name .. ":" .. owner_id` (instance), and `:` is the separator that keeps the composed name unambiguous. The allocators reject inputs violating this with a clear error, so the constraint is visible at the call site rather than as a silent namespace-collision bug.

**Why two constructors instead of one with a flag:** the lifetime contract differs. A concern handle is never retired; an instance handle *must* be retired. Splitting the constructors makes accidental misuse a type-shaped error in review, and lets `retire` operate on an owner key that has no meaning for concern-scoped allocations.

**Alternative considered:** single `pool.get(name, opts)` returning the same handle type. Rejected — collapses the distinction the project rule cares about, and makes "is this leaking?" harder to read in calling code.

### D2. The handle is opaque, not a raw integer

`Namespace` is a small table `{ id = <integer>, name = <string>, scope = "concern"|"instance", owner = <string|nil> }`. Consumers pass `ns.id` to `vim.api.nvim_buf_set_extmark`. The table is opaque and immutable from the caller's perspective: callers must not construct or mutate handles manually.

**Why a table rather than returning the bare integer:** the introspection API (`pool.list()`) and the bulk-clear API need scope/owner metadata, and a handle gives us one obvious place to read it. The `id` field stays trivially accessible so the ergonomics of the raw API are preserved.

### D3. Buffer tracking is mark-write triggered, via an explicit `track` call

Consumers call `pool.track(ns, buf)` immediately before writing the first mark of a given namespace into a buffer. Subsequent `track` calls for the same `(ns, buf)` are O(1) no-ops. `track` first validates that `ns` is a live handle currently owned by the pool, then calls `nvim_buf_is_valid(buf)` and refuses to add invalid buffers — see "Validity check inside `track`" below. Invalid or retired handles are programmer errors and MUST raise a clear error; invalid buffers are runtime races and are silently refused.

**Live-handle check inside `track`:** before touching buffer state, `track` MUST confirm that the handle is one of the currently live concern or instance handles. This prevents a stale instance handle retained by a consumer after `pool.retire(owner_id)` from silently creating a new `tracked[old_handle]` bucket and writing marks under an already-retired namespace id. The same validation is used by `pool.set_extmark`.

**Validity check inside `track`:** if `nvim_buf_is_valid(buf)` is false, `track` returns without modifying the tracked set. This closes a slow-leak window: between a consumer obtaining `buf`, calling `pool.track`, and writing the extmark, the buffer can be wiped (Neovim is single-threaded, but `vim.schedule`, deferred LSP handlers, and async DAP responses all open windows where a buffer disappears). If `track` ran *after* `BufWipeout` fired, the buffer would land in the tracked set with no event left to remove it — a permanent stale entry. Refusing invalid buffers makes the race benign: the consumer's subsequent `nvim_buf_set_extmark` will itself fail loudly on the invalid handle, which is the correct surfacing.

**Why explicit (`track` + raw `nvim_buf_set_extmark`) rather than only wrapping the extmark write:** wrapping with a *styling* surface (virtual-text helpers, sign-column allocation, highlight-group registration) is rejected — that drags concerns into the pool that violate the non-goals. But a thin *discipline enforcer* that forwards `opts` unchanged is a different shape; see D8 for the `pool.set_extmark` helper that pairs `track` and `nvim_buf_set_extmark` without growing the styling surface. The explicit `track` API still exists for callers that need fine-grained control (e.g. tracking a buffer ahead of a conditional write, or pairing with a non-standard extmark API).

**Alternative considered:** scan via `nvim_buf_get_extmarks` at clear time across all buffers. Rejected — that is exactly the O(all-buffers) scan §3.5 exists to forbid.

**Alternative considered:** auto-untrack via `BufWipeout` autocmd. **Adopted** — the pool installs a single `BufWipeout` autocmd on init that removes the wiped buffer from every tracked set. This costs O(namespaces) per wipeout, which is small (single digits) and bounded by concerns + live investigations. The handler MUST read the wiped buffer from the autocmd callback's `ev.buf` (equivalent to `<abuf>`); `nvim_get_current_buf()` returns the current buffer `%`, which the Neovim docs explicitly warn is *not* the target of `<afile>`/`<abuf>` events.

### D4. `clear(name)` walks tracked buffers and calls `nvim_buf_clear_namespace`

```
for each buf in tracked[ns]:
  if nvim_buf_is_valid(buf):
    nvim_buf_clear_namespace(buf, ns.id, 0, -1)
tracked[ns] = {}
```

`clear(name)` and `clear_in_buffer(name, buf)` are concern-scoped public APIs: `name` is resolved against `pool.concern(name)`. `clear_in_buffer(name, buf)` clears just that buffer and removes it from `tracked[ns]`. Instance namespaces are cleared through `pool.retire(owner_id)` or an internal helper that accepts a live handle, not through the public name-only clear API.

**Why empty the tracked set on `clear`:** after a bulk clear there are no marks in any of those buffers under this namespace, so the set is by definition empty. Keeping stale entries would make the next clear redundantly walk dead buffers.

**Why the `nvim_buf_is_valid` skip is load-bearing, not paranoia:** `BufWipeout` covers the normal wipe path, but it does not cover (a) buffers wiped during `noautocmd` windows, (b) reloads where the autocmd is briefly de-registered between `_reset()` and `_setup()`, or (c) `:bwipe!` issued during plugin reload. The validity check turns those edge cases into silent skips instead of `E5108: Invalid buffer id` raises. The companion behavior — *also* dropping the invalid buffer from the tracked set — is what keeps the tracked set from accumulating dead handles across these windows; task 4.1 spells out the loop pattern explicitly.

### D5. `retire(owner_id)` clears every instance-scoped namespace for that owner and forgets the handles

After retire, the Lua-side state for `owner_id` is gone: the handle table, the tracked-buffer set, and the entry in `instances[owner_id]`. Any previously returned instance handle for that owner is retired and MUST be rejected by `pool.track` / `pool.set_extmark` with a clear programmer-error message. A subsequent `pool.instance(name, owner_id)` returns a *fresh handle table* wrapping the *same integer id* that Neovim originally assigned.

**Why id stability rather than fresh ids on re-allocation:** `vim.api.nvim_create_namespace` memoizes by the name string at the Neovim level — it has no "free" or "rename" primitive, so calling it again with the same prefixed name returns the original integer. We could fight this with counter-suffixed names (genuine new id per retirement) or anonymous namespaces (no name in `nvim_get_namespaces()`), but both pay a real cost — growing debug-visible name lists or losing the debug name entirely — for a property the rest of the design doesn't need.

What `retire` actually guarantees is therefore: (a) every tracked buffer for every instance namespace under `owner_id` is cleared via `nvim_buf_clear_namespace`, (b) the Lua-side handle and tracked set are dropped so the next `pool.instance(name, owner_id)` call rebuilds them from scratch. The integer id is stable per `(name, owner_id)` for the lifetime of the Neovim session.

**Why this is safe:** the only way a stale mark could appear under a re-issued handle is if a consumer wrote an extmark without calling `pool.track`, and that discipline violation is exactly what the rule in §3.5 and the `track`-first contract in D3 are designed to prevent. The retirement boundary is enforced by the bulk clear, not by id rotation.

**Future extension (not in v1):** if a consumer ever needs genuine id-isolation across retire (e.g. a debugging surface that wants to assert "no mark from the previous incarnation can ever match this id"), the non-breaking path is a `pool.reissue(name, owner_id)` or a `pool.instance(name, owner_id, { fresh = true })` flag that opts the allocation into counter-suffixed names (`":<name>:<owner_id>#<n>"`). Recording the path here so a future revision doesn't relitigate the option space; not added now because no in-tree consumer needs it.

### D6. Single global instance, no factory

`require("nvim-dapper.extmark_pool")` returns the singleton. The pool's state is module-local. Tests reset it via a `_reset()` private export (mirroring the session manager's test-hook pattern).

**Why a singleton:** the rule §3.5 is plugin-wide, not per-feature. Multiple pool instances would defeat the bulk-clear contract — `clear("inline-values")` must clear *the* inline-values namespace, not whichever pool instance the caller happens to hold.

**Test-runner assumption:** `_reset()` is safe under sequential test execution (plenary.busted, mini.test — the standard Neovim plugin test runners, both single-threaded within a Neovim instance). It is *not* safe under parallel test execution that shares process state; if a future test setup adds parallelism, it must isolate per-test Neovim instances rather than relying on `_reset()` for in-process isolation.

### D7. CI enforcement: grep, not lint plugin

A shell check in `scripts/` (or wired into the existing test script) that fails if `nvim_create_namespace` appears in Lua source files outside `lua/nvim-dapper/extmark_pool/`. The check should avoid scanning docs and generated files so documentation examples do not break CI.

**Why grep over a Lua-aware linter:** the rule is a textual prohibition with no edge cases worth ASTs. A two-line grep is auditable in review; a lint plugin is not.

### D8. `pool.set_extmark(ns, buf, line, col, opts)` ships as a thin discipline enforcer

Signature exactly mirrors `vim.api.nvim_buf_set_extmark` with the `Namespace` handle in front and the underlying namespace id elided. Behavior is `pool.track(ns, buf); return vim.api.nvim_buf_set_extmark(buf, ns.id, line, col, opts)`. Return value is the mark id, identical to the underlying API. No extra parameters, no convenience kwargs, no batching.

**Why this isn't the "wrapping" D3 rejected:** the rejected shape was a wrapper that *grows a styling surface* — opinionated kwargs for virtual text, highlight groups, sign-column allocation, etc. That would violate the non-goals. A discipline enforcer that forwards `opts` unchanged is structurally different: `opts` remains the Neovim API's option table, the pool adds nothing to it, and the only behavior the helper contributes is the pairing of `track` with the mark write. This makes the correct path the easy path — the failure mode the design's risk section worries about (consumers forget `track`, mark is written, bulk clear silently misses it) cannot occur when `set_extmark` is used.

**Why not batching:** there is no `nvim_buf_set_extmark_many` primitive in Neovim, so any batch helper would be a Lua-level loop with no real win over the consumer writing its own loop around `pool.set_extmark`. `track`'s idempotence makes the per-iteration cost O(1) after the first call. If a future need wants something richer (mark-id pooling, batched compute-then-write patterns), that is a new function, not a breaking change to this one.

**`pool.track` is not deprecated by this:** callers that need fine-grained control — tracking a buffer ahead of a conditional write, pairing with a non-standard extmark API, or recording a buffer that was populated through some other path — continue to call `pool.track` directly. The two coexist.

**Prefix-collision caveat:** the `"nvim-dapper:"` prefix on registry names is a *convention*, not a guarantee of isolation. Other code in the user's Neovim — plugins, LSP integrations, dotfiles — can create a namespace with the same composed name and `nvim_create_namespace` will memoize them to the same id. The pool's introspection invariants ("two `pool.concern(name)` calls give the same id," "two distinct names give distinct ids") hold within the pool's view of the world. We do not attempt cross-process or cross-plugin namespace isolation because Neovim's namespace API does not support it; the prefix is sufficient to prevent accidental collisions in practice.

## Risks / Trade-offs

- **[Risk] Consumers forget `track` and bulk clear silently misses their buffers.** → Mitigation: ship `pool.set_extmark` (D8) as the recommended path so the discipline is enforced at the helper level for the common case; document `pool.track` as the mandatory first call for callers that need the explicit primitive; surface leaks via `pool.list()`'s `tracked_buffers` / `valid_buffer_count` fields so accumulating-but-mostly-invalid sets are visible during development; add a test that asserts the discipline on the in-tree consumers as they land. Future option (not v1): once a logging facility lands, a debug-mode assertion on `clear` ("namespace `X` cleared but tracked set was empty — did a consumer forget `track`?") is the natural place to catch this.
- **[Risk] `BufWipeout` autocmd fires after our handlers have torn down on plugin reload.** → Mitigation: pool exposes an idempotent `_setup()`; the autocmd is registered under a stable augroup and re-registered on `_reset()`.
- **[Risk] Instance-scoped allocations leak if the owner forgets to call `retire`.** → Mitigation: `pool.list()` surfaces orphaned-looking instances (live for longer than any concern); document the retirement contract at the call site of `pool.instance`. We do not attempt automatic retirement — owner lifecycles vary too widely (investigations, panels, transient overlays) for a one-size policy.
- **[Trade-off] Explicit `track` is one extra line per buffer-namespace pair when callers cannot use `pool.set_extmark`.** → Accepted; the alternative is an opinionated styling wrapper around `nvim_buf_set_extmark`, which would drag virtual-text/sign/highlight policy into the pool and violate the non-goals.
- **[Trade-off] No mark-ID pooling.** → Accepted; out of scope at this layer. View-level helpers can layer it on later without changing this module.

## Migration Plan

Not applicable in the conventional sense — no extmark-writing code exists in the plugin today. The "migration" is forward-only:

1. Land this module.
2. Land the CI grep at the same time so no future PR can introduce ad-hoc `nvim_create_namespace`.
3. Update `docs/contributing.md` with the boundary rule, in the same style as the existing session-manager boundary rules.

Rollback: revert the module commit. No external surface, no persistence, no state outside the plugin's own runtime.

## Open Questions

None for v1. `pool.list()` reports live namespaces even when their tracked-buffer set is empty, so callers can distinguish "allocated but currently empty" from "never allocated".

## Decided extensions (not yet shipped)

- **Logging seam.** The pool exposes a no-op `pool._log = function(event, ...) end` that a future logging facility can replace. Call sites: `allocate` (with scope, name, owner, id), `retire` (with owner, count of namespaces dropped), and `clear` (with name, tracked-buffer count at clear time, including the "cleared with empty tracked set" debug signal from the risk table). Adding the seam now costs nothing if unused and avoids retrofitting call-site coverage later.
