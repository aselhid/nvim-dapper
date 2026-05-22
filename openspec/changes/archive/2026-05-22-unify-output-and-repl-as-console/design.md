## Context

`output-view` and `repl-view` were proposed and archived independently (`2026-05-21-add-output-view`, `2026-05-21-add-repl-view`). Both register with `panel.main`, both subscribe to the session manager, both render a read-only-ish scratch buffer inside the panel's single window, both consume `view-conventions`. They are causally entangled at runtime — a `console.log("x")` produces an OUTPUT event the user reads, then they ask the REPL `x.foo` — but rendering-wise they are completely isolated. The user has to `L` / `H` cycle the panel between them to read one stream while typing into the other. This is the "too much context switching" complaint that motivated this change.

The merge is structural: there is one buffer, one subscriber, one namespace, one scrollback, one prompt. The two streams keep their visual identity (category pills for output entries, `> ` echoed-expression line + value row for REPL entries) and their behavioural identity (output entries are read-only inert text; REPL entries support `expand` / `collapse` / `retry` / `load-more` and contribute to history). The chronological merge is enforced by appending to a single entry vector in event-arrival order.

The constraint that drives most decisions below is the `project.md` §3.4 "lazy and viewport-aware data fetching everywhere" rule combined with §2.4 "latency as a UX problem". The single-in-flight DAP fetch queue and the generation-counter staleness contract from `view-conventions` are non-negotiable; they apply to the new view exactly as they applied to `repl-view`.

## Goals / Non-Goals

**Goals:**

- One panel view (`console`) in place of two (`output`, `repl`) with no behavioural regression for either stream.
- Chronological interleaving of OUTPUT-event lines and REPL-submission entries in event-arrival order — the user reads "what happened" and "what I asked" in one timeline.
- Visual distinction at-a-glance: output entries carry their category pill (`[out] ` / `[err] ` / `[con] ` / `[tel] `); REPL entries carry the `> ` glyph in `DapperVariablesMeta`.
- The prompt is always pinned at the last line, regardless of what is happening above it. Output continues to append above the prompt while the user is typing.
- Every REPL behavioural feature (history, expand/collapse, retry, paged children, accessor-gated submit, generation-counter staleness) is preserved verbatim.
- Every output behavioural feature (`show_categories` gating, multi-line splitting, `clear_on_terminate`, per-category pill highlights) is preserved verbatim.
- Hard cut for breaking changes: no compatibility shim re-exporting `output` or `repl` view ids.

**Non-Goals:**

- A user-toggleable filter over the merged timeline (e.g. "show REPL only" / "show stderr only" buttons). Filtering is a follow-up; v1 ships the unfiltered chronological timeline.
- Persisting transcript or output across Neovim restarts.
- Per-source independent scroll positions ("freeze output scroll, REPL keeps moving"). The unified timeline implies one scroll position.
- Inline source-link annotations on output lines (e.g. clickable file paths in stderr stack traces). The existing per-line `jump-to-source` on OUTPUT entries with DAP `source` payload is preserved as-is; richer parsing is out of scope.
- A `console-output-only` / `console-repl-only` config knob to restore the split-view experience.

## Decisions

### D1. One buffer, one entry vector, two entry kinds

The view holds a single ordered vector of entries. Each entry is one of:

- **`output_entry`**: a single line of program output. Fields: `kind = "output"`, `category` (one of `stdout|stderr|console|telemetry`), `text` (the raw line, no embedded `\n`), `source` (optional DAP source payload from the OUTPUT event, used by `jump-to-source`), `arrival_seq` (monotonic integer for tie-breaking with REPL entries).
- **`repl_entry`**: one REPL submission. Fields: `kind = "repl"`, `expr` (submitted expression text), `frame_id` (captured at submit), `gen` (generation captured at submit), `session_id` (captured at submit), `entry_id` (per-entry token used by the staleness contract), `state` (`loading | value | error | expandable`), `result` (for `value` state), `error` (for `error` state), `var_ref` (for `expandable` state), `expanded` (bool), `children` (lazily-fetched child variables when expanded), `child_pagination` (for `load-more`), `arrival_seq`.

Both kinds share a monotonic `arrival_seq` so render order is unambiguous. Appending is always at the tail of the vector; the vector is bounded by `max_entries` (FIFO eviction).

*Alternative considered:* two parallel vectors (one for output, one for REPL) with a merge step at render time. Rejected — adds a merge-sort step on every render that scales with transcript length, and complicates the bounded-entries invariant (do we bound each vector independently or the merged result?). One vector keeps the invariant trivially: `#entries <= max_entries`.

### D2. Buffer layout: transcript region + prompt region (verbatim REPL layout)

The buffer is laid out exactly as `repl-view` lays it out today: lines 1..(N) are the transcript region, line N+1 is the prompt region. The transcript region is the rendered projection of the entry vector; the prompt region is the single `> ` line at the last line. Buffer options match `repl-view`: `buftype=nofile`, `bufhidden=hide`, `swapfile=false`, `modifiable=true`, `filetype=dapper-console`.

The transcript-region read-only invariant is enforced by the **TextChanged guard pattern** from `view-conventions` (`editable_region`): the buffer is `modifiable = true`, and `TextChanged` / `TextChangedI` autocmds re-render from internal state on the next scheduler tick if any line above the prompt was modified. The prompt-prefix protection from `repl-view` applies verbatim — backspace through the `> ` prefix is recovered, leading `>`/space characters on the damaged line are stripped before re-prepending.

*Alternative considered:* split the buffer into three regions (output | REPL transcript | prompt). Rejected — the user picked the chronologically-interleaved layout, so there is only one transcript region by construction.

### D3. Rendering rules per entry kind

- **`output_entry`**: one buffer line, text content = `entry.text` (raw, no prefix in the buffer). A `virt_text` extmark at column 0 prepends `[out] `/`[err] `/`[con] `/`[tel] ` in the matching `DapperOutput*` highlight. Existing output-view behaviour, preserved verbatim.
- **`repl_entry` in `loading` state**: two buffer lines — the echoed-expression line `> <expr>` (with the `> ` glyph in `DapperVariablesMeta` and the expression in `DapperVariablesName`), and the per-entry loading placeholder (`loading…` styled per `view-conventions.loading`).
- **`repl_entry` in `value` state with no `variablesReference`**: two buffer lines — the echoed line, and the value line in the appropriate `DapperVariables*` type-aware group.
- **`repl_entry` in `expandable` state**: the echoed line, the value line with a `▸`/`▾` marker, then (if expanded) child rows rendered by the variables-view tree-renderer. Lazy fetching applies — children are not auto-fetched on `evaluate`; they fetch only on `expand`.
- **`repl_entry` in `error` state**: the echoed line, then an error row in `DapperVariablesError` with a `retry` affordance.

Output entries are visually noticeable not because they have a prefix glyph in buffer text — they don't — but because the leading virt-text pill is highlighted. REPL entries are visually noticeable because the echoed line starts with `> ` (in buffer text). The two glyphs are visually distinct on every colorscheme that distinguishes `Comment` from any of the `DapperOutput*` defaults (`Normal` / `DiagnosticError` / `Comment` / `NonText`). The `[con]` pill linked to `Comment` and the `> ` REPL glyph linked to `DapperVariablesMeta` (also `Comment`) are colourwise indistinguishable but structurally distinct — `[con] ` is virt-text at column 0, `> ` is real buffer characters. The user can always tell which line is which by whether deleting it is reverted (output entry: yes; prompt line: no; REPL transcript line: yes via the guard).

### D4. Subscriber and event handling

The console view holds one subscription with id `"console-view"`. It subscribes at first `on_mount`, unsubscribes at `on_unmount`. The handler acts on five event kinds (the union of the two retired views' minimal sets):

- `session_started`, `session_terminated`, `stopped`, `continued` — REPL-side semantics: bump generation, update prompt state, conditionally clear entries (`session_started` always clears for the new session start case; `session_terminated` clears only when `clear_on_terminate = true`).
- `output` — output-side semantics: append one entry per non-empty sub-line of `body.output`, gated by `show_categories`.

The handler MUST NOT issue DAP requests directly; it MUST enqueue work via `vim.schedule`. Existing `repl-view` and `output-view` event-dispatch invariants apply verbatim.

*Generation bump taxonomy:* `session_started`, `session_terminated`, `stopped`, `continued`, AND `clear-console`. NOT `submit` (would drop queued responses from rapid successive submissions, matching the `repl-view` rationale). NOT `output` (output events do not invalidate in-flight REPL responses).

*Alternative considered:* output events bump the generation too. Rejected — output is asynchronous wrt REPL submission; an in-flight `evaluate` against frame 7 is unaffected by a `console.log` arriving while it is in flight.

### D5. `clear_on_terminate` applies to the merged entry list

When `clear_on_terminate = true` and `session_terminated` arrives, **every** entry is discarded — output and REPL alike. When `clear_on_terminate = false` (the default), entries remain. This matches the behavioural intent of both retired views (each cleared its own state); applied to the merged view, the union of the two prior behaviours is preserved.

*Alternative considered:* clear only REPL entries on terminate (because output entries are "passive observations" worth keeping). Rejected — the user gets a single clear-on-terminate switch; separating it would re-introduce the dual-mental-model problem the merge is supposed to solve.

### D6. `clear-console` replaces `clear-output` and `clear-transcript`

One action, one keybind (`<C-l>`). Discards every entry in the vector. Bumps the generation (so in-flight `evaluate` / `variables` responses are dropped per the staleness contract). Does NOT clear the history ring buffer (matching `repl-view`'s `clear-transcript` semantics). Does NOT clear the prompt-line text (the user might have a half-typed expression they want to keep).

*Alternative considered:* keep two actions (`clear-output` removes only output entries; `clear-transcript` removes only REPL entries) under the same buffer. Rejected — the user picked the chronological merge as a way to *reduce* context switching; offering two clears re-introduces the dual model. If filtering becomes a v2 feature, scope-clear actions can return.

### D7. Submit semantics: bytewise preserved from REPL view

The submit named action, prompt-prefix protection, accessor pre-checks (`current_session()` first, then `is_paused()`), per-entry loading placeholder, atomic placeholder→value swap, error rendering, retry-with-original-frameId, history ring buffer push, single-in-flight DAP queue — all carry over verbatim. The only difference is that the echoed-expression line and value/error/expandable subtree append to the *shared* entry vector instead of a REPL-only transcript.

### D8. FIFO eviction across the merged vector

`max_entries` (default 500) bounds the merged entry vector. The oldest entry is evicted first, regardless of kind. An in-flight REPL request whose entry is evicted has its response dropped via the per-entry-token clause of the staleness contract.

*Alternative considered:* separate bounds per kind (`max_output_entries`, `max_repl_entries`). Rejected — gives the user two knobs that solve the same problem (a too-long scrollback) and requires the user to predict the ratio of their two streams. The single bound is simpler and matches the chronological-merge mental model.

*Calibration:* `repl-view` defaulted to 500 transcript entries; `output-view` defaulted to 1000 lines. The merged default is 500 — the lower of the two. REPL transcript entries are heavier (each potentially spans many buffer lines via expansion), so the conservative cap is appropriate. Users can raise it.

### D9. Configuration surface — union with renames

The view's `setup(opts)` accepts the union of the two retired views' configs, with one rename:

| Key                  | Type    | Default | Origin                                                  |
|----------------------|---------|---------|---------------------------------------------------------|
| `max_entries`        | integer | 500     | renamed from `max_transcript_entries` / `max_lines`     |
| `clear_on_terminate` | boolean | false   | shared name; merged semantic (D5)                       |
| `debounce_ms`        | integer | 16      | shared name                                             |
| `show_categories`    | table   | `{ stdout=true, stderr=true, console=true, telemetry=false }` | from output-view |
| `page_size`          | integer | 100     | from repl-view                                          |
| `history_size`       | integer | 100     | from repl-view                                          |

Unknown keys raise. The rename `max_lines` / `max_transcript_entries` → `max_entries` is the only user-visible rename. There is no shim accepting the old names. This is a deliberate hard cut.

### D10. Identifiers reserved by the console view

- View id: `"console"`. View name: `"Console"`.
- Subscriber id: `"console-view"`.
- Extmark concern: `"console-view"`.
- Filetype: `"dapper-console"`.
- Action names registered: `submit`, `recall-previous`, `recall-next`, `clear-console`, `expand`, `collapse`, `expand-all-children`, `collapse-all-children`, `jump-to-source`, `retry`, `load-more`.

Identifiers released back to the panel registry: `"output"`, `"repl"` (view ids); `"output-view"`, `"repl-view"` (subscriber ids and extmark concerns); `"dapper-output"`, `"dapper-repl"` (filetypes); `clear-output`, `clear-transcript` (action names).

### D11. Keybinds delta

`lua/nvim-dapper/keymaps/views.lua` and the `debugger-keybinds` spec are updated:

- `M.defaults.output` removed.
- `M.defaults.repl` removed.
- `M.defaults.console` added — value is `repl_defaults` (today's REPL defaults) with `clear-transcript` renamed to `clear-console`, and `jump-to-source` extended with `<2-LeftMouse>` (today's output default includes mouse; REPL default does not).
- `cycle-view-next` / `cycle-view-prev` (`L` / `H`) unchanged — they cycle the panel's registered views, and after this change the panel has one fewer view in the cycle.

The merged default table:

```
console_defaults = {
  ["jump-to-source"]        = { "<CR>", "o", "<2-LeftMouse>" },
  ["expand"]                = { "<Tab>", "l" },
  ["collapse"]              = "h",
  ["expand-all-children"]   = "zR",
  ["collapse-all-children"] = "zM",
  ["retry"]                 = "r",
  ["load-more"]             = "]p",
  ["cycle-view-next"]       = "L",
  ["cycle-view-prev"]       = "H",
  ["submit"]                = { mode = "i", lhs = "<CR>" },
  ["recall-previous"]       = { mode = "i", lhs = "<C-p>" },
  ["recall-next"]           = { mode = "i", lhs = "<C-n>" },
  ["clear-console"]         = "<C-l>",
}
```

### D12. Lint reservations carry over and consolidate

`scripts/lint.lua` enforces today (per the retired specs) bans on `nvim_create_namespace`, raw window-creation calls, `vim.keymap.set`, `dap.listeners` direct imports, and persistence I/O inside `lua/nvim-dapper/views/output/` and `lua/nvim-dapper/views/repl/`. The same bans apply to `lua/nvim-dapper/views/console/`. The retired-directory entries are removed from the lint configuration after the directories are deleted; the new entry is added.

### D13. File layout under `lua/nvim-dapper/views/console/`

```
lua/nvim-dapper/views/console/
  init.lua       -- registration, lifecycle, action registration, render orchestration
  prompt.lua     -- prompt-line rendering, prompt-prefix protection (from repl)
  tree.lua       -- transcript rendering: output entries + REPL entries + child subtrees
  fetch.lua      -- DAP request issue + response handlers (evaluate + variables)
  entries.lua    -- the merged entry vector, append/evict/clear, generation counter
```

`entries.lua` is the new module — neither retired view had a structurally identical store. Pulling it out of `init.lua` keeps the lifecycle module small.

## Risks / Trade-offs

- **Risk:** Merged scrollback can hide REPL entries under a burst of `console.log` output, hurting REPL ergonomics. → **Mitigation:** the prompt is pinned at the last line, the user always sees their current cursor position. For history-walking they have `<C-p>` regardless of what is scrolled. A v2 filter (D-non-goal) can address the visual hiding if it bites.
- **Risk:** Visual ambiguity between `[con]` virt-text pill and `> ` REPL glyph on minimal colorschemes. → **Mitigation:** structural distinction (column 0 virt-text vs. real buffer characters at columns 1-2) is preserved; users can always tell by where the line breaks under `:set list`. Re-linking `DapperOutputConsole` to a non-`Comment` group is in the user's hands per the existing fallback contract.
- **Risk:** Hard-cut breaking change strands users who configured `setup({ output = {...}, repl = {...} })`. → **Mitigation:** the plugin is pre-1.0; per the project's "don't add backwards-compatibility hacks" stance, the migration is announced in the change-archive notes. The setup function raises a clear error naming the removed keys.
- **Risk:** A user's `<C-l>` muscle memory keeps working (same key, new action name) but a user who customised `keymaps.repl.clear-transcript` or `keymaps.output.clear-output` to a non-default key will silently lose that binding when their config errors. → **Mitigation:** the keymap merger raises a clear error naming the removed view ids `repl` / `output` and the removed action names `clear-transcript` / `clear-output`, pointing at the migration target.
- **Risk:** Single FIFO eviction across kinds means a long REPL session with sparse output retains old output indefinitely until evicted; conversely a noisy `console.log` loop will evict REPL entries the user wanted to keep. → **Mitigation:** the user can raise `max_entries`. A v2 filter (D-non-goal) and per-kind retention are the principled fix.
- **Trade-off:** The REPL view's `view.list_actions()` exposed eleven actions; the console view exposes eleven (different) actions. Action-name parity is *not* preserved (`clear-transcript` → `clear-console`, no `clear-output`). Tests against the old action list MUST be rewritten.
- **Trade-off:** Two retired spec capabilities (`output-view`, `repl-view`) leave behind ~33KB and ~50KB of archived requirement text. The retirement is recorded by REMOVED markers in the spec deltas; the archive command produces tombstone directories.

## Migration Plan

1. Implement `lua/nvim-dapper/views/console/` against the new `console-view` capability spec; do not delete the old view directories yet.
2. Land the keymap delta: rename `M.defaults.repl` → `M.defaults.console` (with the action rename), remove `M.defaults.output`.
3. Switch `lua/nvim-dapper/init.lua` from `views.output.setup` + `views.repl.setup` to `views.console.setup`.
4. Run the full test suite; once it passes against the new view, delete `lua/nvim-dapper/views/output/` and `lua/nvim-dapper/views/repl/` and their tests.
5. Archive the change via `/opsx:archive`; the archive command writes REMOVED markers for `output-view` and `repl-view` and adds `console-view`.

No runtime rollback is feasible after step 4 — the old view modules are gone. Rollback is "revert the commit"; pre-1.0 plugin, this is acceptable.

## Open Questions

- None. Every clarifying question was resolved in the proposal-input pass: chronological merge, remove old views, all REPL features preserved, prompt pinned at last line with disabled placeholders.
