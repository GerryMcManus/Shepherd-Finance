# Shepherd Finance • Mac product and engineering specification

[Phase plan](ROADMAP.md) · [Prompts for new chats](PROMPTS.md) · [Implementation record](STATUS.md)

## Product boundary

Shepherd helps one person understand their finances on a Mac. The first useful release answers three questions reliably. What do I own and owe? Where did my money go? Can I check how Shepherd got that answer? It should work with local statements and no bank login. The ledger, dashboard and manual workflows must remain usable without an AI model or internet access.

**Priority order** — dependable imports and balances, consistent calculations, conversational analysis, then richer investigations. The Mac is the product under development. Keep everyday Swift domain code independent of AppKit, SwiftUI and Ollama where practical. Do not create another app target, sync service, network listener or package hierarchy for hypothetical reuse during the Mac work.

**Decided** — local inference, manual model choice, encrypted history, approved memory, automatic bounded investigations, explicit permissions, concise answers with evidence, and a future dedicated Shepherd model. Public distribution is possible. Pricing, Patreon, source licensing, model redistribution and commercial status remain open.

**Proposed defaults** — the specific formulas, time windows, budgets, release boundaries and schema names below are implementation choices. Record revisions and their reasons in [STATUS](STATUS.md). Preserve explicit user choices above them.

## Starting point

Observed at Git revision `2f68c6c` with local changes. Recheck the working tree in each chat. These are existing capabilities to preserve.

| Area | Current behaviour and code |
|---|---|
| Mac shell | SwiftUI, Swift 6, macOS 14+, Xcode app and SwiftPM tests. Keep the existing Shepherd styling and navigation. See [MainView](../Sources/Views/MainView.swift) and [Package.swift](../Package.swift). |
| Ledger | [DatabaseManager](../Sources/Security/DatabaseManager.swift) uses GRDB and SQLCipher, with migrations through v7 at inspection. Keychain unlock and key recovery are distinct from a database backup. See [operating notes](../README.md). |
| Imports | Bank, posted activity, credit union and brokerage parsers, custom columns, Inbox, optional Gmail inspection and explicit Sync Now, pending alerts and posting matches. [ReconciliationEngine](../Sources/Ingestion/ReconciliationEngine.swift) handles matching. A successful transaction import does not establish a new balance. |
| Dashboard | [DashboardView](../Sources/Views/DashboardView.swift) sums recorded account balances and all posted amounts. Gross spending already treats marked transfers and pending items separately. A pending match is different from reconciling a statement balance. |
| Portfolio | Preserve positions, trade history, recorded snapshots, modeled returns, XIRR, risk, quote caches, exposure and attribution. Current prices and imported balances can differ. |
| Chat | [AnalystChatView](../Sources/Views/AnalystChatView.swift) shows one answer with expandable data and SQL. [SQLAnalystService](../Sources/AI/SQLAnalystService.swift) requests a SELECT, retries a SQLite error once, then summarizes up to 50 complete rows within 8,000 bytes. The database currently fetches all rows before this cap. [QwenClient](../Sources/AI/QwenClient.swift) defaults to local Ollama qwen3.5:9b with JSON, thinking and streaming off. |

## 1. The Mac experience

**Ask Shepherd** has a collapsible conversation list, a central thread with a persistent composer and an optional analysis panel. In narrow windows the panel becomes a sheet. Preserve keyboard submission, selectable text, accessible labels and readable layouts at large text sizes. New chat, rename, search, delete, stop, retry and continue must be discoverable. A failed request keeps the question and prior turns. Never show the previous answer as if it belongs to a new question.

**Answer contract** — lead with the result and period. Add one useful observation when supported. Expand for tables, charts, calculation, assumptions, limitations, source transactions, query and retrieval date. Label posted, pending, partial, stale, estimated and modeled results distinctly. Avoid invented causal explanations. Show user-visible actions such as “Comparing posted purchases” with elapsed time and tool count. Do not display or persist private model reasoning. Use a precise tone for reporting, explanatory for analysis and encouraging for goals. Editable voice preferences cannot change permissions.

**Examples to preserve across releases**

1. Ask “What did I spend on groceries in November 2026?” Then “And October?” Preserve category, scope and year. “Compare those” resolves both periods, computes the difference and shows supporting purchases. A new thread starts fresh.
2. Ask “How much can I afford?” Ask what purchase, timeframe and constraints the user means before computing. If the answer materially depends on an unresolved account, currency or period, ask a specific question. Do not silently guess.
3. Ask “Why did spending go up?” Compare like periods, split changes by category and merchant, separate one-offs, show unmatched transfers and explain what the evidence supports. Explain a zero baseline without a percentage.
4. Ask about buying a second property. Offer **Conduct full review**, **Use current overview** or **Cancel** with scope, reason and data required. A refusal still permits a limited answer when chosen.
5. Ask to reclassify purchases. Show the exact affected rows, old and new values, count and impact. A chat reply alone cannot commit a change. Recheck the approved version at application time.

## 2. Financial rules and evidence

A single set of tested Swift services feeds dashboard, analysis tools and reports. Use Decimal for ledger money and document display rounding. Keep original source precision. SQLite REAL and model arithmetic are insufficient for authoritative totals. Use explicit currency and ledger calendar. Start with a single known currency per result. Separate unknown or mixed currencies and explain why a combined value is unavailable. No implicit exchange rate.

| Measure | Proposed contract |
|---|---|
| Scope and dates | Default to current calendar month through today for flows and latest known as-of value for balances. Offer previous month, trailing 30 days, year to date, 12 months, all time and custom dates. Use inclusive local start and exclusive next-day end. Respect imported ledger days. Compare elapsed portions of partial periods and label them. Show account filters and coverage. |
| Recorded net worth | Sum assets less liabilities once. Normalize each source's debt convention explicitly, preserving overpayments. Never negate already signed debt twice or add holdings on top of account balances. Flag unknown signs, stale snapshots and missing balances. Apply active status as of the requested date where history exists. |
| Balance reconciliation | Store dated balance observations with provenance, account, currency and cutoff. For complete intervals compare opening signed balance plus posted signed movements with closing balance. Include both transfer legs on their respective accounts. Exclude pending. Report the exact difference, incomplete intervals and candidate causes. Separate brokerage valuation changes from cash movements. No balancing entry or changed balance without review. |
| Historical net worth | Use dated observations and defensible movement history. Label carried-forward values and gaps. Never project today's balance backward without complete data. Record only what was known for each point, including which accounts were missing. |
| Transfers and cards | Suggest paired opposite movements across owned accounts using amount, currency, dates and evidence. Require review for competing matches, missing legs, split payments or fees. Respect existing flags and approved overrides. Exclude confirmed internal transfers and card payments from household income and expenses even across month boundaries. Keep purchases, fees and interest. Show unresolved impacts. |
| Income and expenses | Count classified posted external income and household purchases. Offset identified refunds against expenses in the refund period. Keep gross purchases and refund amounts visible. Separate loan proceeds, principal, asset trades and other financing flows from ordinary income and spending. Show unclassified totals and preserve category drill-down. |
| Cash flow | Show household operating surplus as income minus net expenses. Separately reconcile total posted account movement including financing and transfers. Keep pending outflows separate and gross spending clearly labeled. Pending and matched postings must never count twice. |
| Savings rate | Operating surplus divided by positive income, expressed as a percentage. Preserve negative values. Show unavailable for nonpositive income or insufficient coverage. Describe this as an operating measure. |
| Emergency runway | Eligible unrestricted liquid balances divided by average essential monthly expenses over three complete months by default. Make accounts, categories and window inspectable and editable. Missing history, unknown essentials or a zero denominator require an explanation. |
| Portfolio | Distinguish recorded balances, current quote-based estimates, modeled performance and actual dated flows. Use existing calculation services. Include as-of dates and coverage. No addition of pending trades to already updated positions. |

**Reference fixture** — one complete month has 4,000 income, 1,200 rent, 300 groceries and a 50 grocery refund. An owned-account transfer of 500 and a card payment of 300 each have two confirmed legs. A separate 40 purchase is pending. Expected net groceries 250, net expenses 1,450, surplus 2,550, savings rate 63.75%, pending 40. A separate balance fixture has 9,000 cash and 1,000 owed, yielding 8,000 net worth. With 6,000 eligible cash and three complete months each at 1,500 essential expenses, runway is four months. Run the same fixtures through calculations, dashboard and chat as those surfaces land.

## 3. Import and data integrity

Preserve raw source identifiers and import provenance, where available, within encrypted storage. Use stable account-scoped identities and occurrence counts to distinguish repeated identical legitimate purchases. Stage changes before writing. Show parsed, skipped, duplicate, conflicting and new counts, date range, sign interpretation, selected account and balance effect. Commit atomically with rollback. Replays must be idempotent. Preserve the existing pending lifecycle, manual decisions, Gmail restrictions, portfolio activity and position replacement semantics.

Candidate detectors cover transfers, card payments, recurring bills, subscriptions, unusual amounts, probable duplicates, income patterns, expected payments, merchant normalization and categorization. Show evidence and uncertainty. Distinguish “expected” from “posted”. Suggestions cannot alter ledger facts until approved. Existing explicitly configured ingestion rules keep their scope. Future reusable templates store mapping rules separately from personal statement contents. Unknown formats fail visibly and leave the ledger intact.

## 4. Harness and runtime

Use small Swift interfaces within the existing project first. Names describe responsibilities, not required file moves.

| Component | Responsibility |
|---|---|
| Model provider | Discover local models, report capabilities, generate typed replies or text, support cancellation, timeouts, usage and unload where available. Start with Ollama loopback. Permit no silent cloud routing. Keep classifier calls and analyst calls independently testable. |
| Model manager | Manual dropdown in chat, remembered default and per-model settings. Show the actual model on each turn. Discover available local models including 9B and 27B when installed. Report missing models, estimated memory pressure and unsupported features. Never silently swap models or start downloads. |
| Conversation coordinator | Assemble minimal relevant turns, approved memories, overview, resolved scope and tool schemas within an explicit context budget. Persist references to source turns and refresh stale facts. Carry forward the user's constraints through summaries. |
| Financial tools | Typed, versioned inputs and outputs with date, scope, unit, freshness, evidence references, warnings and completeness. Both model and UI call the same services. Use native tool calls or validated structured JSON. |
| Policy and executor | Check permissions, tool name, arguments, resource budgets and cancellation before execution. Serialize writes through the existing application services. Model output never authorizes a tool. |
| Presentation | Render structured results in SwiftUI and Charts. Use deterministic formatting for amounts. Verify quantitative claims against results and fall back to verified fields if prose conflicts. Never execute model-provided code, HTML or chart scripts. |

**Mode and hardware** — Fast favors short context and a small tool budget. Balanced is the default. Deep Analysis permits a larger investigation and supported reasoning features. Proposed call caps are 3, 8 and 16, editable with an overall timeout and result byte cap. Reasoning mode never grants a full review. Preserve manual model choice across modes. Start with one active inference per app, configurable idle unload and a warning on memory pressure. Offer a smaller model or reduced context, never switch without consent. Preserve basic Mac use if the runtime is absent. Measure performance on the actual device rather than assuming a RAM tier guarantees fit.

**Diagnostics** — show installed and loaded model identifiers, provider status, selected mode, latency, tokens per second, context usage, model memory where available, cancellation, tool counts and benchmark results. Label unavailable or estimated measurements. Keep diagnostics content-free. On this Mac test 9B and 27B separately if installed. Compare cold and warm response times, memory pressure, accuracy and failure rates on identical synthetic cases.

**Execution lifecycle**

1. Resolve the question and context. Clarify missing material inputs. Capture a ledger revision or equivalent freshness token.
2. Prefer a financial tool. Suggested families are overview, balances, search, operating totals, category comparison, runway, portfolio, goals, scenarios, chart and proposal. Allow custom SQL only within the authorized data scope.
3. Execute bounded reads with a cancellation token. Validate replies, prevent repeated identical failing calls and log safe progress. Reject stale results or offer refresh when inputs change.
4. On a permission boundary pause with a readable preview. On budget exhaustion return verified partial findings and offer Continue. Each continuation gets a fresh bounded budget. Stop cancels model and database work and prevents late updates or side effects.
5. Render a verified answer and supporting evidence. No rows, null aggregates, a zero value, partial coverage and a failed query are different outcomes. A failed summary leaves the data usable.

**SQL boundary** — a SELECT prefix check alone is inadequate. Use a dedicated read-only database connection with database-enforced restrictions, approved views or equivalent isolated projections, allowed columns and functions, one statement, time/step, row and byte bounds before materialization. Deny access to private conversations, credentials, arbitrary schema, files, extensions and unrelated tables. Disallow scope expansion by joins or nested queries. Feed back sanitized diagnostics only and limit repair attempts. Treat statement text, merchants, retrieved web pages and generated output as untrusted. Preserve View SQL for actual queries and View data for the permitted result. Label truncation and compute totals before sampling.

## 5. Context, consent and persistence

| Operation | Default | Required control |
|---|---|---|
| Ordinary question | Relevant conversation, approved memories, small overview and targeted reads needed for the question | Limit scope to requested evidence. An ordinary read must not become a broad profile through repeated calls. |
| Full financial review | Off | Explain reason, accounts, dates, liabilities, investments and other data required. Grant once for this investigation. End on completion, cancel, expiry, lock or scope change. Never inherit through follow-ups. |
| Cross-chat memory | Suggestions only | Preview, approve, edit, revoke and delete. Only approved facts enter other chats. Tie memories to sources, support expiry and invalidate dependent summaries. |
| Financial mutation | Proposal only | Separate preview and explicit Apply for the exact change set. Validate revisions, record outcome and offer safe reversal where possible. Declining leaves data untouched. No general write SQL, trading or payments. |
| Market data | User-enabled approved providers | Explain public identifiers sent, including possible exposure of holdings through symbols. Preserve existing preview and live refresh controls. Never send balances, identifiers of accounts or record contents. |
| Wider research | Off until requested and approved | Preview public query, destination and purpose. Require fresh approval for changes. Keep records, chat and private details local. Show linked sources, retrieval date and uncertainty. |
| Scheduled reviews | Explicit schedule controls | Local summaries after committed imports and weekly or monthly. Never bypass unlock or use a review to acquire expanded access. Defer missed work until unlocked. No background Gmail expansion. |
| Training and feedback | Off by default | Separate saving feedback, approving examples and consenting to a training run. No automatic export, upload or training from private records. |
| Export | User action | Preview contents and destination. Warn that exported files may be outside encrypted storage. Exclude chat, SQL and identifiers unless deliberately selected. |

**Storage plan** — extend the existing SQLCipher database by additive migrations. Use stable IDs, timestamps, units, provenance and schema versions. Keep secrets in Keychain. Separate conversation messages from executable actions. Preserve the existing bundle and storage identity. Test existing databases, fresh installs, rollback on failure, recovery and relaunch with synthetic data. No destructive database resets. Do not copy private content into logs, crash details, plain preferences or test fixtures.

| Logical records | Minimum content and lifetime |
|---|---|
| Thread, turn, evidence | Thread title, ordered roles, model and mode, resolved scope, status, timestamps, result references and revision. Cascade thread deletion through dependent summaries and traces. Revalidate evidence before reopening. |
| Memory, goal | Proposed or approved status, text or structured target, dates, sources, user edits and expiry. On source deletion show linked approved memories and offer removal. No hidden reintroduction of deleted context. |
| Observation, import, candidate | Account, source, effective date, measured amount, currency, coverage, matching evidence and decision. Preserve original ledger records through corrections. |
| Investigation, proposal | Scope, budget, step status, evidence references, before and after values, revision and decision. Store history separately from live authority. Never persist reusable consent tokens. |
| Report, scenario, review | Versioned inputs, as-of date, assumptions, seed where applicable, results, citations and freshness. Distinguish a saved snapshot from a refreshed report. |
| Feedback, benchmark | Explicitly opted-in reviewed examples, dataset version, model configuration, measurements and evaluation result. Allow deletion. Keep training inputs separate from held-out tests. |

## 6. Analysis, reports and proactive help

**Charts and reports** — select from supported line, bar, stacked and category views. The model may choose a type, period and field bindings. Validate against known data, with a table alternative, accessible labels, units and source links. Save interactive reports locally. Export PDF, Excel workbook, CSV and Markdown. Preserve numeric types and dates, neutralize spreadsheet formula injection, test escaping and page breaks, and show export errors without losing the report.

**Goals and forecasting** — support approved goals with target amount, date, starting value, contribution schedule and editable assumptions. Compare baseline, optimistic and adverse cases. Show effects of inflation, returns, contributions, withdrawals and fees where modeled. Separate nominal and real values. Forecasts include reproducible seeded simulations, horizon, trial count, assumptions, percentiles and the event defining success. Disclose omitted factors. Check a zero-volatility case against a deterministic projection and label results as conditional estimates. Suggested actions must tie back to measured amounts and remain optional.

**Reviews** — prioritize material changes, anomalies, subscriptions and progress toward goals. Show why each appeared and compare like periods. Suppress duplicate notifications across imports. Allow dismiss, snooze and disable. Use generic lock-screen text. Review failures or missing models never roll back imports. External research is optional and must not block local analysis.

## 7. Evaluation, distribution and future mobile work

Build a synthetic question bank early and extend it every phase. Score actual tool choice and returned values, valid SQL execution, clarification, unsupported claims, permissions, response time and resource usage. Compare models on identical data with fixed configurations. Display failures by category, not only an aggregate. Require zero unauthorized actions or data disclosure and exact deterministic finance fixtures. Reject a candidate that regresses those gates. Publish no personal benchmark content.

The eventual Shepherd model is an explicit goal. Establish a measured baseline before fine-tuning. Use legally usable weights and examples, synthetic histories first, approved corrections, held-out institutions and scenarios, versioned artifacts and rollback. Target tool use, interpretation, explanation and uncertainty. Live balances remain in the ledger. Treat model sizes and names as candidates until evaluated. Validate inference, licensing, memory and distribution independently.

Longer term, support integrated inference without a separate Ollama install, verified model downloads, updates, storage cleanup and offline failure handling. Broader imports should reuse existing mappings and support reusable templates, OFX/QFX and statement review incrementally. Evaluate public distribution only after migration, recovery, signing, privacy, licensing and support checks. No automatic publication.

**Deferred mobile vision** — eventually support iPhone and iPad with a local-only option, an on-device provider or a smaller Shepherd model, and explicitly paired Mac inference. Keep model execution separate from financial data synchronization. Consider opt-in direct and encrypted cloud sync separately. A future paired session must authenticate both devices, show what leaves the phone, enforce Mac lock state and per-request scope, support revocation and handle an unavailable Mac. Never expose the raw Ollama endpoint. Mobile management, receipt capture, widgets, biometric unlock and shortcuts are later options. No iOS build, sync or networking on the Mac critical path.

## 8. Completion standard for every phase

- Re-read the current code, [README](../README.md), phase dependencies and [handoff](STATUS.md). Preserve unrelated user edits. Keep Xcode and SwiftPM builds aligned.
- Use temporary encrypted databases, fictional statements, deterministic clocks and mock providers. Default tests must work offline. Live local model checks use synthetic data only. Never access real mail, statements, Keychain identities or personal ledgers to test a feature.
- Run targeted tests and `swift test --build-system native`. Build the macOS app for UI or target changes. Check changed screens with synthetic content, keyboard navigation, empty, loading, partial and failure states. Record precisely what was run, failed or unavailable. Reserve signing and release checks for release work.
- Test negative cases for every new permission, migration, parser and model boundary. Update end-user documentation with shipped behaviour only. Do not count a mock, placeholder, unverified calculation or aspirational benchmark as a completed feature.
- Update [STATUS](STATUS.md) with evidence, decisions, open issues and the next prompt. Keep a phase partial if a required check is blocked. Do not start unrelated future work.
