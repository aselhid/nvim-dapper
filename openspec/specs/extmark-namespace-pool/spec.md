# extmark-namespace-pool Specification

## Purpose

The extmark namespace pool is the sole allocator and bulk-clear authority
for `vim.api.nvim_create_namespace` calls within `nvim-dapper`. It owns
concern-scoped (plugin-lifetime) and instance-scoped (owner-lifecycle)
namespace allocation, maintains per-namespace buffer tracking so bulk
cleanup is O(tracked buffers) rather than O(all buffers), and provides
an introspection surface for diagnosing leaked marks. The pool has no
coupling to nvim-dap, the session manager, or any AI surface; its only
runtime dependency is `vim.api`.

## Requirements

### Requirement: Central namespace allocation

The plugin SHALL expose a single `extmark_pool` module that is the sole allocator of `vim.api.nvim_create_namespace` calls within the nvim-dapper codebase. Direct calls to `vim.api.nvim_create_namespace` in Lua source files outside `lua/nvim-dapper/extmark_pool/` MUST be rejected by CI.

#### Scenario: Concern-scoped allocation is memoized
- **WHEN** a caller invokes `pool.concern("inline-values")` and later invokes `pool.concern("inline-values")` again
- **THEN** both calls return a handle whose `id` field is the same integer

#### Scenario: Distinct concern names yield distinct namespaces
- **WHEN** a caller invokes `pool.concern("inline-values")` and `pool.concern("breakpoint-sign")`
- **THEN** the two returned handles MUST have different `id` values

#### Scenario: CI rejects ad-hoc namespace creation
- **WHEN** any Lua source file outside `lua/nvim-dapper/extmark_pool/` contains a call to `nvim_create_namespace`
- **THEN** the CI namespace-discipline check MUST fail with a message pointing at the offending file

### Requirement: Two distinct scope kinds

The pool SHALL expose `pool.concern(name)` for plugin-lifetime namespaces and `pool.instance(name, owner_id)` for namespaces bound to an owner lifecycle. The two MUST be separate functions, not a single function with a flag, so misuse is visible at the call site.

#### Scenario: Concern handle reports its scope
- **WHEN** a caller invokes `pool.concern("inline-values")`
- **THEN** the returned handle's `scope` field equals `"concern"` and its `owner` field is `nil`

#### Scenario: Instance handle reports its scope and owner
- **WHEN** a caller invokes `pool.instance("claim-provenance", "investigation-42")`
- **THEN** the returned handle's `scope` field equals `"instance"` and its `owner` field equals `"investigation-42"`

#### Scenario: Instance allocations are memoized per owner
- **WHEN** a caller invokes `pool.instance("claim-provenance", "investigation-42")` twice without an intervening retire
- **THEN** both calls return a handle with the same `id` (after `pool.retire(owner_id)` the memoization is reset; see the retirement requirement below for the contract on re-allocation)

#### Scenario: Instance allocations differ across owners
- **WHEN** a caller invokes `pool.instance("claim-provenance", "investigation-42")` and `pool.instance("claim-provenance", "investigation-43")`
- **THEN** the two returned handles MUST have different `id` values

### Requirement: Buffer tracking for targeted bulk clear

The pool SHALL maintain a per-namespace set of buffers known to contain marks under that namespace, populated via an explicit `pool.track(ns, buf)` call. `pool.track` and `pool.set_extmark` MUST reject handles that are not currently live handles owned by the pool, including stale instance handles retained after `pool.retire(owner_id)`. Bulk clear operations MUST iterate only this set and MUST NOT scan all buffers.

#### Scenario: track records the buffer
- **WHEN** a caller invokes `pool.track(ns, buf)` for a valid buffer `buf` and a live namespace handle `ns`
- **THEN** subsequent introspection MUST report `buf` as tracked under `ns`

#### Scenario: track is idempotent
- **WHEN** a caller invokes `pool.track(ns, buf)` twice for a valid buffer `buf`
- **THEN** `buf` MUST appear exactly once in the tracked set for `ns`

#### Scenario: track refuses invalid buffers
- **WHEN** a caller invokes `pool.track(ns, buf)` for a live namespace handle `ns` and a `buf` where `nvim_buf_is_valid(buf)` is false
- **THEN** the tracked set for `ns` MUST NOT contain `buf` after the call, and the call MUST return without raising

#### Scenario: track rejects retired handles
- **WHEN** a caller stores an instance handle, invokes `pool.retire(owner_id)`, and later invokes `pool.track(old_ns, buf)` with the retired handle
- **THEN** the call MUST raise a clear programmer-error message and MUST NOT create a new tracked set for the retired handle

#### Scenario: Wiped buffers are untracked automatically
- **WHEN** a buffer that was tracked under one or more namespaces is wiped via `BufWipeout` while the editor's current buffer (`%`) is a *different* buffer than the one being wiped
- **THEN** the wiped buffer MUST be removed from every tracked set without an explicit caller action (this scenario specifically exercises the autocmd-handler obligation to read the target from `ev.buf` / `<abuf>`, not from `nvim_get_current_buf()`)

### Requirement: Bulk clear operations

The pool SHALL expose `pool.clear(name)` to clear a concern-scoped namespace across all tracked buffers and `pool.clear_in_buffer(name, buf)` to clear that concern-scoped namespace within one buffer. Instance-scoped namespaces are cleared by `pool.retire(owner_id)`, not by the public name-only clear API. After a successful clear, the tracked set MUST reflect the cleared state.

#### Scenario: clear walks only tracked buffers
- **WHEN** namespace `"inline-values"` is tracked in buffers `{3, 7}` and the caller invokes `pool.clear("inline-values")`
- **THEN** the pool MUST call `nvim_buf_clear_namespace` exactly twice — once for buffer `3` and once for buffer `7` — and MUST NOT call it for any other buffer

#### Scenario: clear empties the tracked set
- **WHEN** `pool.clear("inline-values")` returns successfully
- **THEN** the tracked-buffer set for `"inline-values"` MUST be empty

#### Scenario: clear skips invalid buffers
- **WHEN** the tracked set contains a buffer handle that is no longer valid
- **THEN** `pool.clear` MUST skip that buffer without raising and MUST remove it from the tracked set

#### Scenario: clear_in_buffer updates only that buffer
- **WHEN** namespace `"inline-values"` is tracked in buffers `{3, 7}` and the caller invokes `pool.clear_in_buffer("inline-values", 3)`
- **THEN** buffer `3` MUST be cleared and removed from the tracked set, and buffer `7` MUST remain tracked

### Requirement: Track-and-write helper

The pool SHALL expose `pool.set_extmark(ns, buf, line, col, opts)` whose signature mirrors `vim.api.nvim_buf_set_extmark` with the `Namespace` handle in place of the namespace id. It MUST call `pool.track(ns, buf)` and then `vim.api.nvim_buf_set_extmark(buf, ns.id, line, col, opts)` and return the mark id from the underlying API. It MUST NOT add, remove, default, or interpret any field of `opts`.

#### Scenario: set_extmark tracks the buffer and returns the mark id
- **WHEN** a caller invokes `pool.set_extmark(ns, buf, 10, 0, { virt_text = {...} })` for a freshly allocated `ns` and a valid buffer `buf`
- **THEN** `buf` MUST appear in the tracked set for `ns`, the underlying `nvim_buf_set_extmark` MUST be called exactly once with the same `buf`, `ns.id`, `line`, `col`, and `opts`, and the return value MUST be the mark id from that call

#### Scenario: set_extmark forwards opts unchanged
- **WHEN** a caller invokes `pool.set_extmark(ns, buf, line, col, opts)` with an arbitrary `opts` table
- **THEN** the `opts` table passed to `nvim_buf_set_extmark` MUST be identical (same table reference) to the one received by `pool.set_extmark`

#### Scenario: set_extmark rejects retired handles
- **WHEN** a caller stores an instance handle, invokes `pool.retire(owner_id)`, and later invokes `pool.set_extmark(old_ns, buf, line, col, opts)` with the retired handle
- **THEN** the call MUST raise a clear programmer-error message before writing any extmark

### Requirement: Instance retirement

The pool SHALL expose `pool.retire(owner_id)` which clears every instance-scoped namespace allocated under `owner_id` across its tracked buffers, drops the handles, and drops the tracked sets.

#### Scenario: retire clears all instance namespaces for the owner
- **WHEN** two instance namespaces have been allocated for `owner_id = "investigation-42"` and the caller invokes `pool.retire("investigation-42")`
- **THEN** both namespaces MUST be cleared from every buffer they were tracked in

#### Scenario: Re-allocation after retire returns a fresh handle table
- **WHEN** a caller invokes `pool.instance("x", "investigation-42")`, then `pool.retire("investigation-42")`, then `pool.instance("x", "investigation-42")` again
- **THEN** the third call MUST return a handle table distinct from the first (i.e. `handle1 ~= handle3` by reference) with an empty tracked-buffer set, and the integer `id` field is expected to be equal to the first handle's `id` for named namespaces in current Neovim (Neovim's `nvim_create_namespace` memoizes by name; the retirement boundary is enforced by clearing tracked buffers and dropping Lua-side state, not by id rotation)

#### Scenario: retire on an unknown owner is a no-op
- **WHEN** a caller invokes `pool.retire("never-allocated")`
- **THEN** the call MUST return without raising and MUST NOT alter any other state

### Requirement: Introspection API

The pool SHALL expose `pool.list()` returning a snapshot describing every live namespace. Each entry MUST contain: `name`, `scope`, `owner` (or `nil`), `tracked_buffers` (array of buffer handles currently in the tracked set), `tracked_buffer_count` (length of that array), and `valid_buffer_count` (count of buffers in `tracked_buffers` for which `nvim_buf_is_valid` returns true at snapshot time). The snapshot MUST NOT include retired namespaces.

#### Scenario: list reports a live concern namespace with buffer detail
- **WHEN** `pool.concern("inline-values")` has been called and `pool.track` has registered buffers `3` and `7`, both valid
- **THEN** `pool.list()` MUST include an entry with `name = "inline-values"`, `scope = "concern"`, `owner = nil`, `tracked_buffers` containing exactly `{3, 7}` (order unspecified), `tracked_buffer_count = 2`, and `valid_buffer_count = 2`

#### Scenario: list distinguishes valid from invalid tracked buffers
- **WHEN** a namespace's tracked set contains both a valid buffer and a buffer that has since become invalid (e.g. wiped during a `noautocmd` window before `BufWipeout` could fire)
- **THEN** the entry's `tracked_buffer_count` MUST reflect both buffers and `valid_buffer_count` MUST reflect only the valid one — the discrepancy is the leak-diagnosis signal

#### Scenario: list excludes retired instance namespaces
- **WHEN** an instance namespace has been allocated and then retired
- **THEN** `pool.list()` MUST NOT include an entry for that namespace

### Requirement: Singleton with test reset hook

The pool SHALL be a module-level singleton. It MUST expose a private `_reset()` function used by the test suite to return the pool to a pristine state between tests; `_reset()` MUST NOT be part of the public API surface documented for plugin consumers.

#### Scenario: Singleton identity across requires
- **WHEN** two callers each `require("nvim-dapper.extmark_pool")`
- **THEN** they MUST receive the same module table

#### Scenario: _reset clears all state
- **WHEN** several allocations and tracks have occurred and a test invokes `_reset()`
- **THEN** `pool.list()` MUST return an empty snapshot and the `BufWipeout` autocmd MUST be re-registered idempotently

### Requirement: No coupling to DAP, session manager, or AI surfaces

The `extmark_pool` module MUST NOT import `dap`, the nvim-dapper session manager, or any AI/agent module. Its only runtime dependency is `vim.api`.

#### Scenario: Import audit
- **WHEN** a static check inspects the `require` calls in `lua/nvim-dapper/extmark_pool/`
- **THEN** the only allowed external requires are within the Neovim standard library (`vim.*`); imports of `dap`, `nvim-dapper.session`, or any AI module MUST fail the check
