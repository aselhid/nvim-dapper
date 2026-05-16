# A Debug Adapter UI for Neovim

*With optional LLM-assisted investigation.*

## 0. Status of this document

**Version: v0.5.** This revision integrates two pieces of prior art surfaced after v0.4: ChatDBG (Levin et al., FSE 2025) and Debug2Fix (Garg & Huang, Microsoft, Feb 2026). Several design positions taken in earlier versions on theoretical grounds — the two-tool-surface split, the subagent-as-interface pattern, the necessity of atomic orchestration tools — now have empirical support, and the v0.5 amendments add references, an atomic-session-start primitive, expanded infrastructure-failure handling, and explicit acknowledgement of the "correct investigation, wrong outcome" failure mode. The decision log (§9) records what changed.

This is a **design document**, not a specification. It records the decisions made during the initial discussion of the project, the reasoning behind them, and the scope boundaries that follow. It does not prescribe implementation details — those are deferred to a later working document once the design choices below have been validated.

The audience is the project's author, future collaborators, and the author's future self. It assumes familiarity with `nvim-dap` but does not assume familiarity with the broader debugging-tools landscape.

---

## 1. What this project is

A new debugging environment for Neovim that:

- uses `nvim-dap` as its underlying DAP client (no client rewrite);
- ships a new UI layer on top of `nvim-dap` (replacing the role of `nvim-dap-ui` and `nvim-dap-view` for users who adopt it);
- targets **JavaScript and TypeScript first**, by way of `vscode-js-debug`;
- treats the **debugger** as the project's core identity, and treats **AI assistance** as an optional, opt-in feature layered on top.

The project's tagline is deliberately flat:

> *A debug adapter UI for Neovim, with optional LLM-assisted investigation.*

### 1.1 What this project is not

- **Not a `nvim-dap` replacement.** `nvim-dap` is mature and its design is sound. The interesting work lives above it, in the UI and in cross-tool orchestration. Rewriting the client buys nothing users will notice.
- **Not an AI debugger.** AI features are present but are not the project's identity. A user who disables every AI feature should have a debugger that is materially better than the existing options for JS/TS. If that bar is not met, no amount of AI features will save the project.
- **Not a general-purpose multi-language debugger in v1.** Other languages may follow, but JS/TS is the first-class target and the design will favour JS/TS workflows when tradeoffs arise.
- **Not an IDE.** No memory inspector, no flame graph, no integrated profiler, no test runner integration in scope for v1.

---

## 2. Why this project, why now

### 2.1 The DAP-layer ceiling

The most ambitious debugger features observed in mature IDEs (IntelliJ's logical async stacks, Smart Step Into, Force Return, Data Flow Analysis hints; Visual Studio's Parallel Stacks; VS Code's framework-aware visualizers) are **not features of the Debug Adapter Protocol**. They are features of:

- runtime-side instrumentation agents (e.g. IntelliJ's `debugger-agent.jar` loaded via `-javaagent`),
- deep static analysis fused with runtime state (IntelliJ's DFA engine), or
- framework-specific tooling tightly coupled to the IDE (the Java Stream Debugger, Spring context inspectors).

A DAP client that aims only to be a better DAP client is structurally limited to the protocol's surface. The Neovim DAP ecosystem has, to date, largely accepted this ceiling. Existing plugins (`nvim-dap-ui`, `nvim-dap-view`) compete on UI polish and ergonomics within the ceiling, not on crossing it.

This project rejects the ceiling. The thesis is that **DAP runtime data, LSP static analysis, Treesitter structural information, and an LLM acting as an agent over these three** can together deliver features that no pure-DAP client can deliver — and that JS/TS is the right first target because the JS/TS DAP adapter is exceptional and the static-analysis surface is rich.

### 2.2 Why JS/TS first

- `vscode-js-debug` is the most mature DAP adapter in existence. It implements protocol features that other adapters skip, handles source maps cleanly, and supports auto-attach and child-process debugging — all of which are present-but-rough in current Neovim UIs.
- TypeScript debugging is, at the protocol layer, handled by source maps — no language-specific instrumentation is needed. *In practice* source maps are fragile (see §5.6), but the cost lives in the agent's failure-handling, not in the adapter integration.
- The runtime is JavaScript, which means any future sidecar tooling can be JS. The whole stack is text-and-JSON, which Neovim handles natively.
- The async patterns that make logical-async-stack reconstruction valuable (promises, `await`, `Promise.all`, callback registration) are well-understood enough that an LLM can reason about them without runtime instrumentation. This is the structural advantage that justifies attempting Story B (§4.2) at all.

### 2.3 Why "debugger-forward"

Two positions were available:

- **AI-forward:** the project's identity is "AI-native debugger." AI features lead the readme, the demo, the name.
- **Debugger-forward:** the project's identity is "a better JS/TS debugger for Neovim that happens to have AI features." AI is a layer, not the brand.

Debugger-forward was chosen. Reasoning:

1. **Durability.** AI features age; the underlying tool either works or it doesn't. Five years from now, the AI integration patterns will have moved on; the debugger will still need to be a debugger.
2. **Trust.** The Neovim community's skepticism of AI tooling is, in its legitimate form (§5.1), a reasonable epistemic stance. Leading with AI invites — correctly — a higher bar for proof. Leading with the debugger lets the AI features earn their place through demonstrated usefulness, not through positioning claims.
3. **Defensibility.** "AI-forward" projects can be commoditised by anyone bolting an LLM call onto an existing plugin. "A well-designed debugger UI with carefully integrated AI" is much harder to replicate because the integration is the moat.
4. **It raises the base bar.** Choosing debugger-forward removes the option to use AI as compensation for a rough base. This is a feature, not a bug.

The decision is binding: it shapes the defaults, the keybinds, the readme, the demo videos, and the scope decisions that follow.

---

## 3. Design decisions

### 3.1 The base debugger must be excellent on its own

A user who disables AI must have a UI that is better than `nvim-dap-ui` for JS/TS workflows. This is the floor.

**Why:** see §2.3 point 4. Debugger-forward positioning means the debugger has to be the reason to choose this project.

### 3.2 The AI never initiates

Every AI invocation is triggered by an explicit user action — a keybind, a command, a typed query. There are no proactive suggestions on pause, no "I noticed something" interruptions, no virtual text that appears unprompted from the model.

**Why:**
- Pause is a high-attention moment; the user is forming a hypothesis. Unsolicited model output interferes with that process.
- Proactive AI is the failure mode that makes other AI tools feel intrusive. Eliminating it by design is cheap insurance.
- Users who want more aggressive integration can build it on top; users who want the debugger to be quiet by default can have that.

### 3.3 Keybinds favour the debugger

The most ergonomic keybind slots — single keystrokes, leader-key common pairs — go to debugger operations: step over, step into, step out, continue, breakpoint toggle, evaluate. AI features live in a dedicated namespace (e.g. `<leader>d?`) but never claim the prime slots.

**Why:** the human action a user performs ten times a minute is "step." The action they perform once every few minutes is "ask the agent." Keybind ergonomics should reflect frequency.

### 3.4 Single switchable panel as default; multi-pane as opt-in

The default UI is a single panel with switchable views (variables, stack, breakpoints, watches, REPL, output) — closer to `nvim-dap-view`'s model than `nvim-dap-ui`'s. Users who want multiple simultaneous panes can configure them; the default respects screen real estate and modal navigation.

**Why:**
- Multi-pane debugger UIs were criticised consistently across the source-document review as bloated and screen-hungry on the laptops Neovim users typically run.
- Modal, keyboard-driven navigation makes "switch the view" a near-zero-cost operation, which removes the main argument for showing everything at once.
- Single-panel-by-default does not preclude multi-pane-on-request, but multi-pane-by-default does crowd the screen for users who don't want it.

### 3.5 Virtual text as a first-class primitive

Variable values appear inline at their reference sites in source buffers, Treesitter-aware, type-coloured, asynchronously rendered, and respectful of the `ns_pool` discipline described in the architectural foundation material.

**Why:** virtual text is the single largest UX advantage the Neovim ecosystem holds over IDE-style debuggers. The user observes state changes without averting gaze. This is table stakes for the project, not a differentiator — but skipping it would be malpractice.

### 3.6 Lazy and viewport-aware data fetching throughout

The UI never fetches the call stack for every thread on pause. It never fetches every variable in a scope marked expensive. It never materialises every element of a large array. It fetches what is visible, plus a small lookahead, and defers the rest.

**Why:**
- The dominant performance complaint across the existing tooling landscape (across VS Code, IntelliJ, and `nvim-dap-ui`) is some variation of eager evaluation against unbounded structures. This is the single largest design lever for perceived responsiveness.
- For JS/TS specifically: Node services with hundreds of pending promises, React apps with deeply nested state, and large data structures in numerical or browser-side code are all common failure modes for naive UIs.

### 3.7 The investigation surface is the AI's home

When the user invokes the agent, an investigation opens. An investigation has:

- a **prompt** — the user's question, e.g. "why is `req.user` undefined here";
- a **tool-call log** — the sequence of DAP/LSP/Treesitter queries the agent issued and what each returned, visible and collapsible;
- a **conclusion area** — the agent's claims, structured as discrete statements rather than free-form prose;
- a set of **inline annotations** — virtual text or extmarks in source buffers, each tied back to a specific claim in the conclusion area.

Investigations have lifecycles: active, complete, dismissed. The user can pin an investigation to retain it across the session; otherwise dismissing it clears its annotations.

**Annotation rendering: focused, not blanket.** Annotations are not all rendered simultaneously. The investigation panel acts as the index; selecting a claim in the conclusion area illuminates *that claim's* source annotation, dimming or hiding the others. This is the default. Users can opt into "show all" via a keybind for the cases where a global view is wanted.

**Why:** see §5 on the trust calibration problem. The investigation surface is the structural mechanism by which AI output remains *grounded*, *auditable*, and *non-permanent*. Without it, AI features collapse into "ChatGPT in a sidebar," which the project explicitly rejects.

**Why focused rendering specifically:** an investigation with five claims spread across a 50-line function, all rendered as inline virtual text simultaneously, destroys the readability of the source it's meant to annotate. The user is back to "searching with eyes" — exactly the failure mode this project should reject. Focused rendering makes the investigation panel a navigational instrument, which suits Neovim's modal nature, and keeps the source buffer legible during the investigation.

### 3.8 Two distinct tool surfaces

Sharply separated:

- **The human's debugger tools:** step, continue, breakpoint, conditional breakpoint, logpoint, watch, evaluate, inspect frame, jump-to-frame. These are the load-bearing wall of the debugger and exist independently of AI.
- **The agent's tools:** a deliberately constrained, mostly read-only subset (e.g. evaluate-at-frame, list-references, find-assignments, walk-stack, fetch-source-around). Side-effecting operations (set-breakpoint, run-to-cursor) require explicit user confirmation in the UI before the agent can execute them.

**Why:** a bounded, auditable agent-tool surface is the difference between "the user is in control with AI help" and "the AI is debugging on behalf of the user." Debugger-forward positioning forecloses the second.

**Empirical support.** This was originally argued on first-principles grounds. The Debug2Fix paper (Garg & Huang, Microsoft, Feb 2026) provides direct empirical support: in their ablation, exposing debug tools (start session, breakpoint, inspect, control) directly to the main coding agent without a subagent wrapper produced *flat or degraded performance* across three frontier models — Claude Sonnet 4.5 dropped ~18% below baseline. The main agent rarely invoked the debug tools at all (~9% of instances), and even when it did, debugging sub-sequences were short (≤4 calls). Wrapping the same tools behind a debug-subagent interface raised invocation rates substantially and produced >20% pass-rate gains on bug-fixing benchmarks. The lesson directly transfers: tool surfaces meant for a specialised reasoning context should not be exposed to the general-purpose surface. The project's two-tool-surface split is the same architectural move, applied to human-vs-agent rather than main-vs-sub.

### 3.9 Local-model support from day one, with graceful degradation

The project supports local LLM backends (Ollama, llama.cpp, LM Studio, etc.) alongside cloud APIs. The local path is not a second-class citizen — it works, it's documented, and the v0.1 demo (Story A) is fully viable on a competent local 7B/8B-class model.

**Model-class tiers.** Different investigation types have different reasoning demands, and the design acknowledges this explicitly rather than pretending all features are universally viable:

| Investigation type | Minimum recommended model class | v-level |
|---|---|---|
| Story A — direct state inspection, single-hop causal chain | local 7B/8B | v0.1 |
| Story B — logical async stack reconstruction, multi-hop reasoning | frontier-class (cloud) or local 30B+ | v1.0 |
| Story C — temporal data collection, framework-aware reasoning | frontier-class (cloud) recommended | v2.0 |

When the user invokes an investigation type that exceeds the recommended class of the active model, the UI warns *before* the investigation starts — not after it produces garbage. The warning offers three options: proceed anyway with clearly-labelled lower-confidence output, switch to a configured higher-class model, or cancel. The choice is the user's; the project's job is to make the tradeoff visible.

**Structured output is a precondition, not a nice-to-have.** Local 7B/8B models routinely break tool-call format under casual generation — emitting conversational filler, malformed JSON, or partial schemas. Local-model support therefore *requires* grammar-constrained generation at the inference layer: GBNF in `llama.cpp`, JSON-schema constraints in compatible runtimes, or equivalent. The project does not attempt to support local backends that do not expose structured-output enforcement; that's a documented limitation, not a bug to fix later. Cloud providers with native tool-calling APIs (function-calling, JSON mode, tool-use) satisfy the same requirement through their own mechanisms.

**Context-window budget is a tier-specific concern.** Frontier-class models with 100k+ context can absorb a full investigation log without management; local 7B/8B models running at 4k–8k for fast time-to-first-token cannot. The implication: the local-model tier has a rolling-summarisation strategy for the investigation log (system prompt and most recent tool results stay in focus; older tool results are summarised). This is described further in §5.2.

**Why:**
- A meaningful fraction of users debug code touching credentials, customer data, or proprietary logic. Cloud-only AI integration excludes them.
- Local-model viability is also a forcing function on tool design: if Story A works with a local 7B, the tool surface is well-designed; if Story A requires a frontier model, the design is doing too much in the LLM and too little in the tools.
- But the inverse is also true: pretending current 7B-class models can reliably execute Story B's logical async reconstruction is a promise the design cannot keep. Multi-hop tool-use loops with strict JSON adherence degrade severely at that scale today. Honesty about the floor protects the project's reputation when users inevitably test it.
- Model capabilities will improve. The tier table will shift downward over time. The mechanism (advertised minimums, pre-investigation warnings, structured output, context management) is the durable piece; the specific thresholds are revisable.

### 3.10 Conservative defaults

Out of the box: AI off, or AI on with the most cautious model setting and the most restricted tool surface. Power users opt into more aggressive configurations explicitly.

**Why:** debugger-forward positioning means the default experience is the debugger. AI features are discovered, not imposed.

### 3.11 No silent failure for AI features

When the agent cannot reach a conclusion, it says so. When a tool call returns ambiguous or empty data, the agent surfaces that rather than confabulating. The investigation log makes the failure visible.

**Why:** the worst failure mode for the project is the agent confidently producing a plausible-sounding wrong answer that the user accepts. Every design choice in §5 below is in service of preventing this.

---

## 4. Demo stories

Three stories that scope the project across its anticipated lifespan. Each is a single demo that could be recorded and shown.

### 4.1 Story A — "The middleware mutation" — v0.1

Maya is debugging an Express app. A POST `/api/orders` request fails with a 500 and `Cannot read properties of undefined (reading 'userId')`. She runs the server under the debugger, fires the request, pauses on the unhandled exception, sees `req.user` is undefined.

She invokes the agent with a typed query: *why is req.user undefined here.*

The investigation surface opens. The tool-call log streams: *walking stack… checking middleware chain… evaluating req at frame 3…* Within a few seconds, three inline annotations appear:

- at `app.use(authMiddleware)` in `server.ts`: *"auth middleware registered here"*
- at `if (token) { req.user = decoded }` in `authMiddleware.ts`: *"req.user only assigned when token is present — token was '' at the failing request"*
- at the controller line: *"reached without req.user being set"*

The conclusion area summarises: *"The auth middleware sets `req.user` only inside an `if (token)` branch. For this request, the authorization header was an empty string. The controller assumes `req.user` exists."*

She dismisses the investigation, fixes the controller.

**What this validates:** the agent runs real tool calls. Output is grounded — every claim has a source location. The whole flow is keybind-driven, in Neovim, with no context switch.

**Scope:** v0.1. Achievable in months, not years. Establishes the agent-with-tools pattern, the investigation surface, the grounded-annotation primitive.

### 4.2 Story B — "The await that wasn't" — v1.0

Jordan is debugging a Node service aggregating three upstream APIs. A test fails intermittently — sometimes `inventory` is undefined in the aggregated result. He sets a breakpoint at the return, runs the test, pauses with the bad result.

He invokes the agent: *why is inventory undefined when the other two are populated.*

The synchronous stack only goes back to the test runner. The agent reads the source around the return point, identifies that `inventory` came from `await fetchInventory()` inside a `Promise.all([...])` two functions up, and reconstructs a *logical* async chain.

A new investigation panel opens labelled *Logical async chain*. Three frames are shown with variable state at each. The third — `fetchInventory` — is annotated: *"This promise resolved at line 84 of inventory.ts. The function returns `data?.items` and `data` was the response from `axios.get(url, { timeout: 50 })`. The response object at resolution time was `{ status: 408, data: null }`. The timeout fired."*

Underneath: *"`Promise.all` does not reject when an inner promise resolves to a non-error falsy value. `fetchInventory` returned `undefined` rather than throwing, so the aggregation succeeded with a missing field."*

**What this validates:** the project does what no pure-DAP client can do. Logical async stacks are reconstructed without a runtime agent, using LLM knowledge of JS async patterns plus targeted DAP queries. This is the demo that justifies the project's existence.

**Scope:** v1.0. The hardest part is not the reconstruction — it's the *trust calibration*. Every claim in the panel needs to be a click away from the actual variable, the actual line, the actual fetched response data. If the model gets it wrong here, the user is misled in a non-obvious way.

### 4.3 Story C — "The React re-render" — v2.0

Sam has a React app where a list component re-renders on every keystroke in an unrelated form. She knows it's a referential-equality issue; the list is six components deep.

She attaches the debugger to her dev server. She finds the list component and invokes a new agent action: *explain why this re-renders.*

The agent sets a conditional logpoint on the list's render function and on its parent's render, asks her to trigger the symptom once. She types in the form. The agent collects, across two consecutive renders, every prop passed to the list and its parent, with reference identity.

The investigation panel shows a table:

```
prop              render N    render N+1    identity changed?
items             [Array(12)] [Array(12)]   no  (same ref)
onItemClick       [Function]  [Function]    YES  ← new function
className         "list"      "list"        no
filterPredicate   [Function]  [Function]    no  (memoized)
```

The agent traces `onItemClick` up: passed from `ParentList`, defined inline in `Dashboard` as `onItemClick={(id) => handleClick(id, currentUser)}`. Annotation at `Dashboard`: *"This inline arrow function is recreated on every render. Memoize with `useCallback`."*

**What this validates:** the project is a debugging *environment*, not a debugger UI. It runs debugger-mediated investigations across multiple events in time, using framework knowledge (React's render model, reference equality, hook semantics) to structure the investigation. This is the homepage video.

**Scope:** v2.0. Probably 18+ months out. Requires logpoint-based temporal data collection, framework awareness, and a UI primitive for time-comparative data display.

---

## 5. The hard parts

Items that will determine whether the project ships, in roughly descending order of how much they should worry us.

### 5.1 Trust calibration

The agent will sometimes be wrong. The dangerous failure mode is *plausibly* wrong — confident-sounding explanations the user accepts before discovering the real bug elsewhere.

Design responses:

- **Confidence signalling at the claim level.** Claims derived from direct DAP queries (e.g. "the value at this address was 408") are rendered as high-confidence. Claims derived from LLM inference about code semantics (e.g. "the timeout fired because…") are rendered as hypotheses. The UI distinguishes them visually.
- **Falsifiability.** Every claim ships with a way to check it — a keybind that jumps to the evidence, a one-action way to inspect the underlying variable or response.
- **Challenge affordance.** The user can reject a claim ("I don't think that's right") and the agent re-runs with that as a constraint.
- **No silent failure.** Inability to reach a conclusion is reported explicitly, not papered over.

This is the project's highest-stakes design problem. Get it wrong and the project's reputation is "the AI debugger that lies."

### 5.2 The agent loop

The quality of the project is the quality of its tool-use loop — what queries the agent makes, in what order, how it handles tool failure, when it stops, when it asks the user.

The LLM choice matters less than people think. The *tool design* matters enormously. "Get stack" is too coarse. "Evaluate expression X at frame N" is right. "Find all assignments to variable V in the current file" probably needs to exist. The tool surface is the design surface.

**Orchestration paradigm: per-story, not per-tier.** A common error in agent design is to assume one orchestration shape fits everything. The project rejects this. Different investigation types want different loops:

- **Story A — state machine.** The investigation has a predictable shape: pause is hit, agent walks the stack from the failing frame, fetches the relevant variables, queries the LSP for assignments and references, synthesises a causal chain. This is *not* a problem that benefits from LLM autonomy. The loop is a hardcoded sequence of tool calls with the LLM responsible for parameter selection and final synthesis, not for choosing the next step. State machines are faster, more predictable, easier to debug, and work reliably on local 7B/8B models with grammar constraints.
- **Story B — bounded ReAct.** Logical async stack reconstruction genuinely needs the LLM to choose what to investigate next based on what it just learned. A `Promise.all` finding might prompt a query about the third promise; a `setTimeout` finding might prompt a query about scheduling. This is a ReAct (Thought → Action → Observation → repeat) loop, but bounded by the circuit breakers and tool-call cap below. ReAct is not available on local tier per §3.9; it requires a frontier-class model that can sustain multi-hop reasoning with disciplined tool selection.
- **Story C — orchestrated ReAct over a setup phase.** Temporal data collection has a state-machine phase (set up the logpoints, instrument the render path) followed by an analysis phase that is closer to Story B. The architecture matches: state-machine setup, ReAct analysis. Frontier-class model required for the analysis phase.

The rule, expressed simply: *predictable shape gets a state machine; exploratory shape gets bounded ReAct; pick per investigation type, not per model tier.* The model tier determines whether ReAct is *available* at all (§3.9); the investigation type determines whether ReAct is *appropriate* when it is.

**Parallel tool execution where independent.** The agent loop must support emitting multiple independent tool calls in a single LLM generation and executing them concurrently. The grammar / structured-output schema must permit an array of tool calls per step; the runtime must dispatch them in parallel and feed the combined results back to the context as a single observation. Examples of parallelisable groups: an `evaluate_at_frame` call plus a `find_references` query plus a `treesitter_node_at` query — three different subsystems, no shared mutable state, all can run at once.

Two constraints:

- **Same-subsystem calls are not always parallel.** DAP requests against a single session are sequential at the protocol layer — the adapter handles one request at a time per session. Two `evaluate_at_frame` calls on the same session serialise regardless of how they're issued. The runtime is responsible for knowing which tool families share a session and grouping accordingly.
- **Parallelism is a permission, not a requirement.** A state-machine loop that issues calls one at a time is free to do so. The design *enables* parallel issue when the LLM identifies independent calls; it does not force fragmentation of naturally-sequential investigations.

The latency budget (§5.4) assumes parallel issue where applicable. A Story A investigation with three sequential same-session DAP calls is irreducible; one with three independent cross-subsystem calls should not take 3× the time.

**Code representation: an intermediary format, not raw output.** Tools that return code or AST data (`get_source_around`, `treesitter_node_at`, `get_definition`) do not feed raw output to the LLM. They produce an intermediary representation tuned for model consumption:

- **Source chunks are line-numbered.** Every returned line has an explicit line number prefix, regardless of how the source is stored on disk. This is what makes `get_source_around` outputs reliably citable — the model produces "the assignment is on line 47" instead of "the assignment is in the if branch," and §3.7's source-annotation primitive has something concrete to anchor to.
- **AST output is pruned, not raw.** `treesitter_node_at` returns a compact textual representation — node type, span, key children, surrounding context — not a full JSON serialisation. Raw Treesitter ASTs are catastrophic in an 8k context and add noise even in 100k contexts. The pruning rule: include what the model needs to reason about structure, exclude what only matters for syntax-tree manipulation.
- **The intermediary is tier-aware.** Local-tier output is tighter (smaller surrounding context, more aggressive pruning); frontier-tier output can include more detail. This is one realisation of the tool-output budgets named below.
- **Representation is the design's responsibility, not the LLM's.** The runtime never asks the model to parse raw JSON or unstructured source. By the time output reaches the model, it has been formatted for consumption.

**Circuit breakers.** LLMs are stubborn. An agent that called `evaluate_at_frame` with malformed JS syntax and got back a parse error will, often as not, retry the exact same malformed call. Without limits, an investigation can stall in a tight loop of failing tool calls that look indistinguishable from a slow investigation. The design requires explicit halt conditions:

- **Consecutive-failure cap.** Three consecutive tool errors from the same tool, or four consecutive errors across any tools, halts the loop and surfaces a *Stuck* status to the user with whatever partial findings were collected.
- **Total-call cap.** A hard ceiling on tool calls per investigation, scaled by tier and story type. State-machine loops (Story A) have low caps (suggesting roughly 8–12 calls) because their shape is known. ReAct loops (Story B/C) have higher caps but still finite. Hitting the cap produces a *Stuck* status, not a confabulated conclusion.
- **Repeat-call detection.** Identical tool calls (same name, same arguments) within a short window are themselves a failure signal — they indicate the model is looping. The second occurrence is allowed; the third halts the loop.
- **User-cancellable always.** Circuit breakers are an automatic safety net; the user's cancel keybind always works regardless of where the loop is.

The principle: a stuck investigation must be *visibly* stuck, not invisibly slow.

**Tool-output budgets.** Tools that can return arbitrarily verbose output (`get_source_around` with a large context window, Treesitter context, large variable structures) have per-call output budgets. Budgets are tier-aware: local-tier tools return tighter, more summarised output; frontier-tier tools can return more detail. The intermediary representation above is the mechanism by which these budgets are enforced.

**Context management for the local tier.** The local-model tier requires a rolling-summarisation strategy for the investigation log:

- The system prompt and the investigation's prompt are always in focus.
- The most recent N tool calls and results are kept verbatim (N tuned to fit the model's context with headroom).
- Older tool results are summarised into compact entries — what the call was, what the result *meant* for the investigation, with the raw output dropped.
- The agent can explicitly request a summarised tool result be re-expanded if it needs to revisit specifics, but doing so counts against the call budget.

For frontier-tier models with large context windows, this machinery is bypassed; the full log fits and management overhead is wasted effort.

**Loop lifecycle.** An investigation moves through explicit states: *planning* (agent commits to a plan, §5.4), *active* (executing tool calls, sequentially or in parallel batches), *concluding* (synthesising the final claims), *complete* (claims rendered, awaiting user disposition), *stuck* (circuit-broken, partial findings shown), *cancelled* (user-halted, partial findings preserved). The UI surfaces the current state at all times. There is no ambiguous "thinking…" state that could mean any of these.

**Iteration is part of the project's posture.** The first version's tool surface will be wrong. The first version's circuit-breaker thresholds will be wrong. The first version's summarisation strategy will be wrong. The first version's state-machine sequences for Story A will be wrong. The project's quality over time correlates with how willing the team is to keep refining each of these in response to actual investigation traces from real users.

### 5.3 The grounded-UI problem

Every agent claim lives next to the thing it's about. The implementation surface for this is non-trivial:

- inline annotations require careful namespace management;
- annotations must survive buffer changes, edits, and re-renders without going stale;
- annotations from a past investigation must clear when a new one starts (unless pinned);
- claims about a non-current frame must navigate cleanly to that frame and show the annotation;
- the "show your work" affordance — drilling into which tool calls produced a claim — is its own UI problem.

Most AI debugging tools skip this entirely and put text in a sidebar. The sidebar pattern is what makes them feel like ChatGPT-with-extra-steps. Getting the grounded UI right is the differentiator and where the UI design budget should go.

### 5.4 The latency budget

A debugger sits in the critical path of the user's flow. If AI features slow down the non-AI experience, the project is dead. Baseline implications:

- AI is opt-in per invocation, never an auto-pause hook;
- the non-AI debugging path is at least as fast as `nvim-dap-ui`, ideally faster;
- when the agent is working, the editor is fully responsive — no blocking, no modal spinner, no input freeze.

The Neovim community will forgive AI features they don't use. They will not forgive a debugger that is slow.

**Making AI thinking time feel productive.** A realistic investigation, especially Stories B and C, will take 10–30 seconds end to end. "Cancel at any time" is necessary but not sufficient — a user staring at a spinner for 20 seconds will dismiss the feature regardless of how good the eventual answer is. The UI must make the wait *legible* and *useful*:

- **Plan first, then execute.** The agent commits to a short plan at the start of the investigation ("walk the stack, find where `req.user` is assigned, check the request headers") and the UI renders that plan with steps that tick off as they complete. The user knows what's happening and how far along it is.
- **Progressive grounding.** Annotations appear in source buffers *as evidence is collected*, before the conclusion is written. The user is already learning something from the investigation while the agent is still reasoning. Often the user spots the answer themselves from the annotations alone and stops waiting.
- **Streaming tool-call log.** The tool-call log is live — DAP queries, LSP queries, and their results appear in real time. This is the "show your work" affordance, doubling as feedback that the agent is actually doing something.
- **Interruptible with partial value.** Cancelling an in-progress investigation does *not* throw away what was collected. The annotations and partial tool-call log remain available; the user can read them, dismiss them, or resume the investigation.

Together these turn a 20-second wait from "loading" into "investigating," which is the same duration but a different psychological experience.

### 5.5 Scope discipline

The temptation to add Python support, custom DAP transports, fancy visualizers, flame graphs, and test-runner integration will be constant. None of these belong in v1. The MVP is Story A done well. Everything else is later, including features that look small.

### 5.6 Infrastructure-integrity failures

Several distinct classes of failure share a common shape: the debugger cannot reliably reflect the program state into the editor, either because the runtime cannot be reached or because the bridge between runtime and source is broken. The agent must recognise all of these as conditions under which confident claims are off the table — not just one specific instance.

**Source-map desync** is the most JS/TS-specific case. Source maps are the load-bearing bridge between TypeScript (and any other compiled-to-JS source) and the runtime the debugger actually steps through. They are also notoriously fragile: bundlers, minifiers, decorators, and aggressive optimisation passes regularly produce maps that point to the wrong line, fail to map heavily-destructured compiled variables back to their source equivalents, or silently desynchronise from the source after edits. If `vscode-js-debug` hands the agent a misleading source position — "the pause is at file X line 47" when it's actually at the structurally-equivalent line 23 — the agent will then build a confidently-phrased, entirely fictitious explanation around the wrong location. This is the exact failure mode §5.1 is designed to prevent, and source maps are its most likely trigger in JS/TS.

**Session-attachment failures** are the broader category, and turn out to be more common than the JS-specific source-map case in practice. The Debug2Fix paper (Garg & Huang, Feb 2026) measured failure modes in their bug-fixing agent and found that **36% of failed investigations were caused by the debug session itself failing to attach** — build errors, the test process exiting before the debugger could attach, missing build tasks, port races, and similar infrastructure problems. This was the largest single failure category in their study, larger than incorrect-fix application. The implication for this project: the agent must treat "I could not establish a working debug session" as a first-class outcome, not a generic error.

Design responses, generalised from §5.6's earlier source-map-only treatment:

- **Verification tools, plural.** The agent has access to tools that sanity-check infrastructure state: source-position verification against the Treesitter parse (the original `verify_source_position`), session-liveness verification (is the adapter actually attached and responsive?), build-state verification (does the source under inspection match a successful build artefact?). Any of these returning a negative signal puts the investigation into a degraded mode.
- **Investigations gate on the signals.** When any infrastructure-integrity check fails at the start of an investigation, the agent does not proceed with code-semantic reasoning. It surfaces the specific failure to the user — *"The debugger reports a pause at `foo.ts:47`, but the source at that line does not match the runtime's view. Source maps may be stale or misconfigured."* — and offers concrete remediation.
- **Degraded mode is well-defined.** With infrastructure problems detected, the agent still offers value where it can: direct variable inspection when the session is live but source mapping is suspect; stack-walking with explicit "source unreliable" annotations; explicit refusal of logical-async reconstruction, framework-aware investigations, and other analyses that depend on trustworthy source positions or stable sessions.
- **Make remediation cheap.** The UI surfaces infrastructure failures as things the user can act on — rebuild the project, restart the dev server, free the port — and offers to re-attach once the user signals readiness. The user is not asked to dig through logs.

The principle: **the agent must be able to recognise when it is being lied to by the runtime, or cannot reach the runtime at all, and refuse to make confident claims on top of bad data.** Source maps are the prominent JS/TS case; build and attach failures are the more frequent general case.

### 5.7 Correct investigation, wrong outcome

A subtle failure mode worth naming explicitly. Even when the agent produces a *correct* analysis — the investigation identifies the right cause, the annotations point at the right lines, the conclusion is true — the user's *next action* may not follow. The user may misread the conclusion, fix the wrong instance, or make a partial fix that solves the symptom without addressing the cause.

This is not hypothetical. Debug2Fix's failure-mode analysis found that 34% of their failed instances were of exactly this shape: *"Wrong Fix Despite Correct Debugging — the debug subagent successfully answered the runtime question, but the main agent applied an incorrect or incomplete fix."* In their case the consumer of the investigation was the main coding agent; in this project the consumer is a human. The failure mode generalises.

Two implications:

- **A good investigation does not guarantee a good outcome.** The project's job is to make investigations grounded, falsifiable, and clear. It cannot make the user's next action correct. This is not a bug in the design; it's a boundary. The design should not over-claim what the investigation surface achieves.
- **The conclusion area's structure matters.** The conclusion area in §3.7 is described as "discrete statements rather than free-form prose" — this is partially defensive against the wrong-outcome failure mode. Discrete claims are harder to misread than narrative summaries. Each claim should be specific enough that acting on it has a clear referent. *"The auth middleware sets `req.user` only inside an `if (token)` branch"* is a specific claim with a clear next action; *"There's an issue with the auth flow"* is narrative mush.

This is a §5 hazard the design responds to with structure, not a problem it can eliminate.

---

## 6. UI primitives

The full vocabulary, before any composition:

1. **The main panel.** Single window with switchable views: variables, stack, breakpoints, watches, REPL, output. Multi-pane available via config but not the default.
2. **Inline value virtual text.** Variable values rendered at reference sites in source buffers. Treesitter-aware, type-coloured, async, namespace-disciplined.
3. **The investigation surface.** Opens on agent invocation. Prompt, tool-call log, conclusion area, lifecycle (active / complete / dismissed / pinned).
4. **Source-level annotations.** Distinct from inline values: these are *claims with provenance*, tied to investigations, individually dismissable, visually distinct from regular virtual text.

Four primitives. Everything else composes from these.

Explicitly out of scope for v1: memory view, disassembly view, register view, flame graph, profiler integration, test integration, custom visualizers per type.

---

## 7. Tool surfaces

### 7.1 Debugger tools (human-facing)

The standard set, executed directly by user keybinds:

- step over / into / out
- continue / pause / restart / terminate
- breakpoint toggle, conditional breakpoint, logpoint, hit-count breakpoint
- watch add / remove / evaluate
- evaluate-expression at current frame
- jump-to-frame
- inspect variable / expand scope
- REPL input

These must work whether AI is on or off. They are the project.

### 7.2 Agent tools (LLM-facing)

A deliberately constrained, mostly read-only surface. Initial set, subject to refinement:

*Atomic orchestration:*
- `attach_and_pause_at(target, breakpoints[])` — establishes a debug session as a single atomic operation: detect the build system, build the project, launch the target, wait for the debug port, attach the adapter, and set the initial breakpoints. Returns one of: success-with-session-id, build-failure, attach-failure, port-failure, or timeout. Exposing the launch/attach sequence as a single tool is a deliberate departure from one-tool-per-step granularity; Debug2Fix found that separate tools for each step *"resulted in frequent failures, race conditions and timeouts."* The atomic design eliminates a category of failure that the LLM cannot reliably recover from in granular form.

*Runtime inspection:*
- `evaluate_at_frame(expression, frame_id)` — DAP evaluate against a specific stack frame
- `get_stack(thread_id, max_depth?)` — fetch frames lazily
- `get_scopes(frame_id)` — list scopes, respecting "expensive" flag
- `get_variables(scope_or_var_ref, range?)` — viewport-aware variable fetch

*Static analysis (LSP / Treesitter):*
- `find_references(symbol, file?)` — LSP-driven reference search
- `find_assignments(symbol, file?)` — assignments specifically, narrower than references
- `get_source_around(file, line, context?)` — fetch source with context for LLM reasoning; output is line-numbered per §5.2
- `get_definition(symbol)` — LSP definition jump as data
- `treesitter_node_at(file, line, col)` — structural context for the LLM, pruned per §5.2

*Infrastructure-integrity verification (see §5.6):*
- `verify_source_position(file, line)` — sanity-check the DAP-reported position against the Treesitter parse; returns a desync signal when the runtime's view of source disagrees with the source itself
- `verify_session_live(session_id)` — confirm the adapter is attached and responsive before proceeding with an investigation
- `verify_build_freshness(file)` — check that the source under inspection matches a recent successful build artefact, surfacing stale-build risk before the agent reasons about behaviour

Side-effecting operations the agent may *propose* but not directly execute:

- set breakpoint (proposal → user confirms)
- set logpoint (proposal → user confirms)
- modify watch (proposal → user confirms)
- run-to-cursor (proposal → user confirms)

The line between "agent runs" and "user confirms" is the line between debugger-forward and AI-forward. It is firm.

---

## 8. Open questions, deferred

Decisions intentionally not made in this document:

- **Name.** Better made with code in hand. Shape: descriptive over evocative, debugger-foregrounded, no "AI" / "smart" / "intelligent" / "copilot" / "assist" in the name.
- **Concrete keybind map.** The principle is set (§3.3); the specific bindings are an implementation decision.
- **Configuration format.** Out of scope.
- **Default cloud LLM provider.** The decision is "support local from day one and at least one cloud option"; which cloud option is deferred.
- **Multi-session UI specifics.** The architectural concerns from the source-document review (broadcast vs. per-session breakpoints, session-scoped sign groups) are real but not v0.1 blockers. Deferred to when multi-session is on the roadmap.
- **Same model vs. mixed models for orchestration and investigation.** Debug2Fix uses the same LLM for the main agent and the debug subagent across all their experiments, and explicitly flags in their limitations that mixed configurations (stronger model for orchestration, smaller fine-tuned model for the investigation subagent, or vice versa) might be preferable. The same question applies here: should the model that *plans* an investigation be the same as the model that *executes* the tool-use loop? The current design assumes one model per investigation; a v1.1 refinement could split these. Deferred until there are real investigation traces to reason against.

---

## 9. Decision log

For reference:

| # | Decision | Rationale ref |
|---|----------|---------------|
| 1 | Build on top of `nvim-dap`; do not rewrite the client | §1.1 |
| 2 | Target JS/TS first | §2.2 |
| 3 | Debugger-forward positioning, AI as assistant | §2.3 |
| 4 | Base debugger must be excellent without AI | §3.1 |
| 5 | AI never initiates; always user-invoked | §3.2 |
| 6 | Best keybinds go to debugger operations | §3.3 |
| 7 | Single switchable panel as default UI | §3.4 |
| 8 | Virtual text as first-class primitive | §3.5 |
| 9 | Lazy and viewport-aware fetching throughout | §3.6 |
| 10 | Investigation surface is the AI's home | §3.7 |
| 11 | Sharp separation between debugger tools and agent tools | §3.8 |
| 12 | Local-model support from day one | §3.9 |
| 13 | Conservative defaults; AI off or restricted by default | §3.10 |
| 14 | No silent failure for AI features | §3.11 |
| 15 | Three demo stories define v0.1, v1.0, v2.0 | §4 |
| 16 | Four UI primitives; everything else composes | §6 |
| 17 | Agent tool surface is constrained and mostly read-only | §7.2 |

### 9.1 v0.2 amendments

| # | Amendment | Trigger | Section |
|---|-----------|---------|---------|
| A1 | Model-class tiers and graceful degradation made explicit | Local 7B-class models cannot reliably execute Story B/C | §3.9 |
| A2 | Annotation rendering is focused (one claim at a time), not blanket | Five simultaneous virtual-text blocks destroy source readability | §3.7 |
| A3 | Latency budget expanded with productive-thinking-time design (plan, progressive grounding, streaming log, interruption-with-partial-value) | "Cancel at any time" alone is not sufficient UX for 10–30s investigations | §5.4 |
| A4 | New section on source-map integrity as a distinct failure mode | Source-map desync is the most likely trigger of confidently-wrong agent output in JS/TS; needs explicit detection and degraded mode | §5.6, §7.2 |

### 9.2 v0.3 amendments

| # | Amendment | Trigger | Section |
|---|-----------|---------|---------|
| A5 | Structured-output enforcement (GBNF / JSON-schema constraints) made a precondition for local-model support | 7B/8B models routinely break tool-call format without grammar constraints | §3.9 |
| A6 | Context-window management strategy for local-model tier (rolling summarisation, system prompt and recent results in focus) | Local models running at 4k–8k context cannot absorb a full multi-hop investigation log | §3.9, §5.2 |
| A7 | Circuit breakers in the agent loop (consecutive-failure cap, total-call cap, repeat-call detection) | LLMs retry failing calls; a stuck investigation is otherwise indistinguishable from a slow one | §5.2 |
| A8 | Tool-output budgets, tier-aware | Verbose tool output can self-defeat at local-tier context sizes | §5.2 |
| A9 | Explicit investigation lifecycle states (planning / active / concluding / complete / stuck / cancelled) | "Thinking…" is ambiguous; the UI must surface which state the loop is actually in | §5.2 |

### 9.3 v0.4 amendments

| # | Amendment | Trigger | Section |
|---|-----------|---------|---------|
| A10 | Orchestration paradigm split: state machine for Story A, bounded ReAct for Story B, hybrid for Story C — keyed on investigation type, not just model tier | Open-ended ReAct is fragile at local-tier scale; Story A has a predictable shape that doesn't benefit from LLM autonomy | §5.2 |
| A11 | Parallel tool execution required where tools are independent across subsystems | Sequential tool calls compound latency; the budget assumes parallel issue where possible | §5.2 |
| A12 | Intermediary code representation (line-numbered source, pruned AST) made the responsibility of the tool layer, not the LLM | Raw Treesitter ASTs in context destroy small-model performance; line numbers are also load-bearing for §3.7's source annotations | §5.2 |

### 9.4 v0.5 amendments

| # | Amendment | Trigger | Section |
|---|-----------|---------|---------|
| A13 | §3.8 strengthened with empirical support from Debug2Fix's ablation (raw tools → flat or degraded performance; subagent → >20% gains) | The two-tool-surface split was theoretical; Debug2Fix supplies the measurement | §3.8 |
| A14 | §5.6 generalised from "source-map integrity" to "infrastructure-integrity failures" covering build, attach, port, and source-map failures | Debug2Fix's failure-mode analysis showed 36% of failed investigations stemmed from session-attachment failures, larger than any source-map-specific category | §5.6 |
| A15 | New §5.7 acknowledging the "correct investigation, wrong outcome" failure mode and the design's structural (not eliminative) response | Debug2Fix measured 34% of failures as correct-investigation-followed-by-wrong-fix; the design should not over-claim what the investigation surface achieves | §5.7 |
| A16 | Atomic `attach_and_pause_at` primitive added to §7.2 | Debug2Fix's experience: separate tools for launch/build/attach/breakpoint produced race conditions and timeouts; atomic design eliminates the category | §7.2 |
| A17 | Additional verification tools added (`verify_session_live`, `verify_build_freshness`) alongside the existing `verify_source_position` | The broader infrastructure-integrity category needs broader detection | §7.2 |
| A18 | New open question: same vs. mixed models for orchestration and investigation | Flagged in Debug2Fix's limitations; applies equally here | §8 |

### 9.5 Prior art referenced

- **Levin, K. H., van Kempen, N., Berger, E. D., & Freund, S. N. (2025).** *ChatDBG: Augmenting Debugging with Large Language Models.* Proceedings of the ACM on Software Engineering, 2 (FSE). arXiv:2403.16354. — The closest existing system to the user-invoked, conversational, debugger-pause-anchored model this project adopts. Operates at the language-debugger layer (Pdb, LLDB, GDB) rather than DAP. Validates §3.2 (AI never initiates) and the broad shape of §3.7 (the investigation surface). Does not address source-grounded inline annotations, the investigation-surface lifecycle, or Neovim-specific UI primitives.

- **Garg, S., & Huang, Y. (2026).** *Debug2Fix: Supercharging Coding Agents with Interactive Debugging Capabilities.* Microsoft. arXiv:2602.18571. — Strongest empirical validation of the design's architectural choices. The subagent pattern, the case against exposing raw debug tools, the atomic session-start, and the failure-mode taxonomy all directly inform v0.5. Their setting (autonomous coding agent) differs from this project's (human-driven debugger with AI assist), but the architectural lessons transfer.

---

*End of document.*
