## 1. Regression Coverage

- [x] 1.1 Add an inline-values regression test for a `stopped` event whose
  frame source path has no matching loaded buffer at first.
- [x] 1.2 In the regression test, load or display a listed source buffer for
  that path while the same generation is still paused and assert the expected
  `virt_text` extmark is placed.
- [x] 1.3 Add a cancellation test where a newer `stopped`, `frame_changed`, or
  `focus_changed` event advances generation before the matching buffer appears,
  and assert no stale extmark is placed.
- [x] 1.4 Add a no-buffer-creation assertion that the missing stopped source is
  not created, edited, displayed, or listed by inline-values before another
  component loads it.

## 2. Buffer Availability Tracking

- [x] 2.1 Add an inline-values augroup installed during `setup({ enabled = true })`
  and cleared during `_reset()` or disabled setup.
- [x] 2.2 Track the latest pending stopped-source context: generation, frame id,
  current thread/session as needed, and normalized source path.
- [x] 2.3 Clear the pending context on `continued`, `session_terminated`,
  `adapter_failed`, and `attach_failed`.
- [x] 2.4 On buffer availability events such as `BufReadPost`, `BufWinEnter`,
  and `BufEnter`, detect listed buffers whose normalized path matches the
  pending stopped-source context.

## 3. Annotation Pipeline Reuse

- [x] 3.1 Refactor source-path matching and annotation placement helpers so both
  session events and buffer events use the same scan and extmark code path.
- [x] 3.2 Ensure the buffer-event path reruns annotation only when the debugger
  is still paused on the pending generation and frame.
- [x] 3.3 Coalesce duplicate matching buffer events for the same generation and
  source path so a single source jump does not issue redundant request bursts.
- [x] 3.4 Preserve `max_vars`, `max_lines`, whole-word matching, and same-line
  concatenation behavior for deferred annotations.

## 4. Verification

- [x] 4.1 Run the inline-values test directory under Plenary.
- [x] 4.2 Run the relevant stopped-source-targeting tests to confirm the source
  jump behavior was not changed.
- [x] 4.3 Run the repository Lua lint/static check if available.
- [x] 4.4 Run `openspec status --change "fix-inline-values-new-source-buffer"`
  and confirm all required artifacts remain complete.

## 5. Same-File Call-Chain Placement

- [x] 5.1 Update the current inline-values spec to require frame-line-anchored
  variable occurrence selection.
- [x] 5.2 Add a regression test for `funA -> funB -> funC` where `funB` and
  `funC` share a file and an earlier `funB` variable occurrence must not
  capture `funC` inline values.
- [x] 5.3 Use the stopped frame's `line` from the `stackTrace` response to scan
  matching buffers from the stopped line forward, then backward to the nearest
  preceding occurrence.
- [x] 5.4 Run the inline-values test directory, Lua lint/static check, and
  OpenSpec status.
