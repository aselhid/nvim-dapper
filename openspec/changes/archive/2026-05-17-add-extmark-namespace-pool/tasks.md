## 1. Module scaffold

- [x] 1.1 Create `lua/nvim-dapper/extmark_pool/init.lua` returning a singleton module table
- [x] 1.2 Define internal state tables: `concerns` (name → handle), `instances` (owner_id → name → handle), `tracked` (handle → set<buf>), plus a live-handle validation path derived from `concerns`/`instances` (do not accept arbitrary handle-shaped tables)
- [x] 1.3 Define the `Namespace` handle shape `{ id, name, scope, owner }` and document it as opaque in module-level comments

## 2. Allocation API

- [x] 2.1 Implement `pool.concern(name)` with memoization on `name`
- [x] 2.2 Implement `pool.instance(name, owner_id)` with memoization on `(owner_id, name)`
- [x] 2.3 Ensure both allocators call `vim.api.nvim_create_namespace` with a stable prefixed string (e.g. `"nvim-dapper:" .. name` for concern, `"nvim-dapper:" .. name .. ":" .. owner_id` for instance). Assert as a precondition that neither `name` nor `owner_id` contains the separator character (`:`), so the composed key is unambiguous; raise a clear error on violation.

## 3. Buffer tracking

- [x] 3.1 Implement `pool.track(ns, buf)` as an idempotent insert into `tracked[ns]`. First assert that `ns` is a currently live pool-owned handle; retired or manually constructed handles MUST raise a clear programmer error and MUST NOT create a `tracked[ns]` bucket. Then guard with `nvim_buf_is_valid(buf)` — invalid buffers are silently refused (do not insert, do not raise). See design.md D3 "Live-handle check" and "Validity check inside `track`".
- [x] 3.2 Implement a private `_setup()` that registers a single `BufWipeout` autocmd under a stable augroup, removing the wiped buffer from every tracked set. The callback MUST read the target buffer from `ev.buf` (the autocmd's `<abuf>`), NOT from `nvim_get_current_buf()` — the Neovim docs explicitly warn that `%` is not the target of `<abuf>` events.
- [x] 3.3 Make `_setup()` idempotent and invoke it on module load. Use `vim.api.nvim_create_augroup(name, { clear = true })` so repeated `_setup()` calls (e.g. plugin reload, `_reset()`) cannot double-register the handler.

## 4. Bulk clear

- [x] 4.1 Implement `pool.clear(name)`: look up the concern handle only; unknown names are no-ops. Iterate `tracked[ns]`; for each buffer, if `nvim_buf_is_valid(buf)` call `nvim_buf_clear_namespace`, and in *either* case drop the buffer from the tracked set (the invalid-buffer skip is load-bearing, not just defensive — `BufWipeout` does not cover buffers wiped while autocmds are disabled, during reload windows, or via `:bwipe!` mid-reset). The net result is an empty tracked set when the loop exits.
- [x] 4.2 Implement `pool.clear_in_buffer(name, buf)`: clear that buffer for the named concern and remove it from the tracked set
- [x] 4.3 Document the behavior of `clear` against an unknown concern name as no-op/no-raise, and document that public `clear(name)` does not clear instance namespaces

## 4b. Track-and-write helper

- [x] 4b.1 Implement `pool.set_extmark(ns, buf, line, col, opts)` as exactly `pool.track(ns, buf); return vim.api.nvim_buf_set_extmark(buf, ns.id, line, col, opts)`. Because `track` validates liveness, retired handles are rejected before any write. Signature mirrors `nvim_buf_set_extmark` with the `Namespace` handle in front of the buf. No extra parameters, no convenience kwargs, no batching. Returns the mark id from the underlying API unchanged.
- [x] 4b.2 MUST NOT add, remove, default, or interpret any field of `opts`. The table is forwarded by reference. If a future need wants opinionated convenience kwargs, that is a new helper, not a change to this one.
- [x] 4b.3 Document `set_extmark` as the recommended path for the common case (single-mark write into a buffer), and `pool.track` + raw `nvim_buf_set_extmark` as the path for callers needing fine-grained control. Both remain supported.

## 5. Instance retirement

- [x] 5.1 Implement `pool.retire(owner_id)`: for every instance namespace under `owner_id`, clear it across its tracked buffers, then drop the handle and its tracked set so any previously returned handle becomes invalid for future `track`/`set_extmark` calls
- [x] 5.2 Verify that a subsequent `pool.instance(name, owner_id)` returns a fresh handle *table* with an empty tracked-buffer set. The integer `id` field will equal the pre-retire id (Neovim's `nvim_create_namespace` memoizes by name); the retirement boundary is enforced by the bulk clear in 5.1 plus the dropped Lua-side state, not by id rotation. See design.md D5.
- [x] 5.3 Make `pool.retire` on an unknown owner_id a silent no-op

## 6. Introspection

- [x] 6.1 Implement `pool.list()` returning an array of `{ name, scope, owner, tracked_buffers, tracked_buffer_count, valid_buffer_count }`. `tracked_buffers` is the array of buffer handles in the tracked set (return a shallow copy so callers can't mutate internal state); `valid_buffer_count` is computed at snapshot time via `nvim_buf_is_valid`. Discrepancy between `tracked_buffer_count` and `valid_buffer_count` is the documented leak-diagnosis signal.
- [x] 6.2 Ensure retired instance namespaces are excluded from the snapshot

## 7. Test reset hook

- [x] 7.1 Implement `pool._reset()` clearing all state tables and re-registering the `BufWipeout` autocmd
- [x] 7.2 Mark `_reset` as private in comments and exclude it from public docs

## 8. Tests

- [x] 8.1 Create `tests/extmark_pool/init_spec.lua` covering scope memoization, distinct ids, and handle shape
- [x] 8.2 Add tracking tests:
  - [x] 8.2.1 `track` idempotence (two calls → one entry)
  - [x] 8.2.2 `track` refuses invalid buffers (synthesize an invalid buf handle, assert tracked set unchanged, no raise)
  - [x] 8.2.3 `track` rejects retired/manually constructed handles (assert clear error, no tracked bucket created)
  - [x] 8.2.4 `BufWipeout` auto-untrack — the test MUST be structured so the editor's current buffer (`%`) is a *different* buffer than the one being wiped at the moment `BufWipeout` fires. This pins the autocmd-handler obligation to read `ev.buf` / `<abuf>`; a buggy handler that reads `nvim_get_current_buf()` would still pass under a naive setup where `%` happens to be the wiped buffer.
- [x] 8.3 Add bulk-clear tests: `clear` only walks tracked buffers, empties the set, skips invalid buffers; `clear_in_buffer` is targeted
- [x] 8.3b Add `set_extmark` tests:
  - [x] 8.3b.1 `set_extmark` tracks the buffer (assert via `pool.list()`) and returns the mark id from `nvim_buf_set_extmark`
  - [x] 8.3b.2 `set_extmark` forwards `opts` unchanged (pass a table with several fields including `virt_text`/`hl_group`/`priority`; assert the table reaching `nvim_buf_set_extmark` is the same reference or deep-equal)
  - [x] 8.3b.3 `set_extmark` followed by `pool.clear(name)` actually clears the mark (end-to-end discipline check)
  - [x] 8.3b.4 `set_extmark` rejects a retired handle before calling `nvim_buf_set_extmark`
- [x] 8.4 Add retire tests:
  - [x] 8.4.1 Retire clears every instance namespace for the owner across its tracked buffers
  - [x] 8.4.2 Post-retire `pool.instance(name, owner_id)` returns a fresh handle table — distinct by reference (`handle1 ~= handle3`) with an empty tracked-buffer set
  - [x] 8.4.3 **Regression sentinel against the Neovim assumption.** Assert the integer `id` *matches* the pre-retire id. The spec treats this as expected for current Neovim named namespaces — id stability is an artifact of `nvim_create_namespace` returning an existing namespace for the same name, not a separate pool-level isolation guarantee. This test exists to catch two distinct breakages with the same assertion: (a) the pool accidentally starts rotating ids (e.g. someone adds a counter suffix); (b) Neovim itself changes `nvim_create_namespace` semantics in a future version. The test comment MUST state both framings so the failure message tells a future maintainer which one happened.
  - [x] 8.4.4 `pool.retire("unknown-owner")` is a silent no-op and leaves `pool.list()` unchanged
- [x] 8.5 Add `pool.list()` snapshot tests: shape per entry (`tracked_buffers` is a copy, not the internal table), `valid_buffer_count` distinguishes from `tracked_buffer_count` when the set contains an invalid buffer, and retired instance namespaces are excluded
- [x] 8.6 Add a singleton-identity test (two requires return the same table) and a `_reset` clears-all-state test

## 9. CI enforcement & no-coupling audit

- [x] 9.1 Add a script (or extend an existing test script) that greps Lua source files for `nvim_create_namespace` outside `lua/nvim-dapper/extmark_pool/` and fails non-zero on any hit. Do not scan docs/generated files, or documentation references will break CI.
- [x] 9.2 Add a static import audit that fails if `lua/nvim-dapper/extmark_pool/` requires `dap`, `nvim-dapper.session`, or any AI module
- [x] 9.3 Wire both checks into the existing test command documented in `README.md`

## 10. Documentation

- [x] 10.1 Create `docs/extmark-pool.md` covering the scope model, API reference, `track` discipline, retirement contract, and `pool.list()` for leak diagnosis
- [x] 10.2 Add a "Namespace discipline" section to `docs/contributing.md` in the same style as the existing session-manager boundary rules, pointing at the pool
- [x] 10.3 Add a short pointer in `README.md` under the existing module list once the pool lands

## 11. Code-review follow-ups

- [x] 11.1 Tighten `pool.clear_in_buffer(name, buf)` to early-return when `buf` is not in `tracked[ns]`, so the function never issues `nvim_buf_clear_namespace` on a buffer the pool didn't write to. Aligns with `clear`'s "walks only tracked buffers" contract. Update `docs/extmark-pool.md` to state the contract explicitly.
- [x] 11.2 Fix `assert_live_handle` error level (was 2, pointed inside the module from both `track` and `set_extmark`); use level 3 so the traceback reports the user's call site. Inline the track body inside `set_extmark` so it asserts directly rather than delegating through `M.track`.
- [x] 11.3 Add input-validation tests (`8.1f`) for `nil`, numeric, and empty-string `name`/`owner_id`.
- [x] 11.4 Add `clear_in_buffer` edge-case tests: unknown name (`8.3c2`), untracked buffer not touched via spy on `nvim_buf_clear_namespace` (`8.3c3`), invalid buffer drops entry without calling the API (`8.3c4`).
- [x] 11.5 Add explicit double-retire idempotency test (`8.4.5`).
- [x] 11.6 Add error-traceback regression test (`8.4b`) asserting rejected-handle errors from `track` / `set_extmark` report `init_spec.lua`, not `extmark_pool/init.lua`.
