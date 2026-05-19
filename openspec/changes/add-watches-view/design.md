## Context

The watches view is, structurally, two layers stacked on top of
each other:

1. **A pinned list of expressions** (`watches`). User-owned,
   persisted to disk, mutated via three side-effecting actions
   (`add-watch`, `remove-watch`, `edit-watch-expression`).
2. **A variable tree** rendered under each pinned expression
   when the expression's evaluation produces a `variablesReference
   > 0` value. The tree is rendered using the variables-view's
   conventions and its child-fetch / paging / lazy-presentation
   contracts verbatim.

The view is the third sibling consumer of variables-view's
conventions module and the second view (after variables-view) to
render typed values via the `DapperVariables*` highlight family.
Almost every requirement here that involves the tree below a
watch is "what variables-view says, applied to the children of
this watch's evaluate result." Where that is true the spec
cross-references the variables-view requirement by name rather
than re-deriving it.

Two non-trivial things deserve design attention:

1. **Per-watch evaluate request on `stopped`/`frame_changed`.**
   With N watches, the view issues N `evaluate` requests on
   every pause. The variables-view's serial-drain rule (D3 in
   that spec) caps this at one in-flight request at a time, but
   the *total* round-trip count is now O(N) per pause. The
   design caps N implicitly at "what fits in the panel without
   scrolling" by recommending a default of small lists, and
   explicitly via no upper cap on the watch list size (users
   know best). Cancellation via the generation counter
   (variables-view D-stale-response) handles rapid stepping.

2. **Persistence shape.** Watches need to survive Neovim
   restarts. The file lives at
   `<stdpath('data')>/nvim-dapper/watches.json` and contains
   the watch list as a JSON array of expression strings. The
   write is atomic (write-to-temp + rename) to avoid leaving a
   corrupt file if Neovim is killed mid-write.

## Goals / Non-Goals

**Goals:**

- A correct, lazy, viewport-aware watches list whose values
  refresh on every pause.
- Verifiable §3.4 compliance: tests assert one `evaluate` per
  watch per `stopped`, child fetches only on `expand`, paging
  only on `load-more`.
- Three human-triggered side-effecting list-mutation actions —
  `add-watch`, `remove-watch`, `edit-watch-expression` — with
  no confirmation flow (per `project.md` §3.2, human actions
  do not require confirmation).
- Persisted watch list across Neovim restarts, atomically
  written.
- Zero new highlight groups; everything renders via the
  variables-view's `DapperVariables*` family.

**Non-Goals:**

- Per-project or per-workspace watch lists. v1 is global.
- Watch-list import/export (e.g. `:DapperWatchesExport`). A
  follow-up.
- History of past values (showing what the watch was before
  the current pause). Useful, deferred.
- Inline-virtual-text watch values at source references. That
  is `add-inline-virtual-text-values`.
- setVariable / write-through on watched expressions. The same
  rationale as variables-view's setVariable deferral applies.
- Multi-line watch expressions. Watches are single-line strings
  in v1; users who need multi-line can store the expression as
  a function and watch the function call.
- Auto-add-watch from a source-buffer keybind (e.g. "watch the
  identifier under the cursor"). That keybind lives in
  `add-debugger-keybinds` and will be wired to the view's
  `add-watch` action with the cursor expression pre-filled.
- Keybinding any of the named actions. `add-debugger-keybinds`
  owns that.

## Decisions

### D1. Per-watch evaluation on stopped/frame_changed

On every consumed `stopped` or `frame_changed`, the view issues
one `evaluate` request per watch with `context = "watch"` and
`frameId = current_frame()`. Requests are queued and drained
serially per the variables-view D3 contract. Each watch's row
shows a loading placeholder until its `evaluate` response
arrives.

`context = "watch"` (DAP's reserved value) is mandatory because
some adapters specialise behaviour for watch evaluations (e.g.
suppressing side effects, allowing access to scope-private
identifiers).

On `continued`, the view greys all watch values via
`DapperVariablesMeta`. On `session_terminated` (the canonical
event-kind name from `lua/nvim-dapper/session/events.lua`; the
spec uses `session_terminated`, never the shorthand `terminated`),
the view clears all values and renders each watch row with a
single em-dash placeholder under it (or with the watch's last
value greyed, depending on the `clear_on_terminate` config option
— default `false`, matching the user expectation that values are
still readable between sessions).

### D2. Child expansion uses variables-view's policy verbatim

If a watch's `evaluate` response includes
`variablesReference > 0`, the watch row becomes expandable. The
user invokes `expand` to fetch the children via `variables`
with `start = 0`, `count = page_size`. Paging follows
variables-view's "Paged fetching for large lists" contract.
Lazy-presentation children (`presentationHint.lazy == true`)
follow variables-view's contract.

The view does NOT re-derive these contracts in its own spec; it
cross-references the variables-view spec section by name. Tests
exist in the watches-view test directory but they assert the
same shape (e.g. "expand on a `variablesReference > 0` row
issues exactly one `variables` request").

### D3. Watch list is the user's data; mutations are human side-effects

Three actions mutate the watch list:

- `add-watch` prompts via `vim.ui.input` for an expression. On
  submit, the expression is appended to the list, the list is
  persisted, the view re-renders, and an `evaluate` is issued
  for the new watch immediately (if a session is paused).
- `remove-watch` removes the watch at the cursor; persists;
  re-renders.
- `edit-watch-expression` prompts via `vim.ui.input` pre-filled
  with the current expression; on submit, replaces the watch;
  persists; re-evaluates immediately if paused.

All three are human tools per `project.md` §3.2. No confirmation
prompt before `remove-watch`. Empty `vim.ui.input` submit for
`add-watch` or `edit-watch-expression` is a no-op (do not add
an empty watch); cancel is a no-op.

### D4. Persistence shape

A single JSON file at
`<stdpath('data')>/nvim-dapper/watches.json` holds the watch
list as `{"version": 1, "watches": ["expr1", "expr2", ...]}`.
Versioning is for future migrations; v1 reads only its own
version and rejects others with `vim.notify` at warn level and
an empty starting list.

Writes are atomic: write to a temp file in the same directory
via `vim.uv.fs_open`/`fs_write`/`fs_close`, then
`vim.uv.fs_rename` to the final name. A failed write is
reported via `vim.notify` at warn level; the in-memory list is
not rolled back (the user can re-trigger any action to retry).

Reads are synchronous at setup time (one-shot file read via
`vim.uv.fs_open`/`fs_fstat`/`fs_read`); a missing file is
treated as "no watches yet." A corrupt file is reported via
`vim.notify` at warn level and starts with an empty list.

### D5. Loading state per watch, not view-wide

The view renders each watch's value-row with its own loading
placeholder when its `evaluate` is in flight. The view does NOT
render a view-wide loading state, because watches arrive in
order and the user expects to read the ones that have
completed even if later ones are still loading. This is a
stricter form of variables-view's "Loading placeholder is
replaced atomically" rule: replacement happens per row, not for
the whole tree.

### D6. Empty-state and no-session behaviour

- `no-session`: panel mounted with no active session, list is
  empty → render `no-session` per `conventions.empty_states`.
- `no-session` with non-empty list: render each watch row with
  the expression visible and an em-dash placeholder for the
  value (the user can still read the list and edit it). Action
  invocation: `add-watch`/`remove-watch`/`edit-watch-expression`
  succeed (they only mutate the persistent list). No `evaluate`
  is issued.
- `session-pending`: session active but no focused frame →
  render each watch row with the expression visible and a
  loading placeholder for the value pending the next `stopped`.
- `no-data` (custom semantic): session paused but watch list is
  empty → render the standard `no-data` empty-state wording plus
  a hint "use add-watch to add an expression."

### D7. Jump-to-source defers to variables-view's contract for child rows

For child rows inside an expanded watch (the variable-tree
layer), `jump-to-source` follows the variables-view contract for
that node verbatim. For the watch row itself (the top-level
expression), `jump-to-source` is generally undefined — an
arbitrary expression like `a + b` has no source location. The
action notifies-and-no-ops on watch rows. A future enhancement
could resolve simple identifier expressions to a source location
via tree-sitter or an LSP query; deferred.

### D8. Watch values render via the variables-view type-aware groups

The `Variable` shape returned by DAP's `evaluate` request is
the same shape returned by `variables`, so the type-aware
rendering contract is inherited verbatim. Strings render in
`DapperVariablesString`, numbers in `DapperVariablesNumber`,
etc. No new highlight group.

## Risks / Trade-offs

- **[Risk — most important] N watches × one `evaluate` each per
  pause is the dominant request-count multiplier in this view.**
  With 10 watches and a 20ms adapter RTT serialised, that's 200ms
  before the last watch's value renders. → **Mitigation:** the
  serial-drain rule (variables-view D3) is what the user is
  paying for; users who want faster watches can issue fewer of
  them. The view shows per-row loading state so the user can
  start reading watch 1 while 10 is still loading. If profiling
  shows this is a real complaint, a follow-up can introduce
  bounded parallelism (e.g. 4 in-flight) — but that requires
  re-thinking ordering invariants and is deferred.

- **[Risk] Persistence file corruption.** A crash mid-write
  leaves the temp file behind; a crash mid-rename is
  filesystem-atomic on POSIX but not on Windows. → **Mitigation:**
  the temp-file is named `watches.json.tmp` and is overwritten
  on every write (so a stale temp doesn't accumulate); on read,
  the temp file is ignored (only `watches.json` is consumed).
  Windows is not a v1 target per `project.md` §1.

- **[Risk] User adds a watch with a side-effecting expression
  (`process.exit()`).** → **Mitigation:** `context = "watch"`
  tells the adapter to suppress side effects where it can.
  `vscode-js-debug` honours this. Adapters that don't are out
  of scope for this proposal; we treat that as an adapter bug
  to surface upstream.

- **[Risk] Tests for §3.4 compliance require the same
  instrumented dap stub as variables-view, plus per-row
  evaluate request counting.** → **Mitigation:** the shared
  `dap_stub.lua` already counts by command. Tests assert
  `evaluate` call counts per `stopped` and child-fetch counts
  per `expand`.

- **[Risk] The persistence layer is a sync read at setup,
  which technically blocks Neovim startup.** → **Mitigation:**
  the file is small (one JSON array, typically under 1 KB).
  Read latency is dominated by filesystem cache state and is
  bounded in practice. If profiling shows a real impact, the
  read can be moved to the first `on_mount` and the setup
  treated as "list empty until mount."

- **[Risk] Edit-watch-expression replaces the watch but loses
  the prior expanded state of any sub-tree.** → **Mitigation:**
  acceptable — the expression has changed, so the tree under
  it is conceptually different. Documented limitation.

## Open Questions

- **Should `add-watch` from a source-buffer keybind pre-fill the
  expression with the identifier under the cursor?** That
  question is `add-debugger-keybinds`'s, not this view's. The
  view's `add-watch` action accepts an optional pre-fill
  argument via the `ctx` payload, which is enough for any
  caller (binding code, user command) to pre-fill from.
- **Should the watch list survive `_reset()`?** v1 commits to:
  yes. `_reset()` is a test-only hook and is not expected to
  delete user data on disk; the in-memory list is reloaded
  from disk on the next `setup({})`.
- **Should the file path be configurable?** v1 commits to: no.
  The fixed location simplifies migration and avoids users
  pointing two installs at the same file with mismatched
  versions. A future per-project proposal can introduce a
  per-cwd override.
