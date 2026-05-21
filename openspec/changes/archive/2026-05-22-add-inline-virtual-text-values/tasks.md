## 1. Scaffolding

- [x] 1.1 Create `lua/nvim-dapper/views/inline_values/init.lua` with module skeleton, config defaults, and `setup(opts)` / `_reset()` stubs
- [x] 1.2 Add `tests/views/inline_values/` directory with a minimal `init_spec.lua` that requires the module without error
- [x] 1.3 Verify the lint script passes with the new file (no forbidden requires)

## 2. Configuration & setup

- [x] 2.1 Implement `setup(opts)` config validation: reject unknown keys, validate `enabled` (boolean), `max_vars` (integer ≥ 1), `max_lines` (integer ≥ 1)
- [x] 2.2 Implement idempotent guard: second `setup` with same options does not double-subscribe or double-allocate namespace
- [x] 2.3 Write spec tests for config validation and idempotency (§ Module setup scenarios)

## 3. Namespace acquisition

- [x] 3.1 On first `setup` (when `enabled = true`), request one namespace from `extmark_pool` under concern `"inline-values"`
- [x] 3.2 Skip namespace acquisition when `enabled = false`
- [x] 3.3 Write spec tests verifying namespace count from the pool (§ Single namespace scenarios)

## 4. Session subscription

- [x] 4.1 Subscribe to the session manager under `subscriber_id = "inline-values"` when `setup` is called with `enabled = true`
- [x] 4.2 `_reset()` unsubscribes and allows clean re-`setup`
- [x] 4.3 Write spec tests for subscribe / unsubscribe / reset (§ Module setup / Reset hook scenarios)

## 5. Annotation on stopped

- [x] 5.1 Implement the generation-counter staleness guard (bump on `stopped`, `frame_changed`, `focus_changed`)
- [x] 5.2 On `stopped`: resolve frame source path, find matching loaded buffers via `nvim_list_bufs` + `fnamemodify`
- [x] 5.3 Issue DAP `scopes` request for the focused frame id; discard if generation is stale
- [x] 5.4 For each non-expensive scope, issue DAP `variables` request (up to `max_vars` per scope); discard stale responses
- [x] 5.5 Implement line scanner: for each variable name, find first line with a whole-word match and record line → variables mapping
- [x] 5.6 Place `virt_text` extmarks at `eol`: `  <name> = <value>` with `DapperVariablesName` + type-appropriate value highlight; multiple variables on the same line concatenated with `  `
- [x] 5.7 Skip buffers with more than `max_lines` lines
- [x] 5.8 Write spec tests for annotation scenarios (§ Annotation on stopped)

## 6. Staleness guard tests

- [x] 6.1 Write spec test: second `stopped` event before first response discards first response (§ Stale response is discarded)

## 7. Clear on resume

- [x] 7.1 On `continued`, `session_terminated`, `adapter_failed`, `attach_failed`: call `nvim_buf_clear_namespace` on every previously annotated buffer, then clear the tracked buffer set
- [x] 7.2 Write spec tests for clear scenarios (§ Clear on resume)

## 8. Re-annotation on frame change

- [x] 8.1 On `frame_changed` / `focus_changed`: clear existing annotations then re-run the annotation pipeline with the new frame id
- [x] 8.2 Write spec tests for re-annotation (§ Re-annotation on frame_changed)

## 9. Integration test

- [x] 9.1 Write an integration spec that exercises the full lifecycle: setup → stopped → verify extmarks → continued → verify cleared → frame_changed → verify re-annotated
