## Context

`nvim-dapper` already surfaces variable values in the Variables panel view.
However that panel requires a deliberate focus switch. Most modern debuggers
(VS Code, IntelliJ, Rider) show variable values as inline annotations directly
in the source file — the cursor stays in the source buffer and current values
are visible alongside the code.

The existing extmark-pool pattern and session-subscription pattern are
well-established; this change adds a new standalone module that composes them
without touching any existing module.

## Goals / Non-Goals

**Goals:**
- Show top-level (scope-direct) variable values as `eol` virtual text in the
  source buffer when the debugger is paused.
- Clear annotations when the debugger resumes or the session ends.
- Re-annotate when the focused frame changes (frame_changed / focus_changed events).
- Follow the same setup/subscribe/namespace lifecycle as existing views.
- Provide an `enabled` config flag (default `true`) so users can opt out.

**Non-Goals:**
- Expanding nested variables inline (only top-level scope variables).
- Annotating buffers not currently loaded in Neovim.
- Modifying the Variables panel, conventions module, or any existing view.
- Custom highlight groups — reuse `DapperVariablesName` / `DapperVariablesNumber` etc. from conventions.
- Fetching variable values that require a DAP `evaluate` request.

## Decisions

### 1. Module location: standalone module, not a panel view

The inline-values feature annotates source buffers, not a panel buffer. It
shares the subscription and pool lifecycle patterns, but is not registered with
`panel.register_view`. It lives at `lua/nvim-dapper/views/inline_values/init.lua`.

**Alternatives considered:**
- Integrate into the variables view — rejected; the variables view owns a
  panel buffer and its lifecycle is tied to mount/unmount. Inline values should
  be active regardless of whether the panel is open.

### 2. Namespace ownership: single namespace from the pool

`nvim_create_namespace` produces a global (not per-buffer) namespace ID.
One namespace from `extmark_pool` with concern `"inline-values"` covers all
source buffers. Clearing is done via `nvim_buf_clear_namespace(buf, ns.id, 0, -1)`
over every annotated buffer.

**Alternatives considered:**
- One namespace per buffer — unnecessary; a single namespace is sufficient and
  keeps pool usage minimal.

### 3. Buffer targeting: path-match against open buffers

On `stopped`, the event carries `frame.source.path` (absolute path from the
adapter). We iterate `nvim_list_bufs()`, skip unlisted / invalid / no-name
buffers, and annotate every buffer whose `bufname` resolves to the same
absolute path via `vim.fn.fnamemodify(name, ":p")`. Multiple windows on the
same file all pick up the annotations automatically because namespaces are
per-buffer.

**Alternatives considered:**
- Only annotate the buffer in the focused window — rejected; annotations in all
  windows showing the same file is the expected UX.
- Use `vim.uri_from_fname` matching — overkill for the common case; path
  normalisation via `fnamemodify` is sufficient.

### 4. Variable-to-line matching: token scan

For each top-level variable in scope we scan the buffer lines for exact word
boundary occurrences of the variable name (`%f[%w_]<name>%f[^%w_]`). We
annotate the first line that contains the name. This is a best-effort heuristic
that works well for local variables declared near their use.

**Alternatives considered:**
- DAP `inlineValues` capability (proposal from the DAP spec) — not yet
  supported by the adapters in common use; cannot be relied upon.
- No matching at all, just annotate the stopped line — too limited; most
  variables of interest are on surrounding lines.

### 5. Virtual text placement: eol, `= value`

Each annotated line gets one `virt_text` extmark at `eol` position with the
text `  <name> = <value>` using the same highlight family as the variables
view (`DapperVariablesName` for name, type-appropriate colour for value).
Multiple variables on the same line are concatenated with `  ` separator.

**Alternatives considered:**
- `overlay` or `right_align` — `eol` is the least intrusive and the standard
  choice for inline debugger annotations.
- A single extmark per variable (separate lines) — not possible with `eol`;
  `virt_lines` would be needed for that, but pushes lines down and is more
  visually disruptive.

### 6. Fetch depth: first-level variables only

After fetching scopes we issue one `variables` request per non-expensive scope
and annotate only the flat list of variables returned (no recursive expansion).
This keeps the annotation surface minimal and avoids issuing O(N) follow-up
requests.

### 7. Staleness guard: generation counter

Same pattern as existing views: a monotonic generation counter is bumped on
every `stopped` / `frame_changed` / `focus_changed` event. The response
handler drops the result if the captured generation is stale.

## Risks / Trade-offs

- **Heuristic name matching may produce false positives** (e.g. a local named
  `i` annotates every line containing the letter `i` as a word). Mitigation:
  short variable names common in languages like C are inherently ambiguous;
  document this as a known limitation. The word-boundary pattern minimises but
  cannot eliminate false positives.
- **High variable counts slow annotation** — if a scope has hundreds of
  variables the scan over buffer lines could be slow. Mitigation: cap the
  number of annotated variables per scope at a configurable `max_vars` (default
  50) and skip annotation if the buffer has more than `max_lines` (default
  10 000) lines.
- **Adapter path format differences** (Windows backslashes, URI paths) —
  Mitigation: normalise both the event path and buffer name via
  `vim.fn.fnamemodify(p, ":p")` before comparison.

## Open Questions

- Should annotations follow frame changes triggered by the user navigating the
  Stack view (`frame_changed`)? Current answer: yes — the design handles
  `frame_changed` and `focus_changed` identically to `stopped`.
- Should there be a per-filetype opt-out? Deferred — not in scope for V1.
