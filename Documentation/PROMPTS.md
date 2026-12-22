# Shepherd • Starter prompts for separate coding chats

[Spec](SPEC.md) · [Roadmap](ROADMAP.md) · [Status](STATUS.md)

**Start with [Phase 02](#phase-02).** Phase 01 is verified and its original block is retained for reference.

Copy one block into a new chat opened in the Financial Tracker checkout. No previous conversation is required. Reuse that block to resume unfinished work. These prompts request implementation. Only start a phase when you want that work performed.

## Phase 01

### Local model selection

```text
Implement Shepherd Finance phase 01 only — Local model selection. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 01 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Make Ask Shepherd usable with either installed Qwen without changing source.

Inspect QwenClient, SQLAnalystService, CategorizerService, AnalystChatView and AnalystTests. Introduce an injectable provider and discover installed local Ollama models. Add manual selection, a persisted default, per-turn model identity and actionable offline or missing-model states. Route SQL generation, repair and prose through the same selected model. Preserve the existing classifier default unless explicitly configured.

Acceptance — Use fake discovery and two fake models to prove selection, retry, persistence, no cloud fallback and no model swapping. Verify empty results, plain English, View data and View SQL still work. Smoke-test available local models with fictional data when possible.

Leave streaming, chat storage and embedded runtimes for later. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 02

### Runtime controls and diagnostics

```text
Implement Shepherd Finance phase 02 only — Runtime controls and diagnostics. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 02 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (01). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Let the user control resource usage and stop a slow answer.

Extend LocalModelProvider and QwenClient, SQLAnalystService and AnalystSession in AnalystChatView. Keep the saved analyst.selectedModel preference, per-turn tag, loopback checks and independent classifier default. Start with a cancellable request and visible progress for SQL generation, repair and summary. Distinguish discovery, loading when observable, first response and completion. Preserve timeout, offline, interruption and memory errors. The current non-streaming generation timeout is 180 seconds.

Add Fast, Balanced and Deep Analysis modes, per-model settings, capability checks, configurable context, timeout, idle unload, memory warnings and editable voice preferences. Stream safe progress and final text where supported. Buffer structured JSON until valid. Show model status, usage, latency, throughput and unavailable metrics honestly. Propagate cancellation through inference and prevent late UI changes.

Acceptance — Test unsupported features, broken streams, cancellation during each model call, timeout, idle unload and memory pressure with fakes. Compare two modes on the same selected model. Ensure ledger access works while Ollama is offline. Reproduce both 27B outcomes with fakes — insufficient memory and a loaded model that stalls. Stop must restore the composer, preserve the selected tag and draft, and prevent a delayed reply from overwriting a new turn. Use 9B as the live synthetic baseline if available. A 27B retry is optional. Record failure or unavailable metrics without silently falling back.

Do not grant broader access based on mode, download models or change providers silently. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 03

### Bounded read-only queries

```text
Implement Shepherd Finance phase 03 only — Bounded read-only queries. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 03 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (01). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Protect financial data before adding chat storage and autonomous reads.

Audit DatabaseManager.executeReadOnly and SQLAnalystService. Enforce database-level read-only access to approved financial projections, time and work limits, row and byte caps during execution, safe diagnostics and interruption. Preserve a single controlled retry. Keep result disclosure limits distinct from model context limits.

Acceptance — Test allowed aggregates, truncated large results, long-running reads, cancellation, mutation and multiple-statement rejection, forbidden tables and columns, nested access and null versus zero. A synthetic private table must remain inaccessible. Check the existing analyst regression suite.

Do not add general SQL writes or widen the accessible schema for convenience. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 04

### Saved conversations and follow-ups

```text
Implement Shepherd Finance phase 04 only — Saved conversations and follow-ups. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 04 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (02, 03). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Resume a conversation and ask a meaningful follow-up.

Extend AnalystSession and AnalystChatView with a thread sidebar, ordered turns, new, rename, search, delete, retry and encrypted persistence. Resolve follow-up dates, filters and references using bounded context and explicit clarification. Retain evidence per turn and distinguish stale data. Keep the center thread usable at narrow widths.

Acceptance — Run the November groceries, October follow-up and comparison sequence in the spec. Test an ambiguous purchase, relaunch, context trimming, deleted threads, cancellation and no cross-thread leakage. Upgrade an older synthetic encrypted database.

Do not add automatic cross-chat memory or assume current SQL implements verified financial metrics. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 05

### Import integrity and reconciliation

```text
Implement Shepherd Finance phase 05 only — Import integrity and reconciliation. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 05 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (03). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Make one month of imported data auditable before calculating metrics.

Extend existing CSV, Inbox, pending, Gmail and brokerage workflows without rewriting them. Add provenance, staged counts and conflict review, stable repeat-import handling, dated balance observations, transfer and card-payment candidates and automatic statement difference calculation. Keep approval, rejection and correction reversible and atomic. Preserve prior flags and portfolio history.

Acceptance — Test overlapping files, two identical legitimate purchases, delayed and ambiguous pending matches, one-sided and cross-month transfers, refunds, debt signs, missing periods, investment valuation changes, rollback and reimport. Verify a known opening plus posted movements reconciles exactly and a discrepancy stays visible.

Do not introduce a bank connection, broad Gmail scan or automatic balancing entries. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 06

### Shared financial calculations

```text
Implement Shepherd Finance phase 06 only — Shared financial calculations. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 06 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (05). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Give every surface the same authoritative numbers.

Implement pure Swift financial services using the spec’s scope, units, Decimal, date and evidence rules. Cover recorded and historical net worth, posted movement, income, gross and net expenses, category totals, surplus, savings rate and emergency runway. Preserve existing portfolio, pending and posted distinctions. Document policy choices and expose gaps.

Acceptance — Turn every numeric reference fixture in SPEC section 2 into automated assertions. Add zero income, missing coverage, stale data, inactive accounts, card overpayment, negative savings, mixed currencies, refund-only periods, leap day and daylight-saving cases.

Keep SwiftUI, prompting and forecast assumptions out of the calculation layer. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 07

### Dashboard and date ranges

```text
Implement Shepherd Finance phase 07 only — Dashboard and date ranges. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 07 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (06). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — See what changed and inspect the transactions behind it.

Replace direct DashboardView reductions with shared metrics. Add monthly income versus expenses, category breakdown, historical net worth, savings rate, emergency runway, transfers and pending breakdowns, balance exceptions, date presets, custom ranges and account filters. Preserve manual balance changes, Pending and portfolio navigation. Show coverage and accessible drill-downs.

Acceptance — Use the reference month to verify every displayed total against underlying rows. Switch filters, inspect sparse history, missing balances, partial months and pending items. Check keyboard access, narrow layouts and empty states.

Do not synthesize history or duplicate metric formulas in views. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 08

### Verified financial tools and review consent

```text
Implement Shepherd Finance phase 08 only — Verified financial tools and review consent. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 08 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (04, 06, 07). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Make chat numbers match the dashboard and control access to deeper analysis.

Build typed tools for overview, balances, transaction search, spending comparisons, runway and portfolio metrics. Route known metrics through shared Swift services. Keep restricted SQL for authorized custom reads. Include units, freshness and evidence. Provide a lightweight overview and enforce the one-investigation full review gate across tools and SQL. Validate numbers before display.

Acceptance — Compare the same scope on dashboard and in chat. Test false model numbers, stale evidence, partial results, refusals, changed scope, expiry and cancellation. Verify an ordinary question can retrieve targeted evidence and a broad review cannot proceed without approval.

Keep this phase to bounded single tasks. No background review, persistent grants or autonomous loops. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 09

### Approved memory and change proposals

```text
Implement Shepherd Finance phase 09 only — Approved memory and change proposals. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 09 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (08). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Personalize answers while retaining control over every change.

Add an encrypted memory manager with proposed, accepted, edited, expired and removed facts. Implement a reusable typed change proposal flow with preview, explicit Apply, revision checks, audit and safe undo. Connect merchant categories and transfer flags first. Recompute affected views and invalidate stale summaries.

Acceptance — Test approval, rejection, double application, stale previews, rollback, deleted memories, conflicting preferences and source deletion. Confirm a merchant string, chat text or model output cannot authorize a write. Test recovery after relaunch.

No direct model writes, payments, trading, automatic training or inferred permanent facts. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 10

### Multi-step investigations

```text
Implement Shepherd Finance phase 10 only — Multi-step investigations. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 10 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (08, 09). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Explain a change across several queries with visible evidence.

Build the bounded coordinator, typed tool selection, step progress, repeat detection, clarification, scoped approvals, budget control, stop and continue. Add the expandable evidence panel for data, source transactions, calculations, SQL and assumptions. Keep answers concise and preserve useful partial findings.

Acceptance — Use a fictional spending spike to compare months, find category and merchant contributions and isolate a one-off. Test denied reviews, indirect scope expansion, malformed arguments, duplicate calls, stale inputs, timeout, cancellation and continuation without duplicate side effects.

Do not expose hidden reasoning or permit the model to bypass the executor. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 10B

### Conversational answers

```text
Implement Shepherd Finance phase 10B only — Conversational answers. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 10B in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (10). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Talk with Shepherd like a chatbot while every number stays verified.

Make the selected model write every reply in its own words from the evidence the tools return. When the router recognizes a question, it still chooses the tool; it no longer writes the reply. Give the model a tool-calling loop that runs through the phase 10 executor, so one turn can read several tools within the existing read budget, repeat checks and approvals. Answer open questions such as “How am I doing?” or “Anything I should look at?” from the overview plus a few targeted reads. Carry the conversation: “why?”, “what about groceries?”, “is that normal?”, “no, I meant last year” and references to earlier answers resolve against prior turns and their evidence. Answer greetings, thanks and questions about Shepherd itself without reading the ledger. Ask a natural clarifying question instead of refusing, and say plainly when the ledger can’t answer. Point out data problems, such as pay filed as spending, in plain words. Check every amount, percentage, count and date in the reply against the turn’s evidence. Allow formatting differences. Derived figures, such as a difference or a percentage change, are allowed only when Swift calculated them. If the check fails, regenerate once with the specific problem. If it fails again, show the verified template answer and a short note that Shepherd’s own wording was replaced. Stream the wording only if numbers stay hidden until they pass the check; otherwise show the reply once it has passed. Follow the spec’s tone rules and approved voice memories. Keep replies short by default. Keep the template answers as the fallback and as an optional Brief answers setting.

Acceptance — Script a fictional conversation of at least eight turns that includes a greeting, an open question, a “why?” follow-up, a reference to an earlier month, a correction, a question that needs no data and one the ledger can’t answer. Test invented, rounded and misattributed numbers, derived figures, numbers in a merchant name, instructions inside merchant names, the regenerate-then-fallback path, cancellation during the tool loop and the read budget. “What month had the highest spending this year?” gets a conversational answer with the same figures as the monthly tool. Run the opt-in live 9B check and record the response time per turn. All existing tests still pass.

The model never calculates or invents a figure, never bypasses the executor or approvals and never commits a change. No hosted models, persistent grants or visible private reasoning. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 11

### Interactive charts and reports

```text
Implement Shepherd Finance phase 11 only — Interactive charts and reports. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 11 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (10B). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Turn verified findings into useful visuals and portable reports.

Extend the analysis panel with typed chart and table specifications, validated field bindings, drill-down, accessible alternatives and saved encrypted interactive reports. Add user-triggered PDF, Excel workbook, CSV and Markdown export with content previews, source dates and warnings.

Acceptance — Generate the same report in every format using fictional data. Verify totals, dates, numeric cells, Unicode, escaping, spreadsheet formula safety, PDF pagination, invalid chart fields, saved snapshots and canceled exports.

No arbitrary model code, silent file writes, uploads or fabricated chart points. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 12

### Goals and scenario planning

```text
Implement Shepherd Finance phase 12 only — Goals and scenario planning. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 12 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (09, 11). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Let the user explore a goal and understand uncertainty.

Implement approved goals, progress, editable contributions, inflation and returns, scenario comparisons and seeded Monte Carlo projections. Make goal and scenario tools available to Shepherd. Include assumptions, horizon, trial count, percentile bands and a clear success definition. Keep the UI responsive and support cancellation.

Acceptance — Test a savings goal, retirement-date change, deterministic zero-volatility case, seed reproducibility, invalid inputs, real versus nominal displays and goal edits. Confirm simulations never change recorded balances.

Do not present forecasts as promises or infer missing material assumptions silently. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 12B

### Growth odds from market history

```text
Implement Shepherd Finance phase 12B only — Growth odds from market history. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 12B in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (12). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — See the odds of your investments growing by an amount, based on market history.

Add a Growth odds view for the investments in one account or all of them. The user picks an amount to grow by (or a target value), a date and optional monthly contributions. Contributions are shown separately and never counted as growth. Estimate from the current holdings and the cached daily adjusted prices, so return and volatility don’t have to be typed. Show where every estimate came from, its date range and coverage, and let the user override it. Phase 12 goals can use these estimates when the user chooses to. Their saved assumptions never change on their own.

Use a seeded block bootstrap of real monthly returns as the default. Draw the same months for every asset, so holdings that fall together still do. Offer the existing Monte Carlo as a second method and show when the two disagree. Add stress tests for a 2008-style fall, a 1970s-style inflation and a lost decade. Label them as damage estimates without odds.

Ten years of prices is too short to trust alone. Map holdings to broad asset classes with long-run return histories, use a holding’s own prices for how it moves, and pull its average return toward its asset class. Show the odds as a range that reflects short history as well as the trials. Report the share of the portfolio with no usable history, and refuse a result when too much is missing. Never fill a gap with a guess.

Bundle dated, versioned public data for long-run asset class returns and US inflation. Record the source, license and retrieval date. Confirm that the license allows redistribution before adding any data. If no suitable source does, let the user import a file and say what is missing.

Compare the current mix with a more conservative one, a more aggressive one and the saved target mix. For each, show the odds, the range, a poor outcome, the worst fall and the chance of ending with less than was put in. Show which compared mix reaches the user’s chosen odds with the smallest falls, or say that none does. Present this as a comparison and never as an instruction to buy, sell or switch.

Add a typed growth tool for chat and reports that uses the app’s own wording, as Phase 12 projections do. Run off the main thread and support Stop.

Acceptance — With fictional holdings and price histories, test a growth target with and without contributions, seed reproducibility, a constant-return history against a hand calculation, assets that fall together, short and missing histories, cash, unsupported and mixed-currency holdings, stale prices, invalid inputs, overrides, real versus nominal amounts, stress tests, mixes totaling 100%, “no mix reaches these odds” and cancellation. Test the method on past data it hasn’t seen and report how often outcomes fell inside its ranges, including where it does badly. Confirm that no run changes holdings, balances or saved goals, and that a projection sends no network request.

No personalized advice, trade instructions, automatic rebalancing or trading. No promises, and no odds without their data range and coverage. Do not add a live provider or change the existing refresh previews. Only public ticker symbols may leave the app, and only through the existing refresh. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 13

### Transaction intelligence and reviews

```text
Implement Shepherd Finance phase 13 only — Transaction intelligence and reviews. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 13 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (10, 12). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Flag useful changes without causing background surprises.

Finish recurring bill, subscription, unusual spend, duplicate, income pattern, expected payment, merchant and category detectors using existing transfer candidates. Add post-import, weekly and monthly local reviews with controls, deduplication, snooze and dismissal. Use approved goals and existing proposal flows.

Acceptance — Simulate repeat imports, incomplete periods, missed schedules, a locked Mac, model failure and false positives. Confirm no unapproved edits, lock-screen amounts, duplicate notifications, expanded reviews or extra Gmail polling.

No dependence on internet research or a running model for successful imports. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 14

### Optional public research

```text
Implement Shepherd Finance phase 14 only — Optional public research. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 14 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (10B). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Support sourced public context without exposing financial records.

Add a central network policy for assistant tools. Reuse the portfolio market client and attribution. Preserve existing preview and refresh choices, permit approved public market identifiers within scope, and require an exact public-only preview and fresh approval for broader research. Show linked citations, dates and separate external claims from ledger facts.

Acceptance — Use mock transport to inspect every outgoing field. Test offline, refusal, changed queries, redirects, stale data, malicious content and citation failures. Prove no private record, user chat, balances or identifiers of accounts leave the app.

Do not turn on a new live provider, send real queries, or change Gmail permissions during testing. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 15

### Evaluation and private feedback

```text
Implement Shepherd Finance phase 15 only — Evaluation and private feedback. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 15 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (10B). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Find measurable weaknesses before investing in a custom model.

Build a versioned synthetic benchmark runner and diagnostics comparison view. Include model and mode, exact financial outcomes, task success, permission failures, unsupported claims, latency and memory. Add optional local corrections with separate review, deletion, export and training permissions. Keep held-out cases isolated. Use the ShepherdAI model candidates in ROADMAP.md. Prioritize Qwen 3.5 9B, Qwen 3.5 4B and Gemma 4 12B where available. Record checkpoint, quantization, context, hardware, cold and warm timings, load success and answer completion separately. Report timeouts alongside task accuracy. Include clarification, tool selection and the reference financial fixtures.

Acceptance — Repeat a deterministic mock benchmark, test refusal and deletion, compare available installed models on identical synthetic cases and document measured gaps. Ensure private data cannot enter the suite by default. Record unavailable hardware honestly.

No training, uploads or automatic collection. Extend the suite as optional tools ship. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 16

### Broader statement support

```text
Implement Shepherd Finance phase 16 only — Broader statement support. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 16 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (05, 09). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Make a new institution manageable without a bespoke parser each time.

Extend the custom importer with versioned reusable local mapping templates, format detection, optional local suggestions, sign and date previews and safe rejection. Support OFX and QFX fixtures and a reviewed statement PDF extraction path in separate testable increments. Retain provenance and import reconciliation.

Acceptance — Test unfamiliar headers, localized numbers, ambiguous dates, multiple accounts, corrupted files, unsupported scans, repeated imports and template reuse. Verify saved or shared mapping rules contain no statement values. Re-run existing parser and rollback tests.

No live bank integrations, automatic posting of ambiguous records or template publication. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 17

### Integrated local runtime

```text
Implement Shepherd Finance phase 17 only — Integrated local runtime. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 17 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (02, 15). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Run on a clean Mac without requiring a separate Ollama install.

Evaluate a compatible embedded provider with the existing provider tests. Implement one validated runtime, model catalog, explicit download, integrity verification, interrupted download recovery, storage management, capability fallback and removal. Keep manual local selection and Ollama support. Explain licensing and hardware limits. Use Phase 15 evidence to choose the first checkpoint. Test its chat template, tool calls, structured output and quantization against the same cases as Ollama. Check adapter or merged-weight deployment before committing to a training format.

Acceptance — Use local fixtures for download and integrity failures. Verify offline launch, no automatic cloud fallback, cancellation, low-memory behaviour, model removal and the same synthetic tasks with the embedded provider on available Macs. Record any untested device tiers.

Do not bundle or redistribute weights without verified rights. No phone runtime. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 18

### Dedicated Shepherd model

```text
Implement Shepherd Finance phase 18 only — Dedicated Shepherd model. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 18 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (15). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Produce a measured, reversible specialization experiment.

Review benchmark failures and select a concrete target. Verify base model and dataset rights, runtime compatibility and hardware budget. Prepare a synthetic-first dataset, isolated held-out split, baseline and reproducible fine-tuning experiment. Compare accuracy, tool use, privacy, resource use and regressions. Record a model card and rollback path. Start with a text-only QLoRA pilot on Qwen 3.5 4B if supported. Measure peak training memory on a short run before scaling. Compare the deployed result against its untuned parent on held-out cases. Advance to 9B only if the pilot and hardware budget justify it. Keep Gemma 4 12B as a challenger and 27B as an optional reference on suitable hardware.

Acceptance — Demonstrate split integrity and a baseline comparison. Use only approved local resources and synthetic data by default. If weights, resources or consent are missing, deliver the reproducible preparation and evaluation work and mark training pending. Promote only on measured benefit and passing safety gates.

No paid compute, personal training data, publication or automatic replacement of the user's model. This is independent of the first Mac release. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 19

### Mac distribution readiness

```text
Implement Shepherd Finance phase 19 only — Mac distribution readiness. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 19 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (13, 14, 15, 16, 17). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Prepare an independently installable Mac release candidate.

Review onboarding, import limitations, minimum requirements, diagnostics, third-party licensing, attribution, support, data deletion, upgrades and recovery. Exercise existing release and secret-check scripts after inspecting them. Document signing and notarization readiness and an explicit go or no-go checklist.

Acceptance — Verify clean installation and upgrade with synthetic data, missing model and offline operation, key recovery, migration rollback, artifact contents and signature where authorized. Record unresolved manual checks and unsupported machines.

No publication, external submission, pricing decision, Patreon setup or changes to identity without explicit direction. A custom model is optional. Keep mobile and paired-Mac development deferred.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```

## Phase 20

### Future paired Mac and mobile prototype

```text
Implement Shepherd Finance phase 20 only — Future paired Mac and mobile prototype. Work in this repository and deliver working code, tests and documentation.

Read Documentation/STATUS.md, Documentation/SPEC.md, phase 20 in Documentation/ROADMAP.md and the relevant README sections. Inspect git status and live code first. Check prerequisites (19 + explicit mobile kickoff). If a dependency is incomplete, identify the precise gap and do only independent in-scope work. Resume partial work and preserve unrelated changes. Keep the current Mac app, storage identity and prior workflows intact.

Goal — Explore the preferred paired-Mac experience once the Mac is useful on its own.

Start with a threat model and a small separately scoped prototype. Demonstrate an offline phone snapshot, choice of local processing or paired Mac, a preview of transmitted data and one authenticated, revocable, read-only request with synthetic fixtures. Keep sync separate. Compare later on-device and full mobile management options.

Acceptance — Test refusal, unpaired access, revocation, replay, locked or unreachable Mac, stale snapshot and loss of connectivity. Show that Mac review permissions cannot transfer silently. Document the remaining iPhone, iPad and opt-in sync decisions.

Deferred until explicitly prioritized. Do not expose Ollama, open a public listener, enable cloud sync or use live records.

Use fictional fixtures, temporary databases and offline tests. Protect secrets and user data. Follow the spec’s completion standard. Run focused tests and swift test --build-system native, and build the Mac app for UI or target changes. Fix regressions you introduce. Update Documentation/STATUS.md with evidence, decisions, gaps and the next eligible prompt. Report the files changed, verification results, untested items and a short manual check. Stop at this phase.
```
