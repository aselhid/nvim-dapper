## Context

The variables view is the first production consumer of `panel.register_view`
and the first production consumer of `extmark_pool.concern`. It is also the
first module that needs to issue DAP requests (`scopes`, `variables`)
directly — the session manager is deliberately request-free (per its spec's
"No UI, no DAP request orchestration" requirement). Today, the
session-manager CI lint forbids `dap.session()` access from any file outside
`lua/nvim-dapper/session/`, so the view has no legal path to fetch the data
it must render. Resolving that without inventing a broad helper is the
central architectural decision in this design.

Beyond the request gap, the view is the first surface in the project where
`project.md` §3.4 (lazy / viewport-aware fetching) is load-bearing in
practice. Variable trees are the largest data structures users routinely
inspect; eager fetching is the dominant performance complaint across prior
art (design-doc §3.6). The view must implement a fetch policy that is
*verifiably* lazy — i.e. testable by counting requests, not just by
inspection.

The view is also the convention-setter for the three sibling Group A views
(`add-stack-view`, `add-breakpoints-view`, `add-watches-view`). Decisions
made here about tree rendering, expand/collapse action shape, empty/loading
states, and named-action publication become the de facto contract those
proposals inherit. They are surfaced as explicit spec deliverables (see
`specs/variables-view/spec.md`, "Reusable view-author conventions").

## Goals / Non-Goals

**Goals:**

- A correct, fast, lazy, viewport-aware variables tree for the focused
  frame of the focused session.
- Verifiable §3.4 compliance: tests assert request counts on `stopped`,
  not just rendered output.
- Five reusable conventions named explicitly enough for sibling views to
  reference them by name in their own proposals.
- A named-action surface (`expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`) that `add-debugger-keybinds`
  can wire later without re-discovering the view's internals.
- Minimum-surface CI-lint narrowing: views may call
  `dap.session():request(...)`, and nothing else from `dap.*`.

**Non-Goals:**

- Editing variable values (`setVariable` DAP request). Side-effecting
  DAP write paths are explicitly deferred.
- Hover / floating preview of variable values.
- Hex/octal/binary numeric toggles, locale-aware number formatting.
- Custom per-type visualizers (`project.md` §4 out-of-scope).
- Watch pinning. That is `add-watches-view`.
- Inline virtual-text rendering at source-reference sites. That is
  `add-inline-virtual-text-values`.
- Keybindings to the view's actions. That is `add-debugger-keybinds`.
- Treesitter-highlighting stringified values inside the tree. Useful
  but deferred (see Open Questions).
- Cross-stop state preservation that requires variable-reference
  matching across `stopped` events. See "Decisions: expansion-state
  preservation policy".

## Decisions

### D1. DAP requests are issued by views, not the session manager

The session manager remains a pure state/event module. Views obtain
session/frame *state* from the session-manager accessors and *issue
DAP requests themselves* via `require("dap").session():request(...)`.

**Alternative considered:** add a `session.request(command, args, cb)`
helper to the session manager. **Rejected** because it directly
contradicts the manager's "No UI, no DAP request orchestration"
requirement, and because a general request helper is the kind of
surface that subtly accumulates orchestration responsibilities over
time (retries, deduplication, caching) — exactly the coupling the
subtractive-design philosophy in `project.md` §2.2 warns against.

**Lint impact:** the session-manager CI lint requirement is narrowed
to permit `dap.session():request(...)` from files under
`lua/nvim-dapper/views/`. All other `dap.*` access from view files
remains forbidden. See the modified-capability delta for the exact
language.

### D2. Single namespace per view, requested at first mount

The view requests one namespace from the extmark pool with concern
`"variables-view"`. All extmarks the view emits — indentation guides,
type colouring, expand/collapse markers, error pills — use that single
namespace. This honours §3.5 and keeps cross-concern cleanup cheap.

**Alternative considered:** one namespace per visual kind (indent /
type / marker). **Rejected** as premature; a single namespace is
sufficient for cleanup granularity here because all of the view's
extmarks are scoped to the view's own buffer, which can be cleared
wholesale on refresh.

### D3. Lazy-fetch trigger: both scroll and cursor focus, with a single window-of-interest computation

On `stopped` and `frame_changed`, the view issues exactly one
`scopes` request. Each returned scope renders as a top-level node.
For each non-expensive scope, the view eagerly issues exactly one
`variables` request with `start = 0, count = N` where N is the
**eager-window size** (config; default 32, see D5). Expensive scopes
render collapsed with no eager fetch.

After the initial render, additional fetches are triggered by a single
"window of interest" computed as the union of:

- visible rows in the panel window (via `vim.fn.line('w0')` /
  `'w$'` on the panel window), and
- a small lookahead band around the cursor (default 16 rows above and
  below).

A debounced (16ms) handler recomputes the window on `CursorMoved`,
`WinScrolled`, and after every render. Variable references inside the
window that have not yet been fetched are enqueued; the queue is
drained one request at a time (no parallel fan-out) to keep ordering
predictable and to avoid hammering a slow adapter.

**Alternative considered:** focus-only (fetch on `<CR>`/expand only)
or scroll-only. **Rejected**: focus-only feels laggy for keyboard `j`
sweeps past the eager window; scroll-only misses the case where a user
expands a node off-screen via a keybind. Both-with-debounce covers both.

### D4. Expansion is the only request trigger for `variablesReference > 0` children

A variable with `variablesReference > 0` is rendered as a collapsible
node. Children are NOT fetched on initial render of the parent, even
inside the window of interest. The user must expand the node (via the
`expand` named action, typically bound to `<CR>`) to trigger the
`variables` request for that reference. This is the literal §3.4
contract: "what is visible, plus a small lookahead, and defer the
rest." Lookahead does not recurse into children.

### D5. Eager-window and paging defaults

- **Eager-window size (N):** 32 variables per scope at scope-open.
  Rationale: comfortably covers the visible rows of a typical panel
  height (15 rows by default) plus lookahead, without enumerating
  hundreds of locals in deeply scoped frames.
- **Array/long-list page size:** 100 elements per `variables` request,
  driven by `start`/`count`. Past the first page, the view appends a
  synthetic "Load more (X remaining)" row that the user activates to
  request the next page.
- **Both are config:** `setup({ eager_window = ..., page_size = ... })`.
  Out-of-range values (`<= 0`, non-integer) are rejected at setup.

### D6. Expensive scopes are collapsed with an explicit gate

A scope where DAP's `Scope.expensive == true` is rendered collapsed
with a label like `(expensive — expand to load)`. Expanding triggers
the same `variables` request as a normal scope but only after the
user's explicit action. The view MUST NOT auto-expand expensive scopes
on any event — including `frame_changed` to the same logical frame.

### D7. Lazy-presentation variables (`presentationHint.lazy`)

DAP marks some variables (typically getters) as `presentationHint.lazy
== true`, meaning evaluating them may trigger side effects. The view
renders these with a distinct affordance (e.g. `(lazy — expand to
evaluate)`) and does not include them in the eager-window count for
their parent scope. Expansion triggers the evaluation via the same
`variables` request mechanism as any other node. This is debugger
hygiene: inspection must not silently run user code.

### D8. Expansion-state preservation: same-frame only, by structural path

When a `stopped` event arrives for the same `(session_id, thread_id,
frame_id)` as the previous stop (e.g. successive steps within a
function), the view preserves expansion state by **structural path**:
the sequence of scope name and variable names from the root. This
avoids relying on `variablesReference` values, which are not stable
across stops. On a different frame (different `frame_id`), expansion
state is reset.

**Risk:** structural-path matching can be wrong when two siblings
share a name (e.g. an array of objects with duplicated keys). The
view falls back to "expand by position" when names are not unique
within a parent — i.e. the Nth child of the parent at the same
position is treated as the same node. Documented limitation; not a
correctness violation.

**Alternative considered:** reset all expansions on every `stopped`.
**Rejected** because the step-into / step-over loop is the single most
common debugger interaction, and losing context on every step would
make the view feel hostile.

### D9. Error rendering is in-tree, never silent

If a `scopes` or `variables` request fails (timeout, adapter error,
invalid reference), the corresponding tree node renders with a visible
error pill (e.g. `(failed: <message>) [r]`) and a `retry` named action
the user can invoke from the cursor. The error is highlighted with
`DapperVariablesError` (default-linked to `DiagnosticError`). The view
MUST NOT silently omit a failing node — that would violate the spirit
of §3.3 (no silent failure).

### D10. Jump-to-source

When the cursor is on a variable whose presentation hint or value
includes a source location (DAP `Variable.presentationHint.attributes`
includes `"hasObjectId"` paired with adapter-specific source-location
fields, or the value is a function reference whose evaluation returns
a source position), the `jump-to-source` named action opens that
location in the previously-focused source window (the window the user
came from when entering the panel). If no source location is
available, the action no-ops with a `vim.notify` at info level.

The view tracks "previously focused source window" via
`ctx.win`-aware bookkeeping in its `on_focus`/`on_blur` callbacks:
when the view gains focus from window W, the view stores W; on
`jump-to-source`, the view validates W (still valid, still in the same
tabpage) before reusing it, falling back to the first non-panel window
otherwise.

### D11. Type-aware value rendering uses default-linked highlight groups

Every type gets a highlight group, all `hi default link`-ed at setup:

| Type      | Group                     | Default link        |
|-----------|---------------------------|---------------------|
| string    | `DapperVariablesString`   | `String`            |
| number    | `DapperVariablesNumber`   | `Number`            |
| boolean   | `DapperVariablesBoolean`  | `Boolean`           |
| function  | `DapperVariablesFunction` | `Function`          |
| null/undef| `DapperVariablesNullish`  | `Constant`          |
| object    | `DapperVariablesObject`   | `Type`              |
| error     | `DapperVariablesError`    | `DiagnosticError`   |
| name      | `DapperVariablesName`     | `Identifier`        |
| meta      | `DapperVariablesMeta`     | `Comment`           |

The type is taken from DAP's `Variable.type` when present; when
absent, the view inspects `value` heuristically (quoted → string,
`true`/`false` → boolean, `null`/`undefined` → nullish, numeric → number).
No syntax highlighting *inside* the value string in v1 (see Open
Questions).

### D12. Named-action surface

The view exposes a per-view registration helper inside its module:

```lua
local view = require("nvim-dapper.views.variables")
view.action("expand",                  function(ctx, node) ... end)
view.action("collapse",                function(ctx, node) ... end)
view.action("expand-all-children",     function(ctx, node) ... end)
view.action("collapse-all-children",   function(ctx, node) ... end)
view.action("jump-to-source",          function(ctx, node) ... end)
view.action("retry",                   function(ctx, node) ... end)
view.action("load-more",               function(ctx, node) ... end)
```

Action handlers receive `(ctx, node)`: the standard view context
plus the tree-node identity at the cursor row (structural path +
node metadata). `view.dispatch(name, ctx)` resolves the node from
the cursor row before invocation; handlers never re-derive cursor
position themselves. Actions are *published*; binding them to keys
is the job of `add-debugger-keybinds`. The action surface is part
of the view's public API and is what the sibling Group A views
model their own action surfaces on.

`expand`, `collapse`, `expand-all-children`,
`collapse-all-children`, `jump-to-source`, and `retry` are the six
convention actions exposed through `conventions.actions` and
reused by sibling views. `load-more` is view-local (paging is not
universal across tree views) and is NOT part of the conventions
module.

## Risks / Trade-offs

- **[Risk — most important] Eager-window of 32 across N scopes, drained
  serially, defines the user-visible time-to-first-render after every
  `stopped`.** With three typical JS scopes (Local, Closure, Global —
  the last often expensive and therefore skipped), the view issues 1
  `scopes` + 2 `variables` = 3 round-trips before the user can read the
  Locals. At a typical adapter RTT of 5–20ms over a Unix socket that's
  15–60ms, which is fine. Over a slow remote adapter it is not. This
  trade-off is the most likely thing the user will notice if it is
  miscalibrated. → **Mitigation:** `eager_window` is configurable, the
  default (32) is conservative enough to fill the 15-row default panel
  plus lookahead but small enough to keep round-trip count in single
  digits, and a Phase 1.x revisit is anticipated once real-world
  profiling data exists. The serial-drain choice (D3) is the dominant
  variable; if the data shows latency-bound adapters are common, the
  spec's "at most one in flight" rule is the first thing to revisit.

- **[Risk] CI-lint narrowing is a foot-gun for future view authors.** A
  view could call `dap.session():request("setVariable", ...)` and
  introduce a side-effecting write path. → **Mitigation:** the
  narrowed lint is permission to *issue read-shaped DAP requests for
  the view's own data*; the contributing doc names `setVariable` and
  other write-shaped requests as forbidden in views until a dedicated
  proposal lifts the restriction. A future hardening could enforce
  this in the lint itself by allowlisting specific request command
  strings — deferred.

- **[Risk] Structural-path expansion preservation can mis-match siblings
  with duplicated names.** → **Mitigation:** documented limitation;
  positional fallback within parents where names are not unique;
  scoped to "same `(session, thread, frame)`" only, which is the
  step-within-function case where mis-match is least likely.

- **[Risk] Window-of-interest debounce can hide a fetch from the user
  during fast scrolling.** → **Mitigation:** debounce is short (16ms,
  one frame); the trailing edge fires after scroll settles, so
  steady-state visible rows are always fetched.

- **[Risk] Single in-flight request serialization is slower than
  parallelism for adapters that handle concurrency well.** →
  **Mitigation:** acceptable Phase 1 trade-off; ordering and
  predictability beat throughput here. Revisit if profiling shows the
  view-render loop blocked on serialized fetches.

- **[Risk] No request cancellation when the user steps past a pending
  fetch.** `nvim-dap`'s request API does not expose cancellation. →
  **Mitigation:** on `stopped`/`frame_changed`/`continued`/`terminated`,
  the view increments a generation counter and ignores responses for
  prior generations. The request still completes in the adapter but
  its result is dropped — wasted work, not incorrect render.

- **[Risk] Tests for §3.4 compliance require an instrumented `dap`
  stub.** → **Mitigation:** the test harness stubs
  `require("dap").session()` to return a fake that counts requests by
  command; assertions in `tests/views/variables/` count requests, not
  just rendered rows.

## Open Questions

- **Treesitter highlighting of stringified value contents.** Worth it
  for long JS object dumps. Deferred to a follow-up; the proposal
  commits to "no, in v1," with a hook (`DapperVariables` filetype +
  per-row extmarks tagging value spans) that a later proposal can
  attach treesitter to without re-architecting.
- **"Load more" UX shape.** A synthetic row vs. an extmark-virt-text
  affordance vs. an autoload-on-scroll-past trigger. The proposal
  commits to a synthetic row activated by a `load-more` named action;
  if usage shows scroll-past is preferred, a follow-up proposal can
  add it.
- **What counts as a "source location" for jump-to-source?** v1
  consumes only `Variable.presentationHint.attributes` plus any
  adapter-extended source fields exposed via `nvim-dap`'s standard
  variable shape. JS-debug-specific extensions (e.g. for source-mapped
  positions) are a follow-up.
