## Context

The REPL view is, structurally, three layers stacked on top of
each other:

1. **A two-region buffer.** An append-only transcript region
   above a single-line, in-buffer `> ` prompt region. The
   prompt always lives at the last line of the buffer; the
   transcript grows above it, capped at
   `max_transcript_entries`. Unlike every prior Phase 1 view
   (variables, stack, breakpoints, watches), the REPL buffer
   is **`modifiable = true`** — without that, the prompt
   cannot be edited. The read-only invariant on the
   transcript region is restored via a `TextChanged` /
   `TextChangedI` autocmd that re-renders the buffer from
   internal state if a non-prompt line is mutated.
2. **A submission pipeline.** Each submit issues one
   `evaluate` request against the focused frame with `context
   = "repl"`. The submitted expression is echoed (`>
   <expr>`), a per-entry loading placeholder is rendered
   beneath it, and the placeholder is atomically replaced by
   either a value row (scalar `result`) or by an expandable
   variables-view-style subtree root (when the response's
   `variablesReference > 0`).
3. **A variable tree** rendered under any entry whose
   evaluation produces a `variablesReference > 0` value.
   This sublayer is variables-view, near-verbatim: same
   child-fetch policy (D-lazy in variables-view's spec), same
   paging contract, same type-aware
   `DapperVariables{String,Number,Boolean,Function,Nullish,
   Object,Error,Name,Meta}` highlight family.

The view is the **fifth** sibling consumer of the
view-conventions module and the third (after variables-view and
watches-view) to render typed values via the
`DapperVariables*` family. As with watches, almost every
requirement that involves the tree below an entry is "what
variables-view says, applied to the children of this entry's
evaluate result." Where that is true the spec cross-references
the variables-view requirement by name rather than re-deriving
it.

Four non-trivial things deserve design attention:

1. **The modifiable-buffer / TextChanged guard.** No prior view
   has had to keep a portion of its buffer user-editable. The
   guard runs on every keystroke when the user is editing the
   buffer; it must be cheap, must not interfere with insert
   mode in the prompt, and must atomically restore the
   transcript region when the user does something invasive
   (e.g. `:%d`). The mechanism is straightforward — store the
   authoritative transcript as a Lua table; on `TextChanged*`,
   compare the buffer's non-prompt lines against the table
   and re-render if they diverge — but the implementation
   discipline matters.

2. **The `submit` mechanics.** The action mutates the prompt
   region (clears its text) and appends to the transcript in
   the *same* buffer edit. The transcript append must happen
   under the convention `loading.atomic_replace = true`
   semantic so the user never sees a partial state.

3. **Per-entry frame capture.** Each transcript entry's
   evaluate captures `frameId = current_frame()` at submit
   time. Retries (via the `retry` named action) re-issue with
   the *originally captured* frame id, not the now-current
   one — REPL entries are conceptually "what this expression
   evaluates to at *that* point in time." If the session
   captured at submission is no longer active when retry
   fires, the retry is rejected with a notify.

4. **No persistence — explicitly.** The proposal-review
   decision is that the transcript and history are both
   ephemeral. The CI lint enforces this by banning every
   filesystem-write primitive (`io.open`, `vim.fn.writefile`,
   `vim.uv.fs_write`, …) anywhere in
   `lua/nvim-dapper/views/repl/`. This is stronger than
   watches-view's lint (which allows `vim.uv.fs_open` for
   `persist.read`); the REPL view permits neither read nor
   write.

## Goals / Non-Goals

**Goals:**

- A correct, lazy, viewport-aware REPL that issues exactly
  one `evaluate` per submission and defers all child fetches
  to explicit `expand` actions.
- An in-buffer prompt line that feels native — type into the
  last line, press the (eventually-bound) submit keymap,
  result appears above. No vim.ui.input pop-up, no separate
  prompt window.
- An append-only transcript that survives mode switches,
  buffer-attaches, and rude edits (`:%d`, `dd` on a
  transcript line, etc.) without losing entries.
- In-process history recall (`<Up>`/`<Down>` once
  `add-debugger-keybinds` wires them) with no persistence.
- Verifiable §3.4 compliance: tests assert one `evaluate`
  per submission, child fetches only on `expand`, paging
  only on `load-more`, serial drain.
- Zero new highlight groups; everything renders via the
  variables-view's `DapperVariables*` family.
- Zero on-disk state. CI lint enforces this — every
  filesystem-write primitive is banned inside the view
  directory.

**Non-Goals:**

- Persistence of the transcript across Neovim restarts
  (decided in proposal review).
- Persistence of history across Neovim restarts (decided in
  proposal review).
- Multi-line REPL input. v1 submits the prompt line as-is;
  multi-line is a follow-up that requires reshaping the
  prompt region.
- REPL meta-commands (`.clear`, `.help`, etc.). The named
  action surface plus a future `:DebugReplClear` user
  command covers the v1 needs.
- Treesitter / LSP syntax highlighting of the prompt input.
  v1 prompt is plain text.
- Folding adapter `output` events into the REPL transcript.
  That is the output-view's domain (a separate, later
  Phase 1 proposal). Mixing them conflates two surfaces.
- `setVariable` from inside expanded result subtrees. Same
  rationale as variables-view's setVariable deferral.
- Auto-evaluation of prior entries on `frame_changed` or new
  `stopped`. Each entry is frozen at its frame; the user
  re-runs an expression via `<Up>` recall + submit.
- Queueing submissions made while the session is running.
  Decided in proposal review (the queue's semantics on
  termination are unclear).
- Keybinding any of the named actions.
  `add-debugger-keybinds` owns wiring.
- A separate prompt window. The proposal-review decision is
  in-buffer inline prompt.

## Decisions

### D1. In-buffer inline prompt; `modifiable = true` plus TextChanged guard

The prompt is the last line of the same buffer that holds the
transcript. The buffer is `modifiable = true` so the prompt
can be edited. The transcript region is protected by a
buffer-local autocmd registered under the view's augroup on
`TextChanged` and `TextChangedI`: the handler compares the
buffer's non-prompt lines to the authoritative transcript
state (a Lua table) and, on divergence, re-renders the buffer
from state on the next `vim.schedule` tick.

**Why not `nomodifiable` + a separate prompt window?**
Two windows in a single panel view violates the "one window
per panel" rule (project.md §5). A floating prompt window
that overlays the buffer's last line costs more in `nvim_open_win`
plumbing and breaks the panel's single-window invariant.

**Why not toggle modifiable on/off around prompt edits?**
The user enters the prompt by entering insert mode at the
last line. Detecting that reliably (across `o`, `A`, `i` at
EOL, etc.) and flipping `modifiable` in time without
triggering errors is fragile; far easier to leave it on and
guard via re-render.

**Alternative considered:** `vim.ui.input` modal for every
submission. Rejected as the proposal-review default — it
breaks REPL flow (every submission opens a modal), and it
loses the native scrollback feel.

### D2. Submission pipeline: echo → loading → atomic replace

A successful `submit` runs the following sequence in one
scheduler tick:

1. Read the prompt-line text (everything after the `> `
   glyph), trim whitespace.
2. If empty / no session / running: notify-and-bail per spec.
3. Capture `gen = bump_generation()`, `frame = current_frame()`,
   `sess = current_session()`, allocate `entry_id`.
4. Append two transcript lines to the buffer in one
   `nvim_buf_set_lines` call: the echoed `> <expr>` line,
   then the per-entry loading placeholder.
5. Clear the prompt line text (the `> ` glyph remains; the
   user's text is removed) in the same edit.
6. Push `<expr>` onto the in-process history ring.
7. Issue `dap.session():request("evaluate", { expression =
   expr, frameId = frame, context = "repl" }, cb)`.

On `cb` arrival:
- If `gen != generation` or `entry_id` is no longer in the
  transcript table or `sess != current_session()`: drop.
- If `err`: replace the placeholder lines with a single
  error row in `DapperVariablesError` plus the convention
  `retry` affordance.
- If `body.variablesReference == 0`: replace the placeholder
  with a single value row using the type-aware highlight
  family. Done.
- If `body.variablesReference > 0`: replace the placeholder
  with a collapsed expandable-subtree root row in
  `DapperVariablesObject`; child fetch is deferred to
  `expand`.

### D3. Child expansion uses variables-view's policy verbatim

For an entry whose evaluate response has `variablesReference
> 0`, expansion fetches children via one `variables` request
with `start = 0, count = page_size`. Subsequent pages are
fetched via `load-more`. Both are the variables-view
contracts unchanged. The REPL view does not introduce a new
fetch policy; it composes the existing one.

The single-in-flight queue spans both top-level evaluates
AND child variables / load-more fetches: at most one DAP
request from the REPL view is in flight at a time. A
submission made while a child fetch is in flight queues
behind it; the per-entry loading placeholder for the new
submission appears immediately, the `evaluate` issues when
the queue drains.

### D4. Per-entry frame capture; retries are faithful to the original frame

Each transcript entry carries its captured `frame_id` and
`session_id` for the lifetime of the entry. The `retry`
action on an error row re-issues with the same captured frame
— *not* the now-current frame. If the captured session is no
longer active when retry fires, the retry is rejected with a
`vim.notify`.

**Why?** REPL entries are conceptually "what this expression
was at *that* point in time." A retry that silently jumps to
the current frame would change the meaning of the entry.
Users who want to re-evaluate at the current frame use
`<Up>` recall to lift the expression back into the prompt
and submit afresh.

### D5. No persistence; CI lint enforces

The proposal-review decision is no persistence for either
transcript or history. The CI lint goes further and bans
every filesystem-write primitive (`io.open`, `io.write`,
`vim.fn.writefile`, `vim.fn.delete`, `vim.uv.fs_open`,
`vim.uv.fs_write`, `vim.uv.fs_unlink`, `vim.uv.fs_rename`,
`vim.fn.system`) inside `lua/nvim-dapper/views/repl/`. Reads
are also banned for symmetry and to keep the surface honest
(there is nothing on disk to read).

This is stronger than watches-view's lint (which allows
`vim.uv.fs_open`+`fs_fstat`+`fs_read` for `persist.read`).
The REPL view's directory has no `persist.lua` at all.

### D6. Event subscription minimised to four kinds; no `frame_changed`

The REPL subscribes to exactly: `session_started`,
`session_terminated`, `stopped`, `continued`. It does *not*
subscribe to `frame_changed`: there are no prior entries to
re-evaluate (per D4), and the prompt's next submission
captures `current_frame()` at submit time. Subscribing to
`frame_changed` would add a no-op handler — the rule "if
nothing changes, don't subscribe" wins.

`stopped` is needed (not just `session_started`) because the
prompt's enabled / disabled state tracks pause / run. A
session that starts but never pauses (e.g. while the
debuggee is running before its first breakpoint) renders
the prompt as `> (session running)` until `stopped` arrives.

### D7. Transcript is bounded; oldest entries are evicted FIFO

The transcript-entry count is capped at
`max_transcript_entries` (default 500). New submissions past
the bound evict the oldest entries in FIFO order. Eviction
drops per-entry state including any in-flight request
tokens; a response that arrives for an evicted entry is
rejected by the generation / entry-id check (D2 cb path).

**Why a bound?** Long-running sessions can produce arbitrary
transcripts. A 500-entry default is comfortable for most
sessions and bounds memory; users with niche needs can raise
the bound.

### D8. History is per-process, not per-session

The history ring is shared across sessions within a single
Neovim process. A user who attached to session A and
submitted `foo.bar`, then detached and attached to session
B, can still recall `foo.bar` via `<Up>`. This matches user
expectations of REPL history in any modern terminal-shell or
language REPL.

History is **not** persisted to disk per the proposal-review
decision. A future proposal can add an opt-in cross-restart
history file; that is explicitly deferred.

### D9. clear-transcript preserves history; recall remains useful

`clear-transcript` discards every transcript entry and
re-renders the empty-state message above the prompt. It does
NOT clear the history ring. The reason: history is the
user's authoring memory; the transcript is the rendered
output. Clearing the screen should not also wipe the
"command palette" of recently-used expressions.

### D10. Type-aware rendering and the prompt glyph share `DapperVariablesMeta`

The `> ` glyph at the start of every echoed-expression line
and at the prompt line is rendered as a `DapperVariablesMeta`
extmark (per the convention `loading.highlight_group`
shape). The user's input text on the prompt line renders
under `DapperVariablesName`. The echoed-expression text on
transcript echoed lines renders under `DapperVariablesName`.
Result values render under the type-aware family identical
to variables-view's "Type-aware value rendering with
default-linked highlights".

### D11. Jump-to-source defers to variables-view's contract for child rows; no-ops on entry roots and prompt

For child variable rows inside an expanded entry's subtree,
`jump-to-source` honours the conventions module's
jump-to-source surface (stored-candidate window →
first-non-panel-window → new-horizontal-split fallback). For
the entry-root rows (the echoed-expression line and its
value position) the action `vim.notify`s at INFO and is a
no-op. The prompt line behaves the same way. Watches-view
makes the same call for the same reasons.

### D12. The view's source layout follows the watches-view shape

The directory layout is:

```
lua/nvim-dapper/views/repl/
  init.lua    -- panel registration, lifecycle, action registration,
              -- TextChanged guard, history ring, configuration, _reset
  fetch.lua   -- submit pipeline, evaluate / variables request scheduling,
              -- per-entry state, generation counter, paging
  tree.lua    -- buffer rendering: transcript-region layout, prompt line,
              -- expand/collapse, type-aware highlight extmarks,
              -- per-entry loading / error rows
  prompt.lua  -- prompt-line read/write helpers, the TextChanged guard
              -- implementation (separated from init.lua to keep the
              -- guard mechanism testable in isolation)
```

`prompt.lua` is the one departure from watches-view's
`init/fetch/tree/persist/actions` layout. The REPL has no
`persist`; it has a `prompt` module whose responsibilities
(read prompt text, clear prompt text, manage the
TextChanged guard) are non-trivial enough to warrant
separation from `init.lua`. Likewise, the REPL has no
separate `actions.lua` since the action set is smaller
than watches' and naturally lives in `init.lua`.

## Risks / Trade-offs

- **[Risk — most important] The TextChanged guard fires on
  every prompt keystroke when the user is typing.** Naive
  implementations could re-render on every keystroke,
  hammering the buffer. → **Mitigation:** the guard reads
  the last-line text without re-rendering when only the
  prompt line has changed. Re-render is triggered only when
  a non-prompt line's content differs from the
  authoritative table — the common case (insert-mode typing
  in the prompt) is a single string-equality check per
  event.

- **[Risk] `nvim_buf_set_lines` inside a `TextChanged`
  handler can recurse.** → **Mitigation:** the handler
  enqueues the revert via `vim.schedule(...)` and uses a
  `reverting = true` flag to short-circuit the re-entrant
  `TextChanged` that the revert itself triggers.

- **[Risk] User invokes `:%d` while the prompt has unsubmitted
  text.** The user's draft is lost. → **Mitigation:** this is
  acceptable. `:%d` is a "I meant to do this" operation; the
  view treats it as a clear-transcript + clear-prompt event.
  The history ring is preserved (D9), so the user can
  `<Up>`-recall an earlier expression to rebuild the draft.

- **[Risk] `context = "repl"` lets adapters relax side-effect
  checks. A user could type `process.exit()` and crash the
  debuggee.** → **Mitigation:** this is the REPL contract.
  Unlike `watches-view`'s `context = "watch"` which asks the
  adapter to suppress side effects, the REPL is opt-in to
  side effects. Users know what a REPL is. Documented in
  README.

- **[Risk] An in-flight evaluate whose entry has been evicted
  by transcript bounding still occupies a slot in the
  single-in-flight queue.** → **Mitigation:** acceptable.
  The response is dropped on arrival per D2 / stale-response
  rule, and the queue advances. Worst case is one wasted
  round-trip per evicted-in-flight entry. The window for
  this is small (the queue drains serially and submissions
  drain into the bound's tail).

- **[Risk] The view's `_reset()` test hook does not delete
  any on-disk file (and is documented as such), but a future
  proposal that adds persistence could forget to update
  `_reset`.** → **Mitigation:** the CI lint banning every
  filesystem-write primitive in the directory is the
  enforcement. A future persistence proposal would have to
  loosen the lint, which is a clear, reviewable change.

- **[Risk] Tests for §3.4 compliance require asserting that
  submissions drain serially across evaluate-and-variables
  shared queues, which is more involved than watches-view's
  per-watch evaluate count.** → **Mitigation:** the shared
  `dap_stub.lua` already counts by command; the REPL test
  asserts both the per-submission `evaluate` count (= 1) and
  the cross-kind in-flight-at-most-1 invariant by tracking
  request issue/completion timestamps in the stub.

- **[Risk] The prompt line is the buffer's last line, but
  Neovim adds a trailing empty line by default
  (`fixendofline`).** The "last line" detection must account
  for whether that empty line is present. → **Mitigation:**
  the buffer is a scratch buffer with `buftype = nofile`
  for which `fixendofline` does not apply; the prompt's
  last-line position is `nvim_buf_line_count(buf)` and is
  reliable.

- **[Risk] In-process history is lost on `_reset()`.**
  → **Mitigation:** acceptable per D8. `_reset()` is a
  test-only hook.

## Open Questions

- **Should `clear-transcript` have a confirmation flow?** v1
  commits to: no. The action is a human side-effecting tool
  per project.md §3.2 and human tools do not require
  confirmation. A user who clears by mistake re-types from
  history (`<Up>` recall, D9).
- **Should the REPL surface adapter `output` events from the
  same session inline?** v1 commits to: no, that is the
  output-view's domain (proposal §"Coordination with sibling
  proposals"). A follow-up could expose an opt-in
  `include_output_events` config; the REPL spec is written
  so adding it would be additive (one new subscribed event
  kind, one new entry-shape variant).
- **Should submissions be queued while the session is
  running?** Decided in proposal review: no. The queue's
  semantics on termination are unclear; a future proposal
  can revisit.
- **Should the prompt line's text be tracked across panel
  view switches (variables → REPL → back to REPL)?** v1
  commits to: yes. The prompt-line text is part of the
  view's internal state and survives `on_blur`/`on_focus`
  cycles. It is cleared only by `submit`, by `clear-transcript`
  (no — D9 says transcript only), or by an explicit prompt
  clear (no v1 action; users delete the prompt line manually
  in insert mode).
- **What's the right default for `max_transcript_entries`?**
  v1 commits to: 500. Adjustable via `setup({})`.
