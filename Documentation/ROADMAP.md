# Shepherd • Mac delivery plan

[Product and engineering spec](SPEC.md) · [Copyable chat prompts](PROMPTS.md) · [Progress and handoffs](STATUS.md)

**Phases 01–12B verified · Next up [Phase 13 — Transaction intelligence and reviews](PROMPTS.md#phase-13).** Checkpoint C is complete. See [STATUS](STATUS.md) for evidence.

Phase 10B was added after phase 10. Answers were correct but read like lookups: the model was mostly skipped and replies came from fixed sentences. 10B makes the model write every reply while Swift keeps every number verified. Later phases build on how answers work, so it comes before phase 11.

Phase 12B was added after phase 12. Goals ask you to type in returns, volatility and inflation. 12B estimates them from your holdings and market history, and compares calmer and riskier mixes.

Open a new coding chat in this repository and paste its block. Each prompt assumes access to the same checkout. Finish or record partial work before changing chats. If a phase needs a second session, paste the same prompt again. The status file carries the context.

## Release checkpoints

| Checkpoint | What you can do | Decision before proceeding |
|---|---|---|
| A · 01–04 | Pick a local model, stop an answer and follow up in a saved thread. | Confirm the model and conversation stay under user control. Numbers still depend on the existing ledger logic. |
| B · 05–08 | Import a month, reconcile it, read the dashboard and ask for the same figures. | **First daily-use milestone.** The ledger, dashboard and chat must agree on the reference fixtures. Fix discrepancies before adding autonomy. |
| C · 09–10B | Approve a memory or proposed edit, investigate a change over multiple steps and hold a real conversation about your money. | Require evidence for amounts and zero unauthorized operations. This completes the core Mac harness. |
| D · 11–15 | Create reports, explore goals, receive reviews and measure model quality. | Keep optional research switchable. Review benchmark failures before spending resources on tuning. |
| E · 16–19 | Broaden imports and prepare independent installation. Run a separate model experiment if ready. | Verify recovery, provider licensing and test coverage before deciding whether to distribute. |
| Future · 20 | Demonstrate a private paired-Mac request. | Explicitly reopen mobile work first. No phone work is required for the Mac milestones. |

## Phase index

Numbers indicate recommended order. Dependencies indicate which phases must be complete to start independently. Phase 05 can move earlier if the ledger is the bottleneck. Phase 15 can follow 10B immediately to inform model choice. Do not run overlapping database migrations in separate chats at the same time.

| Phase | Outcome | Depends on | New chat |
|---|---|---|---|
| [01](ROADMAP.md#phase-01) **Local model selection · Verified** | Choose an installed local model and keep that choice for the whole turn. | — | [Evidence](STATUS.md#session-history) |
| [02](ROADMAP.md#phase-02) **Runtime controls and diagnostics · Next** | Let the user control resource usage and stop a slow answer. | 01 | [Prompt 02](PROMPTS.md#phase-02) |
| [03](ROADMAP.md#phase-03) Bounded read-only queries | Protect financial data before adding chat storage and autonomous reads. | 01 | [Prompt 03](PROMPTS.md#phase-03) |
| [04](ROADMAP.md#phase-04) Saved conversations and follow-ups | Resume a conversation and ask a meaningful follow-up. | 02, 03 | [Prompt 04](PROMPTS.md#phase-04) |
| [05](ROADMAP.md#phase-05) Import integrity and reconciliation | Make one month of imported data auditable before calculating metrics. | 03 | [Prompt 05](PROMPTS.md#phase-05) |
| [06](ROADMAP.md#phase-06) Shared financial calculations | Give every surface the same authoritative numbers. | 05 | [Prompt 06](PROMPTS.md#phase-06) |
| [07](ROADMAP.md#phase-07) Dashboard and date ranges | See what changed and inspect the transactions behind it. | 06 | [Prompt 07](PROMPTS.md#phase-07) |
| [08](ROADMAP.md#phase-08) Verified financial tools and review consent | Make chat numbers match the dashboard and control access to deeper analysis. | 04, 06, 07 | [Prompt 08](PROMPTS.md#phase-08) |
| [09](ROADMAP.md#phase-09) Approved memory and change proposals | Personalize answers while retaining control over every change. | 08 | [Prompt 09](PROMPTS.md#phase-09) |
| [10](ROADMAP.md#phase-10) Multi-step investigations | Explain a change across several queries with visible evidence. | 08, 09 | [Prompt 10](PROMPTS.md#phase-10) |
| [10B](ROADMAP.md#phase-10b) Conversational answers | Talk with Shepherd like a chatbot while every number stays verified. | 10 | [Prompt 10B](PROMPTS.md#phase-10b) |
| [11](ROADMAP.md#phase-11) Interactive charts and reports | Turn verified findings into useful visuals and portable reports. | 10B | [Prompt 11](PROMPTS.md#phase-11) |
| [12](ROADMAP.md#phase-12) **Goals and scenario planning · Verified** | Let the user explore a goal and understand uncertainty. | 09, 11 | [Evidence](STATUS.md#session-history) |
| [12B](ROADMAP.md#phase-12b) Growth odds from market history | See the odds of your investments growing by an amount, based on market history. | 12 | [Prompt 12B](PROMPTS.md#phase-12b) |
| [13](ROADMAP.md#phase-13) Transaction intelligence and reviews | Flag useful changes without causing background surprises. | 10, 12 | [Prompt 13](PROMPTS.md#phase-13) |
| [14](ROADMAP.md#phase-14) Optional public research | Support sourced public context without exposing financial records. | 10B | [Prompt 14](PROMPTS.md#phase-14) |
| [15](ROADMAP.md#phase-15) Evaluation and private feedback | Find measurable weaknesses before investing in a custom model. | 10B | [Prompt 15](PROMPTS.md#phase-15) |
| [16](ROADMAP.md#phase-16) Broader statement support | Make a new institution manageable without a bespoke parser each time. | 05, 09 | [Prompt 16](PROMPTS.md#phase-16) |
| [17](ROADMAP.md#phase-17) Integrated local runtime | Run on a clean Mac without requiring a separate Ollama install. | 02, 15 | [Prompt 17](PROMPTS.md#phase-17) |
| [18](ROADMAP.md#phase-18) Dedicated Shepherd model | Produce a measured, reversible specialization experiment. | 15 | [Prompt 18](PROMPTS.md#phase-18) |
| [19](ROADMAP.md#phase-19) Mac distribution readiness | Prepare an independently installable Mac release candidate. | 13, 14, 15, 16, 17 | [Prompt 19](PROMPTS.md#phase-19) |
| [20](ROADMAP.md#phase-20) Future paired Mac and mobile prototype | Explore the preferred paired-Mac experience once the Mac is useful on its own. | 19 + explicit mobile kickoff | [Prompt 20](PROMPTS.md#phase-20) |

## ShepherdAI model candidates

Use the same fictional cases to compare untuned models first. These are candidates from the research discussion, not required downloads or guaranteed hardware fits. Recheck checkpoint availability, licensing, training support and runtime compatibility before committing to a model.

| Tier | First candidate | Comparison or role |
|---|---|---|
| Nano · 1–2B | Qwen 3.5 2B | Qwen 3 1.7B. Defer mobile work to Phase 20. |
| Mini · 3–4B | Qwen 3.5 4B | Ministral 3 3B. First low-cost training experiment. |
| Core · 8–9B | Qwen 3.5 9B | Ministral 3 8B. Current Mac baseline and flagship candidate. |
| Advanced · 12–14B | Gemma 4 12B | Ministral 3 14B. Test whether the extra capacity helps on 24 GB. |
| Expert · 20B | GPT-OSS 20B | Optional experiment if its format and memory costs are justified. |
| Pro · 27–32B | Qwen 3.8 27B | Gemma 4 31B. Reference on capable hardware. |

Phase 02 collects runtime measurements. Phase 15 evaluates quality. Phase 17 validates deployment. Phase 18 tests specialization. A model that loads may still fail to finish a request, and inference memory does not establish training feasibility.

## Work packages

The [completion standard](SPEC.md) applies to every package. Treat each acceptance paragraph as a test plan. For larger phases deliver one working increment at a time and mark incomplete items explicitly.

## Phase 01

### Local model selection

**Verified.** Local model discovery, manual selection, persisted preference and per-turn model identity are in place. SQL generation, repair and summary use the same tag. The classifier keeps its independent default. Loopback restrictions, missing models and connection failures are covered in the [handoff](STATUS.md#session-history).

The latest recorded suite passed with two opt-in skips and the unsigned Debug Mac build passed. The synthetic balance check returned 425 on 9B. Keep the [original prompt](PROMPTS.md#phase-01) for reference.

## Phase 02

### Runtime controls and diagnostics

Extend LocalModelProvider and QwenClient, SQLAnalystService and AnalystSession in AnalystChatView. Keep the saved analyst.selectedModel preference, per-turn tag, loopback checks and independent classifier default. Start with a cancellable request and visible progress for SQL generation, repair and summary. Distinguish discovery, loading when observable, first response and completion. Preserve timeout, offline, interruption and memory errors. The current non-streaming generation timeout is 180 seconds.

Add Fast, Balanced and Deep Analysis modes, per-model settings, capability checks, configurable context, timeout, idle unload, memory warnings and editable voice preferences. Stream safe progress and final text where supported. Buffer structured JSON until valid. Show model status, usage, latency, throughput and unavailable metrics honestly. Propagate cancellation through inference and prevent late UI changes.

**Acceptance** — Test unsupported features, broken streams, cancellation during each model call, timeout, idle unload and memory pressure with fakes. Compare two modes on the same selected model. Ensure ledger access works while Ollama is offline. Reproduce both 27B outcomes with fakes — insufficient memory and a loaded model that stalls. Stop must restore the composer, preserve the selected tag and draft, and prevent a delayed reply from overwriting a new turn. Use 9B as the live synthetic baseline if available. A 27B retry is optional. Record failure or unavailable metrics without silently falling back.

**Boundary** — Do not grant broader access based on mode, download models or change providers silently.

[Start this phase](PROMPTS.md#phase-02)

## Phase 03

### Bounded read-only queries

Audit DatabaseManager.executeReadOnly and SQLAnalystService. Enforce database-level read-only access to approved financial projections, time and work limits, row and byte caps during execution, safe diagnostics and interruption. Preserve a single controlled retry. Keep result disclosure limits distinct from model context limits.

**Acceptance** — Test allowed aggregates, truncated large results, long-running reads, cancellation, mutation and multiple-statement rejection, forbidden tables and columns, nested access and null versus zero. A synthetic private table must remain inaccessible. Check the existing analyst regression suite.

**Boundary** — Do not add general SQL writes or widen the accessible schema for convenience.

[Start this phase](PROMPTS.md#phase-03)

## Phase 04

### Saved conversations and follow-ups

Extend AnalystSession and AnalystChatView with a thread sidebar, ordered turns, new, rename, search, delete, retry and encrypted persistence. Resolve follow-up dates, filters and references using bounded context and explicit clarification. Retain evidence per turn and distinguish stale data. Keep the center thread usable at narrow widths.

**Acceptance** — Run the November groceries, October follow-up and comparison sequence in the spec. Test an ambiguous purchase, relaunch, context trimming, deleted threads, cancellation and no cross-thread leakage. Upgrade an older synthetic encrypted database.

**Boundary** — Do not add automatic cross-chat memory or assume current SQL implements verified financial metrics.

[Start this phase](PROMPTS.md#phase-04)

## Phase 05

### Import integrity and reconciliation

Extend existing CSV, Inbox, pending, Gmail and brokerage workflows without rewriting them. Add provenance, staged counts and conflict review, stable repeat-import handling, dated balance observations, transfer and card-payment candidates and automatic statement difference calculation. Keep approval, rejection and correction reversible and atomic. Preserve prior flags and portfolio history.

**Acceptance** — Test overlapping files, two identical legitimate purchases, delayed and ambiguous pending matches, one-sided and cross-month transfers, refunds, debt signs, missing periods, investment valuation changes, rollback and reimport. Verify a known opening plus posted movements reconciles exactly and a discrepancy stays visible.

**Boundary** — Do not introduce a bank connection, broad Gmail scan or automatic balancing entries.

[Start this phase](PROMPTS.md#phase-05)

## Phase 06

### Shared financial calculations

Implement pure Swift financial services using the spec’s scope, units, Decimal, date and evidence rules. Cover recorded and historical net worth, posted movement, income, gross and net expenses, category totals, surplus, savings rate and emergency runway. Preserve existing portfolio, pending and posted distinctions. Document policy choices and expose gaps.

**Acceptance** — Turn every numeric reference fixture in SPEC section 2 into automated assertions. Add zero income, missing coverage, stale data, inactive accounts, card overpayment, negative savings, mixed currencies, refund-only periods, leap day and daylight-saving cases.

**Boundary** — Keep SwiftUI, prompting and forecast assumptions out of the calculation layer.

[Start this phase](PROMPTS.md#phase-06)

## Phase 07

### Dashboard and date ranges

Replace direct DashboardView reductions with shared metrics. Add monthly income versus expenses, category breakdown, historical net worth, savings rate, emergency runway, transfers and pending breakdowns, balance exceptions, date presets, custom ranges and account filters. Preserve manual balance changes, Pending and portfolio navigation. Show coverage and accessible drill-downs.

**Acceptance** — Use the reference month to verify every displayed total against underlying rows. Switch filters, inspect sparse history, missing balances, partial months and pending items. Check keyboard access, narrow layouts and empty states.

**Boundary** — Do not synthesize history or duplicate metric formulas in views.

[Start this phase](PROMPTS.md#phase-07)

## Phase 08

### Verified financial tools and review consent

Build typed tools for overview, balances, transaction search, spending comparisons, runway and portfolio metrics. Route known metrics through shared Swift services. Keep restricted SQL for authorized custom reads. Include units, freshness and evidence. Provide a lightweight overview and enforce the one-investigation full review gate across tools and SQL. Validate numbers before display.

**Acceptance** — Compare the same scope on dashboard and in chat. Test false model numbers, stale evidence, partial results, refusals, changed scope, expiry and cancellation. Verify an ordinary question can retrieve targeted evidence and a broad review cannot proceed without approval.

**Boundary** — Keep this phase to bounded single tasks. No background review, persistent grants or autonomous loops.

[Start this phase](PROMPTS.md#phase-08)

## Phase 09

### Approved memory and change proposals

Add an encrypted memory manager with proposed, accepted, edited, expired and removed facts. Implement a reusable typed change proposal flow with preview, explicit Apply, revision checks, audit and safe undo. Connect merchant categories and transfer flags first. Recompute affected views and invalidate stale summaries.

**Acceptance** — Test approval, rejection, double application, stale previews, rollback, deleted memories, conflicting preferences and source deletion. Confirm a merchant string, chat text or model output cannot authorize a write. Test recovery after relaunch.

**Boundary** — No direct model writes, payments, trading, automatic training or inferred permanent facts.

[Start this phase](PROMPTS.md#phase-09)

## Phase 10

### Multi-step investigations

Build the bounded coordinator, typed tool selection, step progress, repeat detection, clarification, scoped approvals, budget control, stop and continue. Add the expandable evidence panel for data, source transactions, calculations, SQL and assumptions. Keep answers concise and preserve useful partial findings.

**Acceptance** — Use a fictional spending spike to compare months, find category and merchant contributions and isolate a one-off. Test denied reviews, indirect scope expansion, malformed arguments, duplicate calls, stale inputs, timeout, cancellation and continuation without duplicate side effects.

**Boundary** — Do not expose hidden reasoning or permit the model to bypass the executor.

[Start this phase](PROMPTS.md#phase-10)

## Phase 10B

### Conversational answers

Make the selected model write every reply in its own words from the evidence the tools return. When the router recognizes a question, it still chooses the tool; it no longer writes the reply. Give the model a tool-calling loop that runs through the phase 10 executor, so one turn can read several tools within the existing read budget, repeat checks and approvals. Answer open questions such as “How am I doing?” or “Anything I should look at?” from the overview plus a few targeted reads. Carry the conversation: “why?”, “what about groceries?”, “is that normal?”, “no, I meant last year” and references to earlier answers resolve against prior turns and their evidence. Answer greetings, thanks and questions about Shepherd itself without reading the ledger. Ask a natural clarifying question instead of refusing, and say plainly when the ledger can’t answer. Point out data problems, such as pay filed as spending, in plain words. Check every amount, percentage, count and date in the reply against the turn’s evidence. Allow formatting differences. Derived figures, such as a difference or a percentage change, are allowed only when Swift calculated them. If the check fails, regenerate once with the specific problem. If it fails again, show the verified template answer and a short note that Shepherd’s own wording was replaced. Stream the wording only if numbers stay hidden until they pass the check; otherwise show the reply once it has passed. Follow the spec’s tone rules and approved voice memories. Keep replies short by default. Keep the template answers as the fallback and as an optional Brief answers setting.

**Acceptance** — Script a fictional conversation of at least eight turns that includes a greeting, an open question, a “why?” follow-up, a reference to an earlier month, a correction, a question that needs no data and one the ledger can’t answer. Test invented, rounded and misattributed numbers, derived figures, numbers in a merchant name, instructions inside merchant names, the regenerate-then-fallback path, cancellation during the tool loop and the read budget. “What month had the highest spending this year?” gets a conversational answer with the same figures as the monthly tool. Run the opt-in live 9B check and record the response time per turn. All existing tests still pass.

**Boundary** — The model never calculates or invents a figure, never bypasses the executor or approvals and never commits a change. No hosted models, persistent grants or visible private reasoning.

[Start this phase](PROMPTS.md#phase-10b)

## Phase 11

### Interactive charts and reports

Extend the analysis panel with typed chart and table specifications, validated field bindings, drill-down, accessible alternatives and saved encrypted interactive reports. Add user-triggered PDF, Excel workbook, CSV and Markdown export with content previews, source dates and warnings.

**Acceptance** — Generate the same report in every format using fictional data. Verify totals, dates, numeric cells, Unicode, escaping, spreadsheet formula safety, PDF pagination, invalid chart fields, saved snapshots and canceled exports.

**Boundary** — No arbitrary model code, silent file writes, uploads or fabricated chart points.

[Start this phase](PROMPTS.md#phase-11)

## Phase 12

### Goals and scenario planning

Implement approved goals, progress, editable contributions, inflation and returns, scenario comparisons and seeded Monte Carlo projections. Make goal and scenario tools available to Shepherd. Include assumptions, horizon, trial count, percentile bands and a clear success definition. Keep the UI responsive and support cancellation.

**Acceptance** — Test a savings goal, retirement-date change, deterministic zero-volatility case, seed reproducibility, invalid inputs, real versus nominal displays and goal edits. Confirm simulations never change recorded balances.

**Boundary** — Do not present forecasts as promises or infer missing material assumptions silently.

[Start this phase](PROMPTS.md#phase-12)

## Phase 12B

### Growth odds from market history

Add a Growth odds view for the investments in one account or all of them. The user picks an amount to grow by (or a target value), a date and optional monthly contributions. Contributions are shown separately and never counted as growth. Estimate from the current holdings and the cached daily adjusted prices, so return and volatility don’t have to be typed. Show where every estimate came from, its date range and coverage, and let the user override it. Phase 12 goals can use these estimates when the user chooses to. Their saved assumptions never change on their own.

Use a seeded block bootstrap of real monthly returns as the default. Draw the same months for every asset, so holdings that fall together still do. Offer the existing Monte Carlo as a second method and show when the two disagree. Add stress tests for a 2008-style fall, a 1970s-style inflation and a lost decade. Label them as damage estimates without odds.

Ten years of prices is too short to trust alone. Map holdings to broad asset classes with long-run return histories, use a holding’s own prices for how it moves, and pull its average return toward its asset class. Show the odds as a range that reflects short history as well as the trials. Report the share of the portfolio with no usable history, and refuse a result when too much is missing. Never fill a gap with a guess.

Bundle dated, versioned public data for long-run asset class returns and US inflation. Record the source, license and retrieval date. Confirm that the license allows redistribution before adding any data. If no suitable source does, let the user import a file and say what is missing.

Compare the current mix with a more conservative one, a more aggressive one and the saved target mix. For each, show the odds, the range, a poor outcome, the worst fall and the chance of ending with less than was put in. Show which compared mix reaches the user’s chosen odds with the smallest falls, or say that none does. Present this as a comparison and never as an instruction to buy, sell or switch.

Add a typed growth tool for chat and reports that uses the app’s own wording, as Phase 12 projections do. Run off the main thread and support Stop.

**Acceptance** — With fictional holdings and price histories, test a growth target with and without contributions, seed reproducibility, a constant-return history against a hand calculation, assets that fall together, short and missing histories, cash, unsupported and mixed-currency holdings, stale prices, invalid inputs, overrides, real versus nominal amounts, stress tests, mixes totaling 100%, “no mix reaches these odds” and cancellation. Test the method on past data it hasn’t seen and report how often outcomes fell inside its ranges, including where it does badly. Confirm that no run changes holdings, balances or saved goals, and that a projection sends no network request.

**Boundary** — No personalized advice, trade instructions, automatic rebalancing or trading. No promises, and no odds without their data range and coverage. Do not add a live provider or change the existing refresh previews. Only public ticker symbols may leave the app, and only through the existing refresh.

[Start this phase](PROMPTS.md#phase-12b)

## Phase 13

### Transaction intelligence and reviews

Finish recurring bill, subscription, unusual spend, duplicate, income pattern, expected payment, merchant and category detectors using existing transfer candidates. Add post-import, weekly and monthly local reviews with controls, deduplication, snooze and dismissal. Use approved goals and existing proposal flows.

**Acceptance** — Simulate repeat imports, incomplete periods, missed schedules, a locked Mac, model failure and false positives. Confirm no unapproved edits, lock-screen amounts, duplicate notifications, expanded reviews or extra Gmail polling.

**Boundary** — No dependence on internet research or a running model for successful imports.

[Start this phase](PROMPTS.md#phase-13)

## Phase 14

### Optional public research

Add a central network policy for assistant tools. Reuse the portfolio market client and attribution. Preserve existing preview and refresh choices, permit approved public market identifiers within scope, and require an exact public-only preview and fresh approval for broader research. Show linked citations, dates and separate external claims from ledger facts.

**Acceptance** — Use mock transport to inspect every outgoing field. Test offline, refusal, changed queries, redirects, stale data, malicious content and citation failures. Prove no private record, user chat, balances or identifiers of accounts leave the app.

**Boundary** — Do not turn on a new live provider, send real queries, or change Gmail permissions during testing.

[Start this phase](PROMPTS.md#phase-14)

## Phase 15

### Evaluation and private feedback

Build a versioned synthetic benchmark runner and diagnostics comparison view. Include model and mode, exact financial outcomes, task success, permission failures, unsupported claims, latency and memory. Add optional local corrections with separate review, deletion, export and training permissions. Keep held-out cases isolated. Use the ShepherdAI model candidates in ROADMAP.md. Prioritize Qwen 3.5 9B, Qwen 3.5 4B and Gemma 4 12B where available. Record checkpoint, quantization, context, hardware, cold and warm timings, load success and answer completion separately. Report timeouts alongside task accuracy. Include clarification, tool selection and the reference financial fixtures.

**Acceptance** — Repeat a deterministic mock benchmark, test refusal and deletion, compare available installed models on identical synthetic cases and document measured gaps. Ensure private data cannot enter the suite by default. Record unavailable hardware honestly.

**Boundary** — No training, uploads or automatic collection. Extend the suite as optional tools ship.

[Start this phase](PROMPTS.md#phase-15)

## Phase 16

### Broader statement support

Extend the custom importer with versioned reusable local mapping templates, format detection, optional local suggestions, sign and date previews and safe rejection. Support OFX and QFX fixtures and a reviewed statement PDF extraction path in separate testable increments. Retain provenance and import reconciliation.

**Acceptance** — Test unfamiliar headers, localized numbers, ambiguous dates, multiple accounts, corrupted files, unsupported scans, repeated imports and template reuse. Verify saved or shared mapping rules contain no statement values. Re-run existing parser and rollback tests.

**Boundary** — No live bank integrations, automatic posting of ambiguous records or template publication.

[Start this phase](PROMPTS.md#phase-16)

## Phase 17

### Integrated local runtime

Evaluate a compatible embedded provider with the existing provider tests. Implement one validated runtime, model catalog, explicit download, integrity verification, interrupted download recovery, storage management, capability fallback and removal. Keep manual local selection and Ollama support. Explain licensing and hardware limits. Use Phase 15 evidence to choose the first checkpoint. Test its chat template, tool calls, structured output and quantization against the same cases as Ollama. Check adapter or merged-weight deployment before committing to a training format.

**Acceptance** — Use local fixtures for download and integrity failures. Verify offline launch, no automatic cloud fallback, cancellation, low-memory behaviour, model removal and the same synthetic tasks with the embedded provider on available Macs. Record any untested device tiers.

**Boundary** — Do not bundle or redistribute weights without verified rights. No phone runtime.

[Start this phase](PROMPTS.md#phase-17)

## Phase 18

### Dedicated Shepherd model

Review benchmark failures and select a concrete target. Verify base model and dataset rights, runtime compatibility and hardware budget. Prepare a synthetic-first dataset, isolated held-out split, baseline and reproducible fine-tuning experiment. Compare accuracy, tool use, privacy, resource use and regressions. Record a model card and rollback path. Start with a text-only QLoRA pilot on Qwen 3.5 4B if supported. Measure peak training memory on a short run before scaling. Compare the deployed result against its untuned parent on held-out cases. Advance to 9B only if the pilot and hardware budget justify it. Keep Gemma 4 12B as a challenger and 27B as an optional reference on suitable hardware.

**Acceptance** — Demonstrate split integrity and a baseline comparison. Use only approved local resources and synthetic data by default. If weights, resources or consent are missing, deliver the reproducible preparation and evaluation work and mark training pending. Promote only on measured benefit and passing safety gates.

**Boundary** — No paid compute, personal training data, publication or automatic replacement of the user's model. This is independent of the first Mac release.

[Start this phase](PROMPTS.md#phase-18)

## Phase 19

### Mac distribution readiness

Review onboarding, import limitations, minimum requirements, diagnostics, third-party licensing, attribution, support, data deletion, upgrades and recovery. Exercise existing release and secret-check scripts after inspecting them. Document signing and notarization readiness and an explicit go or no-go checklist.

**Acceptance** — Verify clean installation and upgrade with synthetic data, missing model and offline operation, key recovery, migration rollback, artifact contents and signature where authorized. Record unresolved manual checks and unsupported machines.

**Boundary** — No publication, external submission, pricing decision, Patreon setup or changes to identity without explicit direction. A custom model is optional.

[Start this phase](PROMPTS.md#phase-19)

## Phase 20

### Future paired Mac and mobile prototype

Start with a threat model and a small separately scoped prototype. Demonstrate an offline phone snapshot, choice of local processing or paired Mac, a preview of transmitted data and one authenticated, revocable, read-only request with synthetic fixtures. Keep sync separate. Compare later on-device and full mobile management options.

**Acceptance** — Test refusal, unpaired access, revocation, replay, locked or unreachable Mac, stale snapshot and loss of connectivity. Show that Mac review permissions cannot transfer silently. Document the remaining iPhone, iPad and opt-in sync decisions.

**Boundary** — Deferred until explicitly prioritized. Do not expose Ollama, open a public listener, enable cloud sync or use live records.

[Start this phase](PROMPTS.md#phase-20)
