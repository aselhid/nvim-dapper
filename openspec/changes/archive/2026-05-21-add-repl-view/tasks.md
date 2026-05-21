## 1. Scaffolding & lint surface

- [x] 1.1 Create `lua/nvim-dapper/views/repl/` with
  `init.lua`, `tree.lua` (transcript-region layout + prompt
  line + type-aware extmarks), `fetch.lua` (evaluate +
  variables request scheduler + per-entry state +
  generation counter), and `prompt.lua` (prompt-line
  read/write helpers + TextChanged guard). The view
  requires `nvim-dapper.views.conventions`; no local
  conventions module is created. No `persist.lua` is
  created (v1 writes no on-disk state, design D5).
- [x] 1.2 Create `tests/views/repl/`; reuse
  `tests/helpers/dap_stub.lua` for `evaluate` / `variables`
  request stubbing and in-flight ordering assertions.
- [x] 1.3 Add the repl-view CI lint rules (no
  `nvim_open_win` / `nvim_create_buf` / `nvim_win_set_buf` /
  `nvim_create_namespace` / `:split` / `:vsplit`; no
  `vim.keymap.set` / `nvim_buf_set_keymap` /
  `nvim_set_keymap`; no `DapperRepl*` highlight groups; no
  local shadowing of conventions fields; no `vim.fn.readfile`
  / `vim.fn.writefile` / `vim.fn.delete` / `io.open` /
  `io.read` / `io.write` / `vim.fn.system` / `vim.uv.fs_open`
  / `vim.uv.fs_write` / `vim.uv.fs_unlink` / `vim.uv.fs_rename`
  anywhere in the directory — design D5's "no persistence"
  is CI-enforced).
- [x] 1.4 Add a `docs/contributing.md` entry reserving
  subscriber id `"repl-view"`, extmark concern `"repl-view"`,
  filetype `dapper-repl`, view id `"repl"` / name `"REPL"`,
  and the eleven named actions enumerated explicitly:
  `expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`,
  `load-more`, `submit`, `recall-previous`, `recall-next`,
  `clear-transcript`. Note the explicit no-on-disk-state
  contract.

## 2. Prompt module & TextChanged guard

- [x] 2.1 Implement `prompt.read(buf)` returning the prompt
  text (everything after the leading `> ` glyph on the
  buffer's last line, trimmed).
- [x] 2.2 Implement `prompt.clear(buf)` that replaces the
  buffer's last line with `> ` in a single
  `nvim_buf_set_lines` call.
- [x] 2.3 Implement `prompt.set(buf, text)` that replaces
  the buffer's last-line text after the `> ` glyph, used by
  `recall-previous` / `recall-next`.
- [x] 2.4 Implement the TextChanged / TextChangedI autocmd
  guard following the conventions' editable-region pattern
  (`conventions.editable_region`): on event, compare buffer
  lines `[1 .. line_count-1]` against the authoritative
  transcript state; on divergence, re-render the buffer
  from state via `vim.schedule(...)`. Use a `reverting`
  flag to short-circuit the re-entrant `TextChanged` fired
  by the revert itself (design D-Risk on TextChanged
  recursion; convention's `recursion_guard = "reverting-
  flag"`).
- [x] 2.4a Test: the `reverting` flag short-circuits a
  second `TextChanged` fired during the revert — the
  re-render runs exactly once per user edit, not twice.
- [x] 2.5 Test: `prompt.read` after `prompt.clear` returns
  empty string; the buffer's last line is exactly `> `.
- [x] 2.6 Test: user deleting a transcript line with `dd` is
  reverted on the next scheduler tick; the prompt line's
  position is unchanged.
- [x] 2.7 Test: user typing `1+1` in insert mode at the
  prompt does NOT trigger a re-render; the only buffer
  mutation observable is the user's keystrokes.
- [x] 2.8 Test: user invoking `:%d` is reverted; transcript
  entries restored and prompt line restored as empty.

## 3. Named-action surface

- [x] 3.1 Implement `view.action(name, handler)` /
  `view.dispatch(name, ctx)` in `init.lua` (mirroring
  watches-view's `actions.lua` shape but inlined since the
  REPL action set is smaller).
- [x] 3.2 Register the eleven actions at module setup:
  `expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`,
  `load-more`, `submit`, `recall-previous`, `recall-next`,
  `clear-transcript`.
- [x] 3.3 Wire each handler to a stub in `fetch.lua` /
  `tree.lua` / `prompt.lua` (handlers are implemented in
  later sections; this task only wires the dispatch).
- [x] 3.4 Test: `view.list_actions()` returns exactly the
  eleven names.
- [x] 3.5 Test: `view.dispatch("nope", ctx)` raises a clear
  error.
- [x] 3.6 Test: no `vim.keymap.set` / `nvim_buf_set_keymap`
  / `nvim_set_keymap` is invoked at module load, setup, or
  mount (CI lint also covers this statically).

## 4. Panel registration & lifecycle

- [x] 4.1 Implement `repl_view.setup(opts)` that validates
  opts, registers the view with the panel
  (`id = "repl"`, `name = "REPL"`, plus the five lifecycle
  callbacks), and registers the eleven actions. The call
  MUST raise on a second invocation per the panel's
  duplicate-id contract.
- [x] 4.2 Implement `on_mount`: allocate the extmark
  namespace via `extmark_pool.concern("repl-view")`,
  subscribe to the session manager under `"repl-view"`,
  set the buffer options per the "Two-region buffer
  layout" requirement (`buftype = "nofile"`, `bufhidden =
  "hide"`, `swapfile = false`, `modifiable = true`,
  `filetype = "dapper-repl"`), install the TextChanged
  guard autocmd in the view's augroup, render the initial
  buffer state (empty transcript + prompt line; empty-state
  message above if no session).
- [x] 4.2a Test: after first mount, the view's buffer has
  `buftype = "nofile"`, `bufhidden = "hide"`, `swapfile =
  false`, `modifiable = true`, `filetype = "dapper-repl"`.
- [x] 4.3 Implement `on_unmount`: unsubscribe from the
  session manager, release the extmark namespace, clear
  the augroup, drop in-flight request tokens (so any
  pending response is rejected). Transcript and history
  state in memory are retained for re-mount.
- [x] 4.4 Implement `on_focus` / `on_blur`: position the
  cursor at the end of the prompt line on focus; on blur
  do nothing (the prompt text is retained, per design
  open-question commitment).
- [x] 4.5 Test: `setup({})` registers exactly one view named
  `"repl"`; module-setup performs no DAP request / buffer
  create / namespace allocation.
- [x] 4.6 Test: first mount allocates exactly one extmark
  namespace via the pool with concern name `"repl-view"`.
- [x] 4.7 Test: `on_unmount` unsubscribes and releases the
  namespace; re-mount re-subscribes and re-allocates.

## 5. Session-event handler

- [x] 5.1 Route `on_session_event` to a handler that filters
  for exactly `session_started`, `session_terminated`,
  `stopped`, `continued`. All other kinds are no-ops.
- [x] 5.2 On `session_started`: bump the generation, render
  the prompt as active (`> ` with empty text), render the
  transcript region empty (no carry-over from any prior
  process — there is none, but assert it).
- [x] 5.3 On `stopped`: bump the generation, render the
  prompt as active.
- [x] 5.4 On `continued`: bump the generation (so any
  in-flight evaluate's response is dropped), render the
  prompt's disabled placeholder `> (session running)` under
  `DapperVariablesMeta`.
- [x] 5.5 On `session_terminated`: bump the generation,
  render the prompt's disabled placeholder
  `> (no active session)` under `DapperVariablesMeta`,
  retain transcript entries (unless `clear_on_terminate =
  true`, in which case clear them and render the empty-state
  message).
- [x] 5.6 The handler MUST NOT issue any DAP request
  directly; if a request is needed it is enqueued on
  `vim.schedule`.
- [x] 5.7 Test: handler is invoked with `output`,
  `thread_changed`, `frame_changed`, `focus_changed`,
  `breakpoint`, `adapter_failed`, `attach_failed` → zero DAP
  requests, zero buffer changes.
- [x] 5.8 Test: `continued` drops a prior in-flight
  `evaluate` (response arriving post-`continued` is dropped
  by the generation check).
- [x] 5.9 Test: `clear_on_terminate = true` + transcript
  with two entries + `session_terminated` → transcript
  rendered as empty-state; ring-buffer history preserved.

## 6. Submission pipeline

- [x] 6.1 Implement `fetch.submit()` per design D2 and the
  "Submission semantics" requirement, in this order:
  (1) trim prompt text; if empty → no-op;
  (2) call `manager.current_session()` — if nil → no-op +
      `vim.notify(WARN)` with `"no active session"`;
  (3) call `manager.is_paused()` — if false → no-op +
      `vim.notify(WARN)` with `"session running"`;
  (4) capture context (generation, `current_frame()`,
      `current_session()`, fresh `entry_id`) into locals;
  (5) bump the generation counter (after this, in-flight
      prior responses are stale per the "Stale-response
      rejection" requirement);
  (6) append echoed `> <expr>` line + per-entry loading
      placeholder + clear prompt — in a SINGLE
      `nvim_buf_set_lines` call (no intermediate observable
      state);
  (7) push the expression to the history ring;
  (8) issue `evaluate` with `context = "repl"`, carrying
      the context captured in step 4.
- [x] 6.2 Implement the evaluate response handler: drop on
  generation / entry-id / session mismatch; on `err`
  replace placeholder with error row + retry affordance; on
  `variablesReference == 0` replace with value row using
  type-aware highlight; on `variablesReference > 0` replace
  with a collapsed expandable subtree root.
- [x] 6.3 Implement the single-in-flight queue: at most one
  DAP request across the view at a time (both `evaluate` and
  `variables`); new requests enqueue if a request is in
  flight.
- [x] 6.4 Implement `retry` (named action) that re-issues
  with the *originally captured* `frame_id` (design D4); if
  the captured session is no longer active → no-op +
  `vim.notify(WARN)`.
- [x] 6.5 Test: `submit` with `1+1` against a paused
  session at frame 7 → exactly one `evaluate` request with
  `expression = "1+1"`, `context = "repl"`, `frameId = 7`;
  transcript shows `> 1+1` + loading placeholder; prompt
  line is `> `; history ring has `"1+1"` at the head.
- [x] 6.6 Test: empty prompt + `submit` → no DAP request,
  no transcript change, no history push.
- [x] 6.7 Test: `submit` with no session → no DAP request,
  one `vim.notify` at WARN, no transcript change.
- [x] 6.8 Test: `submit` while running → no DAP request,
  one `vim.notify` at WARN, no transcript change.
- [x] 6.9 Test: `retry` after `session_terminated` → no DAP
  request, one `vim.notify` at WARN.
- [x] 6.10 Test: three `submit` calls in quick succession →
  in-flight count is at most 1 at all times; evaluates
  drain in submission order.

## 7. Result rendering & tree

- [x] 7.1 Implement `tree.render_value(entry)` that renders
  a scalar result row using the type-aware
  `DapperVariables{String,Number,Boolean,Function,Nullish,
  Object,Error,Name,Meta}` group selected by the DAP
  response's `type` field. No `DapperRepl*` group is
  defined.
- [x] 7.2 Implement `tree.render_echoed_expr(expr)` that
  renders `> <expr>`: the `> ` glyph under
  `DapperVariablesMeta`, the expression under
  `DapperVariablesName`.
- [x] 7.3 Implement the expandable-subtree path: when
  `variablesReference > 0`, render the entry root as a
  collapsed expandable row in `DapperVariablesObject` with
  the convention `tree.marker_collapsed` glyph (`▸`).
- [x] 7.4 Implement `expand` / `collapse` /
  `expand-all-children` / `collapse-all-children` actions
  on entry-root and child variable rows, reusing the
  conventions module's `tree.indent_step`,
  `tree.marker_collapsed`, and `tree.marker_expanded`
  values.
- [x] 7.5 Implement child fetch on `expand`: one
  `variables` request with `start = 0,
  count = page_size`. Children render as a
  variables-view-style nested tree.
- [x] 7.6 Test: scalar result `type = "string"`,
  `result = "hello"` → value span has
  `DapperVariablesString`.
- [x] 7.7 Test: response with `variablesReference = 5` →
  zero `variables` requests issued in response to the
  evaluate; entry rendered as collapsed.
- [x] 7.8 Test: `expand` on the collapsed entry → exactly
  one `variables` request with `variablesReference = 5,
  start = 0, count = page_size`.
- [x] 7.9 Test: echoed expression `foo.bar` renders with
  `> ` in `DapperVariablesMeta` and `foo.bar` in
  `DapperVariablesName`.
- [x] 7.10 Test: no `DapperRepl*` highlight group is
  defined (also covered by CI lint).

## 8. Per-entry loading & atomic transitions

- [x] 8.1 Implement per-entry loading placeholder rendered
  via the convention `loading.format`; the placeholder is
  attached to the entry (not to the view).
- [x] 8.2 Atomic replace: placeholder → final row (value /
  error / subtree-root) is one `nvim_buf_set_lines` call
  per entry.
- [x] 8.3 Test: two pending submissions, first completes
  before second → first entry renders its value, second
  still shows loading; no view-wide spinner.
- [x] 8.4 Test: a transition shows no intermediate frame
  with both placeholder and partial value (assert by
  capturing buffer state after every `nvim_buf_set_lines`
  call observed via a test hook).
- [x] 8.5 Test: evaluate failure renders an error row with
  the message in `DapperVariablesError`; `retry` is
  available.

## 9. Paged child fetching

- [x] 9.1 Implement `load-more` action on a load-more row:
  issue exactly one `variables` request with the next
  page's `start` / `count` parameters; append to the
  existing child list; re-render the load-more row at the
  tail if more pages remain.
- [x] 9.2 Reuse the variables-view's "Paged fetching for
  large child lists" contract verbatim; cross-reference
  rather than re-derive in code.
- [x] 9.3 Test: an expanded entry with 100 of 1000
  fetched renders a single `load-more` row in
  `DapperVariablesMeta` at the tail.
- [x] 9.4 Test: `load-more` issues exactly one
  `variables` request with `start = 100,
  count = page_size`.

## 10. History recall

- [x] 10.1 Implement a ringbuffer of capacity
  `history_size` (default 100) in `init.lua`; push on
  every successful `submit` (no deduplication).
- [x] 10.2 Implement `recall-previous` and `recall-next`
  named actions that walk the ring and replace the
  prompt-line text via `prompt.set`.
- [x] 10.3 Past-oldest behaviour: stay at oldest. Past-
  newest behaviour: clear the prompt (draft position).
- [x] 10.4 Test: submit `a`, `b`, `c` → `recall-previous`
  once → prompt is `c`; recall-previous twice more →
  prompt is `a`; fourth recall-previous → prompt remains
  `a`.
- [x] 10.5 Test: after `recall-previous` to `c`,
  `recall-next` → prompt is empty.
- [x] 10.6 Test: ring is in-process; restart of the test
  Neovim discards the ring; no on-disk file is created.
- [x] 10.7 Test: type unsubmitted draft `xyz` at the prompt
  after submitting `a`, `b`, `c`; `recall-previous` →
  prompt is `c`; subsequent `recall-next` past newest →
  prompt is empty (the draft `xyz` is NOT restored).

## 11. Transcript bounding & clear-transcript

- [x] 11.1 Implement transcript bounding at
  `max_transcript_entries` (default 500): FIFO eviction
  on new submissions past the bound.
- [x] 11.2 On eviction, drop per-entry tokens so a
  late-arriving response is dropped by the stale-response
  check.
- [x] 11.3 Implement `clear-transcript` named action:
  discard every transcript entry, re-render the
  empty-state message above the prompt, do NOT clear the
  history ring (design D9), do NOT clear the prompt-line
  text.
- [x] 11.4 Test: `max_transcript_entries = 3` + four
  submits → transcript has three entries (positions 2,
  3, 4 in submission order); first entry is gone.
- [x] 11.5 Test: evicted entry's in-flight evaluate
  response arriving post-eviction is dropped (no
  transcript mutation).
- [x] 11.6 Test: `clear-transcript` after three submits →
  transcript renders empty-state; `recall-previous`
  immediately afterward → prompt is the most-recent
  submitted expression (history preserved).

## 12. Jump-to-source

- [x] 12.1 Implement `jump-to-source` for child variable
  rows inside an expanded subtree, deferring to the
  conventions module's contract (stored-candidate window →
  first-non-panel-window → new-horizontal-split).
- [x] 12.2 For entry-root rows (echoed expression and value
  position) → `vim.notify(INFO)` "no source location";
  no-op.
- [x] 12.3 For the prompt line → `vim.notify(INFO)`
  "prompt has no source location"; no-op.
- [x] 12.4 Test: jump on a child variable row honours
  the convention's fallback order.
- [x] 12.5 Test: jump on an entry root row emits one
  notify at INFO and does not change window focus.

## 13. Configuration & reset hook

- [x] 13.1 Implement `setup(opts)` validation per spec:
  exactly `page_size`, `max_transcript_entries`,
  `history_size`, `debounce_ms`, `clear_on_terminate`;
  unknown keys raise; out-of-range integers raise; wrong
  types raise.
- [x] 13.2 Implement `repl_view._reset()` per spec:
  unsubscribe, release namespace, clear all internal
  tables (transcript entries, history ring, expansion
  sets, per-entry tokens, config, source-window
  candidate); MUST NOT delete any on-disk file (and asserts
  no `stdpath('data')/nvim-dapper/repl*` file exists
  before *or* after the call).
- [x] 13.3 Test: defaults applied for `setup({})`.
- [x] 13.4 Test: `setup({ foo = 1 })` raises identifying
  `foo`.
- [x] 13.5 Test: `setup({ page_size = 0 })` raises
  identifying `page_size`.
- [x] 13.6 Test: canonical reset cycle is clean
  (`panel._reset(); repl_view._reset(); panel.setup({});
  repl_view.setup({})`).
- [x] 13.7 Test: view-only `_reset()` without `panel._reset()`
  followed by `setup({})` raises the panel's duplicate-id
  error.
- [x] 13.8 Test: `_reset` after a session with submissions
  → no on-disk file under `stdpath('data')/nvim-dapper/`
  attributable to the REPL view exists at any point.

## 14. End-to-end & §3.4 enforcement

- [x] 14.1 Test (end-to-end): mount → no session →
  `submit("1+1")` is a no-op with notify → `session_started`
  → prompt is active → `stopped` at frame F → `submit
  ("1+1")` → exactly one `evaluate` request → response
  arrives → entry renders `2`; second submit `obj` returning
  `variablesReference = 5` → entry renders collapsed →
  `expand` → exactly one `variables` request → child rows
  render.
- [x] 14.2 Test (§3.4 compliance — lazy fetch): for any
  `variablesReference > 0` response, zero `variables`
  requests are issued until explicit `expand`.
- [x] 14.3 Test (§3.4 compliance — serial drain): under
  load (10 rapid submissions + 5 expands interleaved),
  the cross-kind in-flight count is at most 1 at every
  observed instant.
- [x] 14.4 Test (§3.4 compliance — paged fetch): an
  expanded entry with > `page_size` children renders a
  `load-more` row; `load-more` issues exactly one
  `variables` request with the next page parameters.
- [x] 14.5 Test (stale-response on stop): submit → new
  `stopped` arrives → original evaluate response arrives
  → response is dropped (transcript unchanged).
- [x] 14.6 Test (stale-response on session switch):
  submit against session A → A terminates → session B
  starts → A's response arrives → response is dropped.
- [x] 14.7 Test (no-persistence): after a full session
  lifecycle with submissions, expansions, and clear, no
  files exist under `stdpath('data')/nvim-dapper/` that
  the REPL view authored (the test inspects the test
  fixture's stdpath; a positive assertion that no
  `repl*` file is present).
- [x] 14.8 Test (CI lint smoke): the lint job rejects a
  synthetic patch that adds `vim.fn.writefile` or
  `vim.uv.fs_open` inside `lua/nvim-dapper/views/repl/`.
