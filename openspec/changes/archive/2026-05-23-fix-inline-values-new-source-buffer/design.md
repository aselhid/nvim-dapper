## Context

Inline values currently fetch the focused frame, resolve its `source.path`, and
scan matching listed buffers once per `stopped`, `frame_changed`, or
`focus_changed` event. If no matching buffer exists during that pass, the
pipeline returns early and no later event rechecks the newly opened source
buffer. This is visible when stepping into a source file that `nvim-dap` opens
as part of its stopped-frame jump.

The existing design intentionally does not open buffers for annotations. That
constraint still matters: source display remains owned by `nvim-dap` or by the
user, while inline-values only decorates buffers that already exist.

## Goals / Non-Goals

**Goals:**
- Annotate a source buffer that becomes loaded or displayed after the pause
  event while the debugger is still paused on the same frame.
- Keep annotations scoped to the current generation so stale delayed work cannot
  annotate an old frame.
- Continue annotating all matching buffers for the same source path.
- Preserve the existing no-buffer-creation behavior.

**Non-Goals:**
- Do not change stopped-frame source-window selection.
- Do not add a public API or configuration option.
- Do not support source-reference-only buffers that cannot be matched to a
  stable `source.path`.
- Do not expand nested variables or change the variable-to-line heuristic.

## Decisions

### 1. React to buffer availability, not source navigation internals

Inline-values should install a small autocmd surface for buffer availability
events such as `BufReadPost`, `BufWinEnter`, and `BufEnter`. When such an event
names a buffer whose resolved path matches the currently paused frame source,
the module re-runs annotation for the current generation.

**Alternatives considered:**
- Hook `stopped_source_targeting.switchbuf` after it displays the buffer. This
  would cover Dapper-managed source targeting only and would miss users who rely
  on default `nvim-dap` `switchbuf` behavior.
- Poll visible windows after a stop. This is simpler to reason about but adds
  work unrelated to user-visible buffer changes.

### 2. Track pending stopped-source context

The module should remember the latest annotatable frame context: generation,
frame id, session id if useful, and normalized source path. A buffer event only
does work when that context is still current and the debugger remains paused.
On `continued`, `session_terminated`, `adapter_failed`, or `attach_failed`, the
context is cleared along with extmarks.

**Alternatives considered:**
- Cache variables and place them directly when a buffer appears. This avoids
  repeated DAP requests but adds cache invalidation complexity across frame and
  focus changes. Re-running the existing annotation pipeline keeps the behavior
  consistent and bounded by the current generation guard.

### 3. Reuse the existing annotation pipeline

The implementation should split the current pipeline so source-path discovery,
matching-buffer discovery, DAP scope/variable fetch, scanning, and extmark
placement can be reused from both session events and buffer events. The buffer
event path must not place extmarks independently with a divergent algorithm.

**Alternatives considered:**
- Add a one-off buffer-event code path that only annotates the newly displayed
  buffer. This reduces code movement but risks behavioral drift from the
  existing stopped/frame-change path.

### 4. Coalesce duplicate buffer-triggered refreshes

`BufReadPost`, `BufWinEnter`, and `BufEnter` can fire close together for the
same buffer. The implementation should avoid unbounded duplicate request bursts,
for example by scheduling one pending refresh per generation/source path on the
next event-loop tick.

**Alternatives considered:**
- Let every matching buffer event issue requests. This is easier but can create
  redundant `stackTrace`, `scopes`, and `variables` requests during a single
  source jump.

## Risks / Trade-offs

- **Extra DAP requests on buffer events** -> Coalesce matching events and keep
  the existing `max_vars` and `max_lines` limits.
- **Autocmd lifetime leaks after reset** -> Use a dedicated augroup and clear it
  during `_reset()` and when setup is disabled.
- **Path mismatch for adapters reporting URI-like or source-reference-only
  sources** -> Keep the current path-normalization behavior and limit this
  change to frame sources with a concrete `source.path`.
- **Stale annotations after resume** -> Clear the pending source context and
  bump generation on the same resume/session-failure events that clear extmarks.
