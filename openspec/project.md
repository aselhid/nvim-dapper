# Project: A Debug Adapter UI for Neovim

A new debugging environment for Neovim, built on top of `nvim-dap`, targeting
JavaScript/TypeScript first via `vscode-js-debug`, with optional LLM-assisted
investigation as a layered feature.

The full design rationale lives in `docs/design-v0.5.md`. **This document is
the constitution.** Every OpenSpec proposal must be checkable against the rules
below in a single read. If a proposal cannot be checked against this document
in a single read, the proposal is too large.

---

## 1. Stack & runtime

- **Editor target:** Neovim 0.10+.
- **Language:** modern, idiomatic Lua. Use `vim.api` and `vim.uv` directly;
  do not introduce DOM-like UI abstractions.
- **DAP client:** `nvim-dap`. We do not rewrite the client; we build the UI
  and orchestration layers above it.
- **First-class debug adapter:** `vscode-js-debug`. JavaScript and TypeScript
  workflows are the priority target. Other languages are not v1 concerns.
- **Plugin layout:** standard `lua/<plugin>/`, `plugin/`, `tests/`. Tests run
  under `plenary.nvim` or `busted`. No build step.
- **LLM backends:** pluggable. Both local (Ollama / `llama.cpp` with GBNF) and
  cloud must be supported from day one. Structured-output enforcement is a
  precondition for backend support, not a nice-to-have.

---

## 2. Core philosophies

These four shape every other rule in this document. A proposal that violates
one of them is rejected even if it satisfies all of §3.

### 2.1 Debugger-forward

The project's identity is "a better JS/TS debugger for Neovim that happens to
have AI features." AI is a layer, not the brand. A user who disables every AI
feature must have a debugger that is materially better than `nvim-dap-ui` for
JS/TS workflows.

Implication: the debugger UI must be excellent on its own before any AI
capability is built on top of it.

### 2.2 Subtractive design & strict boundaries

The agent's surface is deliberately constrained. It is mostly read-only. It
never initiates. Side-effecting operations are *proposed* by the agent and
executed only after explicit user confirmation in the UI. The line between
"agent runs" and "user confirms" is firm.

Implication: every new agent capability must demonstrate that it cannot be
expressed by composing existing primitives before a new tool is added.

### 2.3 Trust & falsifiability

The agent will sometimes be wrong. Every claim it makes must be anchored to a
verifiable, one-click source annotation or DAP query result. Confidence is
signalled at the claim level: claims derived from DAP queries are
high-confidence; claims derived from LLM inference about code semantics are
hypotheses. The UI must distinguish them visually.

Implication: AI output never lives in a free-form prose blob. It is structured,
grounded, individually dismissable, and individually navigable to its evidence.

### 2.4 Latency as a UX problem

A debugger sits in the critical path of the user's flow. Blocking operations
are unacceptable. AI features must never slow down the non-AI experience. When
AI is working, the editor remains fully responsive — no modal spinners, no
input freeze.

Implication: all DAP I/O, LLM I/O, and tool execution is asynchronous via
`vim.uv`. Long operations stream progress. Cancellation is always available
and never throws away partial results.

---

## 3. Hard rules

A proposal is rejected if it violates any of the following.

### 3.1 AI never initiates

Every AI invocation is triggered by an explicit user action — keybind,
command, or typed query. No proactive suggestions on pause. No "I noticed
something" virtual text. No background investigations. Ever.

### 3.2 Two tool surfaces; the split is firm

- **Human debugger tools** (step, continue, breakpoint, conditional breakpoint,
  logpoint, watch, evaluate, jump-to-frame, REPL) are invoked by user keybinds
  and exist independently of AI. They work whether AI is on or off.
- **Agent tools** are a separate, registered surface. They are mostly read-only.
  Side-effecting agent operations (set-breakpoint, set-logpoint, modify watch,
  run-to-cursor) are *proposals* requiring explicit user confirmation in the
  UI before execution.

A proposal that exposes a side-effecting tool to the agent without a
confirmation flow is rejected.

### 3.3 No silent failure for AI features

When the agent cannot reach a conclusion, it says so. When a tool call returns
ambiguous or empty data, the agent surfaces that. The investigation log makes
failures visible. Confabulation in the absence of evidence is a critical bug,
not a cosmetic one.

A proposal that adds an agent capability without naming its failure modes and
how they are surfaced is rejected.

### 3.4 Lazy and viewport-aware data fetching everywhere

The UI never fetches the call stack for every thread on pause. It never
fetches every variable in a scope marked expensive. It never materialises
every element of a large array or every property of a deep prototype chain.
It fetches what is visible, plus a small lookahead, and defers the rest.

A proposal that fetches unbounded structures eagerly is rejected.

### 3.5 Namespace discipline for extmarks (`ns_pool`)

Every visual primitive that writes extmarks uses a named namespace from a
central pool. Namespaces are scoped per concern (inline values, AI
annotations, breakpoints, claim provenance, etc.) and per session where
appropriate. Cross-concern mark cleanup must be possible without scanning.

A proposal that introduces extmarks outside the pool is rejected.

### 3.6 State machine before ReAct

The orchestration paradigm is per investigation type, not per model tier:

- **Predictable shape (Story A-class):** hardcoded state machine. The LLM
  chooses parameters and synthesises the conclusion; it does not choose the
  next step.
- **Exploratory shape (Story B-class):** bounded ReAct, gated on a
  frontier-class model. Requires the circuit breakers below.

ReAct is not the default. A proposal for a new investigation type must
justify why a state machine is insufficient before proposing ReAct.

### 3.7 Circuit breakers are mandatory for any agent loop

Every agent loop (state machine or ReAct) ships with:

- consecutive-failure cap,
- total-call cap (tier- and story-aware),
- repeat-call detection,
- user-cancellable at all times, never throwing away partial findings.

A stuck investigation must be *visibly* stuck via an explicit lifecycle state.
"Thinking…" with no further detail is never an acceptable terminal state.

### 3.8 Infrastructure-integrity checks gate confident claims

The agent must recognise when it is being lied to by the runtime, or cannot
reach the runtime at all, and refuse code-semantic reasoning on top of bad
data. Source-map desync, session-attachment failures, build staleness, and
port races are all in-scope failure conditions and are surfaced concretely to
the user with actionable remediation.

A proposal for an analysis that depends on trustworthy source positions must
name which infrastructure-integrity tools gate it.

### 3.9 Tool output is the runtime's responsibility, not the LLM's

Tools that return code or AST data produce an intermediary representation
tuned for model consumption — line-numbered source, pruned ASTs,
tier-appropriate budgets. The runtime never asks the model to parse raw JSON
or unstructured source.

A proposal for a new tool must specify its intermediary representation and
its per-call output budget.

### 3.10 Conservative defaults

Out of the box: AI off, or AI on with the most cautious model setting and the
most restricted tool surface. The best ergonomic keybind slots go to debugger
operations (step, continue, breakpoint toggle, evaluate). AI features live in
a dedicated namespace (`<leader>d?`) and never claim prime slots.

A proposal that binds an AI feature to a prime keybind slot is rejected.

---

## 4. Out of scope for v1

The following are not v1 features. Proposals that add them are rejected unless
they are explicitly elevated by a separate scope-revision proposal:

- Languages other than JS/TS.
- Memory view, disassembly view, register view.
- Flame graph, profiler integration.
- Test-runner integration.
- Custom per-type visualizers.
- AI features beyond Story A (logical async reconstruction is v1.0, temporal
  data collection is v2.0).
- IDE-style features (project management, terminal integration beyond REPL,
  task runners).
- Cloud-only AI configurations. Local-model support is non-negotiable from
  day one.

---

## 5. UI primitives

The full vocabulary is four primitives. Everything else composes from these.
A proposal introducing a fifth primitive must justify why composition is
insufficient.

1. **The main panel.** Single window, switchable views (variables, stack,
   breakpoints, watches, REPL, output). Multi-pane available via config but
   never the default.
2. **Inline value virtual text.** Variable values rendered at reference sites
   in source buffers. Treesitter-aware, type-coloured, async,
   namespace-disciplined.
3. **The investigation surface.** Opens on agent invocation. Prompt,
   tool-call log, conclusion area, lifecycle states.
4. **Source-level annotations.** Distinct from inline values: claims with
   provenance, tied to investigations, individually dismissable, visually
   distinct from regular virtual text, focused-rendering by default (one
   claim illuminated at a time).

---

## 6. Proposal review checklist

Before `/opsx:apply` is invoked on any proposal, it must answer:

1. Which §2 philosophy or §3 rule does this capability serve?
2. Does it violate any §3 rule or §4 out-of-scope item?
3. If it adds an agent tool: what is the intermediary representation? What is
   the output budget? Is it read-only, or does it require the proposal-confirm
   flow?
4. If it adds an investigation type: state machine or ReAct? What are its
   circuit-breaker thresholds? Which infrastructure-integrity tools gate it?
5. If it touches the UI: which of the four primitives in §5 does it use? If
   it introduces a fifth, why is composition insufficient?
6. What are the failure modes, and how are they surfaced to the user?
7. If it claims latency improvements: what is measured, and how?

A proposal that cannot answer all seven is sent back for revision.

---

## 7. Phased development

The capability sequence is documented in `docs/development-plan.md`. Phase
boundaries are gates, not suggestions:

- **Phase 1 — Core UI.** Exit criterion: a user with AI fully disabled has a
  UI materially better than `nvim-dap-ui` for JS/TS. Until this is true, no
  Phase 3 work begins.
- **Phase 2 — Agent tool surface.** Exit criterion: every tool is
  independently exercisable from a Lua test harness, returns its intermediary
  representation, and has tests for its error paths. No LLM has touched any
  of this yet.
- **Phase 3 — LLM orchestration (Story A only for v0.1).** Exit criterion:
  Story A from the design doc is reproducible end-to-end on a local 7B/8B
  model with GBNF constraints.

Stories B and C are explicit non-goals for v0.1.

---

*The full design reasoning lives in `docs/design-v0.5.md`. When a proposal's
reasoning cannot be reduced to this document, consult the design doc — but
do not import its prose into proposals. Proposals reference rules; they do
not re-derive them.*
