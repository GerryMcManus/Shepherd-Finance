# Shepherd • Implementation record

[Roadmap](ROADMAP.md) · [Spec](SPEC.md) · [Prompts](PROMPTS.md)

**Next chat** — [11](PROMPTS.md#phase-11). Phases 01–10B are verified. Before starting, do the short manual check in the last entry.

## Phase tracker

Update the row after each chat. Use Planned, In progress, Blocked, Verified or Deferred. Replace the next-chat line above with the exact resume or next phase link. A verified phase needs acceptance evidence below.

| Prompt | Phase | State | Remaining work or evidence |
|---|---|---|---|
| [01](PROMPTS.md#phase-01) | Local model selection | Verified | Offline suite, Mac build, synthetic UI and live 9B passed. 27B initially lacked memory, then loaded but timed out after 180 seconds. |
| [02](PROMPTS.md#phase-02) | Runtime controls and diagnostics | Verified | Offline runtime fakes, full suite and unsigned Debug Mac build passed. Live Ollama remains opt-in. |
| [03](PROMPTS.md#phase-03) | Bounded read-only queries | Verified | Encrypted boundary tests, analyst regressions, full offline suite and unsigned Debug Mac build passed. |
| [04](PROMPTS.md#phase-04) | Saved conversations and follow-ups | Verified | Encrypted migration v8, follow-up resolution, context trimming, full offline suite (89 tests, 2 opt-in skips), and unsigned Debug Mac build passed. |
| [05](PROMPTS.md#phase-05) | Import integrity and reconciliation | Verified | Encrypted migration v9, staged import/rollback, observations, transfer review, full offline suite (95 tests, 2 opt-in skips), and unsigned Debug Mac build passed. |
| [06](PROMPTS.md#phase-06) | Shared financial calculations | Verified | Pure Swift `Sources/Finance/` services, `DatabaseManager.fetchFinancialSnapshot()`, SPEC §2 fixtures + edge cases, full offline suite (114 passed, 2 opt-in skips), and unsigned Debug Mac build passed. |
| [07](PROMPTS.md#phase-07) | Dashboard and date ranges | Verified | `DashboardReport`, upgraded `DashboardView`/`DashboardSheets`, `AppState.financialSnapshot`, row-level drill-downs, date/account filters, full offline suite (118 passed, 2 opt-in skips), and unsigned Debug Mac build passed. |
| [08](PROMPTS.md#phase-08) | Verified financial tools and review consent | Verified | Seven typed tools on the dashboard’s services, answer checks, one-time review approval, encrypted migration v10, full offline suite (164 tests, 2 opt-in skips), and unsigned Debug Mac build passed. |
| [09](PROMPTS.md#phase-09) | Approved memory and change proposals | Verified | Typed previews with Apply, stale checks and undo, encrypted memory manager, migration v11, full offline suite (204 tests, 3 opt-in skips), and unsigned Debug Mac build passed. |
| [10](PROMPTS.md#phase-10) | Multi-step investigations | Verified | Bounded coordinator, one-off detection, date-limited custom reads, step approvals, stop and continue, evidence panel, migration v12, 22 new tests (1 opt-in), full offline suite, unsigned Debug Mac build and a live 9B check passed. |
| [10B](PROMPTS.md#phase-10b) | Conversational answers | Verified | Model-worded replies with every number checked, a tool loop on the phase 10 executor, Brief answers, migration v13, 29 new tests (1 opt-in), full offline suite, unsigned Debug Mac build and a live 9B conversation passed. |
| [11](PROMPTS.md#phase-11) | Interactive charts and reports | Planned | — |
| [12](PROMPTS.md#phase-12) | Goals and scenario planning | Planned | — |
| [13](PROMPTS.md#phase-13) | Transaction intelligence and reviews | Planned | — |
| [14](PROMPTS.md#phase-14) | Optional public research | Planned | — |
| [15](PROMPTS.md#phase-15) | Evaluation and private feedback | Planned | — |
| [16](PROMPTS.md#phase-16) | Broader statement support | Planned | — |
| [17](PROMPTS.md#phase-17) | Integrated local runtime | Planned | — |
| [18](PROMPTS.md#phase-18) | Dedicated Shepherd model | Planned | — |
| [19](PROMPTS.md#phase-19) | Mac distribution readiness | Planned | — |
| [20](PROMPTS.md#phase-20) | Future paired Mac and mobile prototype | Deferred | — |

## Handoff template

Append an entry each session. Keep it short enough for the next chat to read. No personal records, secrets or real model prompts.

- Date, phase, state and revision if available
- Delivered behaviour and changed files
- Decisions, defaults changed and reasons
- Schema changes, compatibility and recovery notes
- Tests, build and manual checks with actual outcomes
- Remaining acceptance gaps or blockers
- Next prompt link and first action

## Session history

Planning baseline at `2f68c6c`. The user prioritized a functional Mac application. Mobile work is deferred. Preserve any local edits seen when starting a phase.

### 2026-12-20 · Phase 01 · Verified against 2f68c6c plus local edits

- `QwenClient.swift`, `SQLAnalystService.swift` and `AnalystChatView.swift` add injectable loopback discovery, refresh, manual selection and a model label tied to the submitted turn. The same tag handles SQL, repair and prose. Redirects, remote metadata and mismatched responses are rejected. Missing models and offline service leave the draft intact.
- Only the chosen tag is saved in UserDefaults under `analyst.selectedModel`. Initial selection and independent classifier default remain `qwen3.5:9b`. No migration, identity change, new download or chat storage. Preserved existing app and xcconfig edits. README covers operation and synthetic smoke tests.
- `AnalystTests.swift` and `ShepherdUITests.swift` cover two fake models, persistence, repair, summary, empty results, unavailable and restored discovery, remote aliases, mismatched identity and failure cleanup. Focused run passed 10 with 1 opt-in skip. `swift test --build-system native` passed 70 with 2 opt-in skips (local Qwen and live markets), zero failures. Unsigned Debug Xcode Mac build and `git diff --check` passed.
- Temporary SwiftUI host with fictional data verified Command-Return, a plain-English answer labeled with its model and expanded View data and View SQL. Offline and empty states were exercised through session tests. No real ledger or Keychain unlock.
- Both Qwen sizes were discovered. Separate live synthetic checking balance test returned 425 on `qwen3.5:9b`. Ollama repeatedly rejected `qwen3.8:27b` for insufficient memory (18.1 GiB required, 17.3 GiB available). Verified the specific error with no fallback. Successful 27B inference remains unverified. Retry the README smoke test with that tag on a Mac with enough free memory.
- Next eligible prompt is [02](PROMPTS.md#phase-02). Review provider and session boundaries before adding runtime controls. No Phase 02 work started.

### 2026-12-20 · Phase 01 follow-up · Ollama connection reporting

After restarting Ollama the available GPU budget rose to 19.5 GiB and 27B loaded. Its fictional account request timed out even after 180 seconds. Released 27B from memory. The same 9B check passed in 3.18 seconds. No saved selection or system setting changed.

QwenClient now distinguishes timeout, interruption and connection refusal and allows 180 seconds for non-streaming generation. AnalystTests covers timeout versus offline. Full suite passed 71 with 2 opt-in skips, unsigned Debug Mac build passed. Live 27B answers remain unverified. Phase 02 remains pending.

### 2026-12-21 · Phase 02 · Verified against current local edits

- Added local-only runtime configuration for the selected analyst model: Fast, Balanced and Deep Analysis defaults, bounded editable context (256–32,768), timeout (5–600 seconds), idle unload (up to one hour) and a per-model answer-voice preference. These settings are stored only in UserDefaults and never change ledger scope, selected tag, classifier configuration, provider or permissions.
- `LocalModelProvider` now exposes request configuration, optional capability/status reporting and idle unload. `QwenClient` continues to enforce loopback and local aliases, sends the configured context and timeout to Ollama, reports `/api/ps` loaded memory when observable, and releases a model with an empty local unload request. Structured JSON remains non-streaming and is buffered until decoded.
- The analyst now reports query generation, repair, ledger read and summary progress, elapsed request time, available runtime state and honest unavailable usage metrics. Stop cancels the owned task, restores the composer immediately, preserves the draft and selection, and uses a request token to discard a delayed provider reply. Memory refusal, timeout, offline and interruption messages remain distinct; no fallback model is used.
- `AnalystTests` adds fake runtime coverage for Fast-mode persistence and bounds, loaded-memory diagnostics, idle unload and a cancellation-ignoring provider. Existing fakes cover 27B insufficient-memory and timeout/stall outcomes, discovery, offline handling and SQL repair. `swift test --build-system native` passed 76 tests with 2 opt-in skips (live Qwen and live markets); focused AnalystTests passed 13 with 1 opt-in skip. Unsigned Debug macOS build and `git diff --check` passed.
- No database migration or storage identity change. Live 9B and 27B checks were not rerun: `TEST_LOCAL_QWEN=1` remains deliberately opt-in, and a successful 27B answer is not a phase prerequisite. Manual check: unlock fictional data, select each mode and expand Runtime controls; ask, observe progress, then Stop and confirm the draft/model remain before retrying. Next eligible prompt is [03](PROMPTS.md#phase-03).

### 2026-12-21 · Phase 03 · Verified against 2f68c6c plus local edits

- `DatabaseManager.swift` delegates analyst reads to `LedgerReader.swift`. A dedicated read-only SQLCipher queue enforces one SELECT, approved columns and functions, and denies virtual tables. The prompt uses the same allowlist. Excluded transaction sourceID as import provenance. No migration, key, recovery, writer or storage identity changes.
- Chose 2 seconds and 5 million SQLite VM instructions per query, checked every 1,000 instructions plus cancellation and deadline checks during row processing. Retain 500 complete rows at most within 128 KiB of JSON for inspection. These bounds allow more evidence than the independent 50-row, 8,000-byte summary sample. SQL aggregates run before sampling. Stop interrupts active database work.
- `SQLAnalystService.swift` labels partial reads without extrapolating, distinguishes empty results, NULL and zero, and allows one generic repair for invalid SQL without forwarding SQLite diagnostics or retrying identical SQL. README documents limits and recovery.
- `LedgerReaderTests.swift` and `DatabaseTests.swift` cover encrypted fixtures, private tables and columns, joins, subqueries, forbidden operations, aggregate accuracy over 600 rows, byte and row boundaries, repair, cancellation, time and work limits and reuse after interruption. Focused analyst, UI session, database and reader run had 22 passes and one opt-in skip. `swift test --build-system native` had 80 passes, two opt-in skips (live Qwen and markets) and zero failures. Unsigned Debug macOS Xcode build and `git diff --check` passed.
- No live model or interactive window check this session. Existing SwiftUI presentation is unchanged. Manual smoke check with fictional data — compare an account count with View data and View SQL, request over 500 rows, then Stop a slow question and retry. Next eligible prompt is [04](PROMPTS.md#phase-04). No Phase 04 implementation started.

### 2026-12-21 · Phase 04 · Verified against current local edits

- Added `ConversationContext.swift` (`ConversationThread`, `ConversationTurn`, `ConversationScope`, `ConversationScopeResolver`, `ConversationContextBuilder`, `ConversationStore`) and additive encrypted migration `v8_analyst_conversations` in `DatabaseManager.swift` (`analyst_threads`, `analyst_turns` with `ON DELETE CASCADE`, and `analyst_ledger_state` updated via triggers on `accounts`, `transactions`, `holdings`, and `categories`). `LedgerReader` continues to deny access to all conversation and revision tables.
- Extended `SQLAnalystService.swift` with `answerTurn(question:context:progress:)` supporting bounded current-thread history, resolved scope summaries (preserving category, year, and period intervals across follow-ups and comparisons), and explicit `clarification` responses before running SQL when an affordability/purchase or dangling follow-up lacks material context. Preserved `answer(question:progress:)` compatibility and kept no automatic cross-chat memory.
- Extended `AnalystSession` and `AnalystChatView.swift` with a collapsible conversations sidebar (switching to a sheet below 740 pt width), ordered turns retaining per-turn evidence (`View data` and `View SQL`), New chat, Rename, Search, Delete (cascading and cancelling active work without cross-thread leakage), per-turn Retry, and stale-answer warnings when `ledgerRevision` advances after a turn. Updated `README.md`.
- Added Phase 04 tests in `DatabaseTests.swift`, `LedgerReaderTests.swift`, `AnalystTests.swift`, and `ShepherdUITests.swift` covering pre-v8 encrypted upgrade, cascade deletion, raw-file encryption, November groceries -> October -> Compare those -> fresh New chat sequence, ambiguous affordability clarification, encrypted relaunch, stale detection and retry, tight context trimming, mid-flight thread deletion, and wide/narrow `AnalystChatView` layout.
- Focused run (`AnalystTests|LedgerReaderTests|DatabaseTests|ShepherdUITests`) passed 29 with 1 opt-in skip (`testLocalQwenWithSyntheticAccount`). Full `swift test --build-system native` passed 87 with 2 opt-in skips (live Qwen and live markets), 0 failures (89 total executed). Unsigned Debug macOS Xcode build (`BUILD SUCCEEDED`), `git diff --check`, and `python3 scripts/scan_secrets.py --worktree` passed.
- Live Ollama interactive multi-turn behavior was not run (`TEST_LOCAL_QWEN=1` remains opt-in). Next eligible prompt is [05](PROMPTS.md#phase-05). No Phase 05 implementation started.

### 2026-12-21 · Phase 05 · Verified against current local edits

- Added `ImportReconciliation.swift` (`DebtSignConvention`, `BalanceObservation`, `BalanceReconciliationEngine`, `TransferCandidateDetector`, `ImportStagingEngine`) and additive encrypted migration `v9_import_reconciliation` in `DatabaseManager.swift` (`import_batches`, `import_batch_items`, `balance_observations`, `transfer_candidates`). All new tables stay outside `LedgerReader.columns`.
- Extended `DatabaseManager` and `AppState` with staged CSV import analysis (`parsed`, `new`, `duplicate`, `conflicting`, `skipped`, date range, sign summary, balance effect), conflict review (`skip`, `replaceExisting`, `importAsNew`), atomic batch commits, and reversible `rollbackImportBatch` (removing inserted rows, restoring replaced snapshots, restoring linked transfer flags, and reopening linked pending matches). Preserved existing `importTransactions`, `applySummary`, `importBrokeragePositions`, and pending lifecycle while recording dated observations across manual balance updates, Gmail summary balances, and brokerage snapshots.
- Extended transfer/card-payment candidate detection (`internalTransfer`, `cardPayment`, `loanPayment`, `missingLeg`) across owned accounts including cross-month, competing, fee-adjusted, split-payment, and one-sided cases with atomic Approve/Reject/Undo preserving prior `isTransfer` flags. Implemented `BalanceReconciliationEngine` with explicit debt sign conventions (preserving overpayments without double negation), pending exclusion, transfer-leg inclusion, missing-period warnings, candidate discrepancy causes, and separated brokerage valuation changes.
- Updated `TransactionsView.swift` (`StagedImportReviewSheet` and **Reconcile** action), `DashboardView.swift` (unresolved transfer review banner), `ReconciliationView.swift` (Transfers & Cards, Balance Intervals, Import History), and `README.md`.
- Added `ReconciliationPhase05Tests.swift` and extended `DatabaseTests.swift`, `LedgerReaderTests.swift`, and `ShepherdUITests.swift` covering overlapping files, two identical legitimate purchases, delayed/ambiguous pending links, cross-month/one-sided/competing/split/fee transfers and reversible approval, debt signs/overpayments/refunds, discrepancies, missing periods, brokerage valuation separation, atomic failure rollback, batch rollback and reimport, pre-v9 encrypted upgrade, and `LedgerReader` isolation.
- Full `swift test --build-system native` passed 93 with 2 opt-in skips (live Qwen and live markets), 0 failures (95 total executed). Unsigned Debug macOS Xcode build (`BUILD SUCCEEDED`), `git diff --check`, and `python3 scripts/scan_secrets.py --worktree` passed.
- Interactive signed macOS window verification remains a manual check. Next eligible prompt is [06](PROMPTS.md#phase-06). No Phase 06 implementation started.

### 2026-12-21 · Phase 05 QoL · Folder Batch CSV Scanner & Account Routing

- Added `BatchFolderImport.swift`, atomic `DatabaseManager.commitBatchFolderImport(_:)`, `AppState` folder scan/commit actions, and `BatchFolderReviewSheet` (**Transactions → Scan folder…**) to scan `.csv`/`.tsv` files in a chosen folder, detect supported formats (`Bank`, `Posted activity`, `Brokerage`, `Brokerage positions`, `Investment trades`), propose/reassign accounts while keeping ambiguous/unresolved/unsupported files excluded until reviewed, stage intra-batch overlaps sequentially, and commit selected files atomically.
- Updated `README.md` and added `BatchFolderImportTests.swift` and `ShepherdUITests.testBatchFolderReviewSheetLayoutsCleanly`. Next eligible prompt remains [06](PROMPTS.md#phase-06).

### 2026-12-21 · Phase 06 · Verified against current local edits

- Added pure Swift calculation services under `Sources/Finance/` (`LedgerCalendar.swift`, `FinancialPolicy.swift`, `FinancialLedgerInput.swift`, `NetWorthCalculator.swift`, `CashFlowCalculator.swift`, `RunwayCalculator.swift`, `FinancialMetricsService.swift`) with zero SwiftUI, AppKit, GRDB, or prompting dependencies. Added read-only `DatabaseManager.fetchCategories()` and `DatabaseManager.fetchFinancialSnapshot()` in `Sources/Security/DatabaseManager.swift` without modifying schema migrations, `LedgerReader`, `AppState`, or `DashboardView`. Preserved all existing Phase 05 QoL local edits (`BatchFolderImport.swift`, `DatabaseManager.swift`, `AppState.swift`, `TransactionsView.swift`, `ShepherdUITests.swift`).
- Policy choices documented in `FinancialCalculationPolicy.documentedChoices` and `README.md`: exact `Decimal` internal arithmetic with explicit display rounding (`2dp` bankers for currency, `2dp` plain for percentages, `1dp` plain for runway months); strict per-currency separation (withholding combined values across mixed or unknown currencies with no implicit FX); inclusive local start / exclusive next-day end preserving `00:00:00 UTC` imported ledger days and `23:59:59 UTC` EOD observations across DST/leap days; confirmed transfers (`isTransfer` or approved `TransferCandidate`) excluded from household operating flows across month boundaries while kept in per-account `postedMovement`; unclassified transactions reported separately by default (`excludeFromClassifiedTotals`, with opt-in outflow policy available); historical net worth using dated observations and reconciled movement history only (never projecting today's balance backward, and carrying forward prior observations across discrepant intervals); and emergency runway defaulting to active checking/savings balances divided by the 3-month average of net essential expenses over complete prior calendar months.
- Added `Tests/FinancialCalculationsPhase06Tests.swift` (17 tests) covering all SPEC §2 reference fixtures (4,000 income / 1,200 rent / 300 groceries / 50 refund / 500 transfer / 300 card payment / 40 pending -> 250 net groceries, 1,450 net expenses, 2,550 surplus, 63.75% savings rate, 40 pending; 9,000 cash - 1,000 debt -> 8,000 net worth without double-counting brokerage holdings; 6,000 cash / 1,500 monthly essentials -> 4 months runway), plus zero income, negative savings, missing coverage, stale data, inactive accounts & active status histories, card overpayment & unknown debt signs, mixed & unknown currencies, single non-USD currency (`EUR`), refund-only periods, leap day (`2024-02-29`), DST (`2026-03-08` & `2026-11-01` in `America/New_York`), partial-period elapsed comparisons, cross-month & unresolved transfers, financing/asset-trade separation, pending deduplication, `PortfolioMetricsSnapshot` preservation, and encrypted SQLCipher end-to-end `fetchFinancialSnapshot()` round-trips.
- Focused `FinancialCalculationsPhase06Tests` passed 17 of 17 (0 failures). Full `swift test --build-system native` passed 114 of 116 executed with 2 opt-in skips (`AnalystTests.testLocalQwenWithSyntheticAccount` and `MarketDataTests.testLivePublicExamples`) and 0 failures. Unsigned Debug macOS Xcode build (`BUILD SUCCEEDED`), `git diff --check`, and `python3 scripts/scan_secrets.py --worktree` passed.
- Remaining UI/runtime wiring is deferred by design to Phase 07 (`DashboardView` still uses its pre-Phase-07 reductions) and Phase 08 (chat tool routing). Next eligible prompt is [07](PROMPTS.md#phase-07).

### 2026-12-21 · Phase 07 · Verified against current local edits

- Added pure Swift `Sources/Finance/DashboardReport.swift` (`DashboardDateOption`, `DashboardAccountOption`, `DashboardMonthlyFlowPoint`, `DashboardDrillDownTarget`, `DashboardDrillDownResult`, `DashboardReport`) delegating all totals, series, coverage reports, balance exceptions, and exact underlying transaction drill-downs to `FinancialMetricsService`, `NetWorthCalculator`, `CashFlowCalculator`, `RunwayCalculator`, and `LedgerCalendar`.
- Extended `Sources/App/AppState.swift` with `categories` loading and `financialSnapshot`, wired `MainView.swift` (`transactionQuery: $search`), and replaced direct reductions in `Sources/Views/DashboardView.swift` plus `Sources/Views/DashboardSheets.swift` (`DashboardDrillDownSheet`, `DashboardRunwaySheet`, `DashboardCoverageSheet`). Preserved manual balance updates (`CreditUnionBalanceView`), `PendingView`, `ReconciliationView`, `Portfolio` navigation, and `AppState.spending` / Phase 05 QoL edits.
- Dashboard now renders date presets (`This month`, `Last month`, `30 days`, `Year to date`, `12 months`, `All time`, `Custom` with validation), account filters (`All active`, `All incl. inactive`, kind, and individual accounts), monthly income vs. net expenses chart, historical net worth chart (labeling complete vs. partial points and never synthesizing history), savings rate, emergency runway with inspectable breakdown, confirmed/unresolved transfers & posted movement, pending breakdowns, balance exceptions banner, accessible button drill-downs to underlying transactions and Transactions search, and narrow-width adaptive layout (`ViewThatFits`).
- Updated `README.md` and added `Tests/DashboardPhase07Tests.swift` (3 tests verifying reference month totals match underlying drill-down rows, filter/preset switching, sparse history, missing balances, partial months, invalid custom dates, and encrypted SQLCipher `fetchFinancialSnapshot()` round-trip) plus `ShepherdUITests.testDashboardViewLayoutsEmptyPopulatedNarrowAndSheetsCleanly` (wide/narrow empty, populated, and drill-down/runway/coverage sheets).
- Focused `DashboardPhase07Tests|FinancialCalculationsPhase06Tests|ShepherdUITests` passed 26 of 26 (0 failures). Full `swift test --build-system native` passed 118 of 120 executed with 2 opt-in skips (`AnalystTests.testLocalQwenWithSyntheticAccount` and `MarketDataTests.testLivePublicExamples`) and 0 failures. Unsigned Debug macOS Xcode build (`BUILD SUCCEEDED`), `git diff --check`, and `python3 scripts/scan_secrets.py --worktree` passed.
- Interactive signed Mac app window / keyboard smoke test remains a manual check. Next eligible prompt is [08](PROMPTS.md#phase-08).

### 2026-12-21 · Phases 04–07 · Review fixes on branch phase-4-7-fixes

- **Categories** — `BankCSVParser` discarded CSV categories and the app had no way to set one, so bank imports showed zero income and expenses. The parser now reads `Category` or `Transaction Category`. `DatabaseManager.setCategory` and `CategoryEditorView` classify selected rows from Transactions and dashboard drill-downs. New names store their meaning in the existing `categories.parent_group`. No migration, and import fingerprints are unchanged.
- **Classification** — direct deposits count as income. Unreviewed transfer and card payment labels, and inflows with an unrecognized category, are unclassified. Previously they counted as spending or refunds.
- **Net worth** — the default `HistoricalMovementPolicy` is now `reconciledIntervalsOnly`. The chart and headline agree after the latest observation, and the dashboard counts later postings it leaves out. The earlier behaviour remains available as an explicit policy, and one Phase 06 test now opts into it.
- **Runway** — account and kind filters keep only eligible liquid accounts, in both `DashboardReport` and `FinancialMetricsService.overview`.
- **Transfers and reconciliation** — a transaction belongs to at most one approved transfer. Pairs already flagged on both legs and superseded one-sided notices no longer ask for review. Reconciliation compares ledger days, so evening balances exclude the next day. The sign picker starts with the right convention for a card or loan.
- **Chat scope** — a complete new question drops earlier filters, while follow-ups keep them. Months without a year mean the latest one that has started. Named comparisons, last year and the verb "may" resolve correctly. Retrying an older turn no longer replaces the thread scope, and ledger changes during an answer leave it marked stale.
- **Coverage** — the header says "No known gaps" instead of "Complete", because the ledger does not record which statement days were imported. Recording that remains open.
- `Tests/PhaseReviewFixesTests.swift` covers these cases, including a CSV import through to dashboard totals. Full `swift test --build-system native` passed 132 of 134 with 2 opt-in skips. The unsigned Debug Mac build passed.
- Not checked: the signed app with a sample statement, and live Qwen answers. Next eligible prompt is [08](PROMPTS.md#phase-08).

### 2026-12-21 · Phase 05 follow-up · One import screen

- At the user's request, `ImportView` replaces the single-file sheet, Inbox picker, staged review sheet and folder review sheet. It uses the existing `BatchFolderScanner` and the atomic `commitBatchFolderImport`. No migration, and parser fingerprints are unchanged. **Portfolio → Import positions or trades** is unchanged.
- `BatchFolderScanner.add` accepts files and folders, keeps earlier choices, and matches files still waiting for an account again. `applySettings` reads one file with hand-set columns, format or sign.
- Account suggestions now also use the naming pattern of earlier imports that were not undone. Generic names such as `export.csv` are not treated as evidence.
- Fixed: choices about overlaps between two files in one import were reset on every change, because the key used a row ID that was regenerated each time.
- `Tests/ImportPlanTests.swift` covers these cases. Full `swift test --build-system native` ran 139 tests with 2 opt-in skips and no failures. The unsigned Debug Mac build passed. The six local sample files imported into a temporary database without manual choices, and importing them again added no transactions.
- Not checked: dragging files and the file chooser in the running app. Reusable column mappings remain in phase 16, and remembered merchant categories in phase 09. Next eligible prompt is still [08](PROMPTS.md#phase-08).

### 2026-12-21 · Phase 05 follow-up · Approve obvious transfers together

- At the user's request, Reconcile groups candidates into obvious matches, ones that need a look, and settled ones. **Approve all** approves the listed obvious matches in one atomic write. `TransferCandidateDetector.obviousMatches` defines the rule. The database applies it again before writing and rejects the whole request if any listed pair no longer qualifies.
- Detection itself matches on amount and date only, so the rule also requires both descriptions to read like a transfer or payment. Nothing is approved without a click, and each approval keeps its own undo.
- Fixed: candidate descriptions showed the previous day in time zones west of UTC.
- `Tests/ObviousTransferTests.swift` covers the rule, changed lists, all-or-none approval and undo. The local samples go from 27 decisions to 4. Full `swift test --build-system native` ran 142 tests with 2 opt-in skips and no failures. The unsigned Debug Mac build passed.
- Not checked: clicking through Reconcile in the running app. Phase 09 can reuse this rule for proposed transfer flags. Next eligible prompt is still [08](PROMPTS.md#phase-08).

### 2026-12-21 · Phase 08 · Verified on branch phase-8 (uncommitted, on top of ce9da12)

- The user checked import, Reconcile, categories, the dashboard and chat follow-ups in the running app and reported that phases 04–07 work. This closes the manual checks listed in the entries above.
- **Tools** — `Sources/AI/FinancialTools.swift` adds overview, balances, transactions, spending, compare_spending, runway and portfolio. They call the dashboard’s services on one consistent encrypted snapshot. Each result carries units, period, accounts, balance dates, ledger revision, completeness, formula and figures. `SpendingAnalysis.swift` holds the shared breakdown.
- **Routing** — `QuestionRouter` answers only questions it fully understands. Otherwise the model picks a tool or writes SQL, with one repair. Dates and filters stated in the question always win, and a question naming two periods is always compared.
- **Checks** — Shepherd writes the headline answer. `AnswerVerifier` drops a model comment or SQL summary if its numbers, units, subjects, dates or direction don’t match the evidence.
- **Reviews** — `ReviewConsent.swift` holds a one-question approval in memory for up to 10 minutes. It is checked before every read. Stop, a new question, a retry, a thread change, a relaunch or a changed account ends it. The SQL authorizer blocks queries that combine transactions with holdings before the first row.
- **Schema** — migration `v10_verified_tools` adds `analyst_turns.evidence_json` and revision triggers on balance observations, pending items and trades. Existing conversations are kept. An older build can’t record evidence, so back up before downgrading.
- **Decisions** — price refreshes don’t mark portfolio answers stale, because the price date is shown. Fast mode skips the model comment. Reviews list recorded facts and give no advice.
- **Tests** — `Tests/VerifiedToolsPhase08Tests.swift` compares dashboard and chat over six date ranges and one account. It covers false numbers, stale and partial evidence, refusal, changed scope, expiry, cancellation, blocked SQL and the v9 to v10 upgrade. Full `swift test --build-system native` ran 164 tests in two parallel groups with 2 opt-in skips and no failures. The unsigned Debug Mac build, `git diff --check` and the secret scan passed. Consent, answer and evidence views were rendered with fictional data, including narrow and dark.
- **Live 9B check with fictional data** — calculated answers were right and wrong tool calls were repaired. It exposed three faults, now fixed and tested: a category in the grouping field, one month answered when two were asked for, and prompt text shown as a clarification.
- **Gaps** — clicking through the signed app and keyboard use are not checked. The 9B model often can’t answer averages or weekday patterns, and then asks a question or fails without inventing a number. Custom SQL can use different rules from the dashboard and is labeled. The number check is conservative and can drop a correct comment.
- **Manual check** — ask “How much did I spend last month?” and compare it with Dashboard → Last month. Ask “Should I buy a second property?”, try **Use current overview**, then ask again and try **Conduct full review**. Next eligible prompt is [09](PROMPTS.md#phase-09).

### 2026-12-21 · Phase 05 follow-up · Card and loan balances

- At the user's request, **Set balance…** now covers credit cards and loans, and can add them. The user enters what they owe as a positive number. Previously it offered only checking and savings, so the dashboard's missing-balance warning for a card could not be cleared there.
- The import screen asks once per new bank, card or loan account for today's balance. It is optional and saved in the same all-or-nothing write. A blank stays unknown and keeps the dashboard warning.
- `DatabaseManager.recordBalance` saves the dated observation and keeps `accounts.balance` in step with the newest entry up to today. Reconcile uses it too, so custom chat queries see the same balance. Investment accounts keep the value from their positions file. No migration.
- `CreditUnionBalanceView` is now `AccountBalanceView`. `Tests/AccountBalanceTests.swift` covers signs, overpayment, older and future entries, import and rollback on a bad amount. Full `swift test --build-system native` ran 169 tests in two parallel groups with 2 opt-in skips and no failures. The unsigned Debug Mac build and secret scan passed. Both screens were rendered with fictional data.
- Not checked: clicking through the running app. Credit limits, statement balances, minimum payments, due dates and interest rates are not tracked and have no phase yet. Next eligible prompt is still [09](PROMPTS.md#phase-09).

### 2026-12-21 · Phase 08 follow-up · Pay filed as spending

- The user saw “You spent -$5,700.00” for November. Two payroll deposits from the sample checking file had a category that counts as spending, so they became refunds. New categories defaulted to **Other spending** even for deposits.
- The category window now suggests **Income** for deposits, warns when a deposit will count as a refund, and offers similar rows filed the same way, not only unreviewed ones.
- `MisfiledDeposits` in `SpendingAnalysis.swift` flags deposits that read like pay, or the largest refund when refunds exceed purchases. Ask Shepherd and the dashboard show the same message, and the dashboard links to the rows. Totals still follow the category the user chose.
- `Tests/MisfiledIncomeTests.swift` covers this. The full suite ran 173 tests in two parallel groups with 2 opt-in skips and no failures. The unsigned Debug Mac build passed. The category window was rendered with fictional data. Not checked: the running app.

### 2026-12-21 · Phase 08 follow-up · Chat layout

- At the user's request, Ask Shepherd now reads like a modern chat. The composer stays at the bottom, questions appear as soon as they are sent, and answers show as plain text beside the Shepherd head. Model, mode and runtime settings moved into a menu and a popover.
- While the model works, the thread shows app-written steps and Shepherd’s calculated result. The model’s comment still appears only after `AnswerVerifier` accepts it, so there is no word-by-word streaming.
- `AnswerChart` draws bars from calculated figures for spending, comparisons, balances, runway and holdings. It draws nothing for mixed currencies, negative values, or questions about income or savings.
- The calculation, data and SQL open from one **Calculated by Shepherd** control beside Copy and Retry. Warnings about partial or old values stay visible, combined into one notice.
- Return sends and Shift-Return adds a line. Stop puts the question back unless a new draft was started. Suggested questions are sent on click.
- Fixed: a request refused before it started blocked later questions, and returning to the screen during a new chat’s first answer cancelled it.
- New tests are in `Tests/VerifiedToolsPhase08Tests.swift`. The full suite ran in three parallel groups with 2 opt-in skips and no failures, and the unsigned Debug Mac build passed. Welcome, answer, review, in-progress and failed views were rendered with fictional data, including dark and narrow. Not checked: the running app with a live model, and VoiceOver.

### 2026-12-21 · Phase 08 follow-up · Review detection

- The user asked about affording a second home and got a clarifying question instead of the review choice. The rules needed “buy”, “purchase” or “afford” before the home, and read only the latest message.
- `ReviewPolicy` now recognizes other ways of weighing a home purchase, and “overall finances”. Record lookups such as “How much did I spend on my second home last month?” are still answered directly.
- A follow-up such as “Would it affect my savings?” keeps the home or retirement topic from earlier questions in the same chat until the topic changes. It asks for its own approval. Earlier questions never grant one.
- `Tests/ReviewDetectionTests.swift` covers wording, everyday questions, follow-ups and approval. The full suite ran 183 tests with 2 opt-in skips and no failures, and the unsigned Debug Mac build passed.
- Not checked: the running app. Detection still uses wording rules, so unusual phrasing can be missed. A review lists recorded facts and does not model a purchase.

### 2026-12-21 · Phase 09 · Verified on branch phase-8 (uncommitted, on top of b54e0e3)

- **Changes** — `ChangeProposal` can describe only a category or a transfer flag. `ChangePlanner` builds the exact rows, old and new values, count and effect on totals from one snapshot. `DatabaseManager.applyProposal` checks that the preview is the one shown, the ledger revision and every row, then writes all rows or none. A second Apply, an older version and an unsaved preview are refused.
- **Chat** — clear requests are read by fixed rules without the model. Looser wording can reach the model, which may only describe a change. The merchant must exist and the new category must be in the user's own message. Dates or names Shepherd can't read stop the request and never widen it.
- **Undo and history** — undo restores category, review and transfer flags, and the category's earlier meaning. It refuses if a row changed later or belongs to a match approved in Reconcile. **Set category…** uses the same path, so it is recorded too. History is in Security.
- **Memory** — facts and merchant categories can be suggested, approved, edited, expired, removed or deleted. Only approved facts reach prompts, as data. Answers that used a memory are marked when it changes and are left out of later context. Merchant memories only suggest a preview on Transactions.
- **Source deletion** — deleting a chat removes its undecided previews and suggestions, and offers to delete approved memories that came from it. Applied changes stay in history without the link.
- **Schema** — migration `v11_memory_proposals` adds `change_proposals`, `memories`, `memory_state` and three `analyst_turns` columns. Existing chats are kept. The model's SQL can't read the new tables. Back up before downgrading.
- **Decisions** — a preview covers at most 500 rows. The preview compares any ledger change, so an unrelated edit also asks for **Update preview**. Clearing the ledger clears memories and history. Applying a change from chat never approves anything else.
- **Tests** — `Tests/ProposalsPhase09Tests.swift` covers approval, rejection, double application, stale previews, rollback, undo, relaunch, the v10 to v11 upgrade, conflicts, expiry, source deletion, and merchant, chat and model text trying to write. The full suite ran 204 tests in four parallel groups with 3 opt-in skips and no failures. The unsigned Debug Mac build, `git diff --check` and the worktree secret scan passed. Cards, the memory manager and history were rendered with fictional data, including dark and narrow.
- **Live 9B check with fictional data** — of two loosely worded requests, one became a correct preview and one got a clarifying question. Nothing was written. The second wording is now read without the model.
- **Gaps** — clicking through the signed app, keyboard use and VoiceOver are not checked. The suggestions sheet and memory editor were not rendered. Conflicts between facts are found by shared wording, so differently phrased ones can be missed. Rent, goals and other typed facts are plain text and don't change calculations.
- **Manual check** — ask “Categorize [a merchant] as Groceries”, reply “yes” and confirm nothing changed, then choose **Apply** and **Undo**. Say “Remember that I'm paid on the 15th”, save it, and find it in Security → Memory. Next eligible prompt is [10](PROMPTS.md#phase-10).

### 2026-12-21 · Phase 09 follow-up · Category review with local AI

- The user saw many rows marked “Needs review” with no way to review them, and asked for categories to come mainly from AI. The label was plain text. It also appeared on approved transfers and brokerage activity, which need no category.
- **Review categories…** in Transactions lists only rows that need a category, grouped by merchant and direction. `CategorySuggester` asks the installed local model in batches of 15 merchants. An earlier choice for the same merchant or a saved memory comes first. A toggle adds rows the bank categorized. Clicking “Needs review” on a row opens the category window.
- **Safety** — the model can only pick from known categories and only fills in the list. Money out can't be income. Deposits filed as spending, payments to people, checks and transfers the name doesn't support start unticked. **Apply** checks the ledger revision and every row, then writes all or nothing. Each category is a separate undoable entry in history. No migration.
- **Decision** — the user still approves with one click, because phase 09 allows no direct model writes. This list replaces the separate memory suggestions window. The unused `CategorizerService` was removed.
- **Tests** — `Tests/CategoryReviewTests.swift` covers which rows are listed, invalid and hostile names, unsure answers, stale lists, undo, batches and a missing model. The full suite ran 210 tests in four parallel groups with 4 opt-in skips and no failures. The unsigned Debug Mac build and secret scan passed. The screen was rendered with fictional data in light and dark.
- **Live 9B check with fictional merchants** — 16 of 17 were right in about 8 seconds. The miss was a payment to a person ticked as a transfer, which now starts unticked.
- Not checked: the running app, real merchant names, and large ledgers. Suggestions are kept only until Shepherd quits. Next eligible prompt is still [10](PROMPTS.md#phase-10).

### 2026-12-21 · Phase 10 · Verified on branch phase-8 (uncommitted, on top of f1440b8)

- **Behaviour** — “Why did my spending go up?” and similar questions now run an investigation instead of one comparison. Shepherd compares the periods, then breaks the largest changes down by merchant and looks for one-off purchases. The answer is written by the app from calculated figures. Example: “Most of the increase came from Home, up $900.00, all at Sofa World.” It also states what spending would have been without the one-off. If the question's direction is wrong, it says so. Unsettled transfers and uncategorized money are named as gaps.
- **Coordinator** — `Sources/AI/Investigation.swift`. Shepherd plans the first reads itself: the comparison, up to three categories covering 70% of the change, and the one-off check. In Balanced and Deep Analysis the model may then ask for one more read at a time, as JSON. The executor validates every request:
  - It refuses malformed arguments, repeats (compared by the dates and filters actually read), dates outside the compared periods plus three months, unfiltered transaction lists, and SQL on category or merchant questions.
  - Two misses in a row end the model's turn.
  - Keys the model adds, such as reasoning, are dropped and never stored or shown.
  - A model comment that guesses a cause (“because”, “probably”) is dropped.
- **One-offs** — new typed tool `one_offs` in `FinancialTools.swift`. A purchase counts when it is at least a fifth of the change and 5% of that period's spending, and either it is the only purchase at that merchant in the year before or it is three times any other purchase there. Refunds reduce it. With under four weeks of earlier history it reports that it can't tell.
- **Limits** — reads per answer default to 3, 8 and 16 by mode, editable as **Reads per answer** in model settings. The model's timeout now covers the whole investigation. Prompts are capped by the context setting. Stored rows are capped at 300 per answer, and unfiltered lists at 10.
- **Custom reads** — `LedgerAccess.investigation(LedgerWindow)` puts the model's SQL behind narrowed versions of `transactions`, `accounts` (no balance) and `categories`, limited to the investigation's days and accounts. The prefix is built from numbers and UUIDs only. Naming `main` is refused, and reading holdings asks for approval. Rows are capped at 50 and 16 KiB.
- **Approvals** — a request for balances or investments pauses the investigation with its findings shown and an **Allow once / Not now** card (`ReviewRequest.Trigger.step`, `ReviewScope.area`). Approval covers that one area for one continuation and is never saved. Declining keeps the answer and ends the investigation. Full-review questions still ask first, as in phase 08.
- **Stop and continue** — each finished step is reported to the session. **Stop** keeps verified steps as a saved answer. If nothing had finished, it puts the question back as before. **Continue** appears after a stop, the read limit, a timeout or an unreachable model. It updates the same turn with a fresh limit and skips finished reads. Continue is refused when the ledger changed (the turn shows the usual stale notice). A resumed run from another revision or day starts over and says so. A ledger change during a run stops it.
- **Evidence panel** — **Calculated by Shepherd** on an investigation lists each step with its calculation, figures, source transactions, any SQL, which steps the model asked for, unchecked steps and assumptions.
- **Schema** — migration `v12_investigations` adds `analyst_turns.investigation_json`. Older chats load unchanged. Back up before downgrading.
- **Tests** — `Tests/InvestigationsPhase10Tests.swift` (22 tests, one opt-in) covers:
  - the fictional spike: category, merchant and one-off
  - wrong premises, follow-ups and clarification
  - model steps, and that its reasoning isn't kept
  - malformed and repeated calls, and out-of-scope dates and lists
  - database-enforced SQL limits
  - step approval and denial
  - read limit, Continue without duplicate reads or turns, and relaunch
  - stale and changed ledgers, timeout, an unreachable model, and Stop with a late reply
  - the v11 to v12 upgrade, and screens in light, dark and narrow

  The full suite ran 232 tests in three parallel groups with 5 opt-in skips and no failures. Earlier tests passed unchanged. The unsigned Debug Mac build, `git diff --check` and the secret scan passed. With fictional data, the live `qwen3.5:9b` check answered both why-questions in 2–6 seconds, and the model added no steps.
- **Decisions** — investigations start only from spending questions. Income, net worth and portfolio “why” questions keep their single answers. The model never writes the answer's figures, only an optional checked comment. A one-off is a rule, not a judgement, so a yearly bill can be flagged, and the assumptions say so.
- **Gaps** — not checked: the signed running app, keyboard use and VoiceOver. Custom-read results appear in the evidence panel but aren't used in the answer text, because they can't be checked against the dashboard's rules. The analysis panel is inline, not a side panel.
- **Manual check** — with a month that has one large unusual purchase, ask “Why did my spending go up last month?”. Open **Calculated by Shepherd** and expand each step. Set **Reads per answer** to 2, ask again, then choose **Continue**. Ask again and press **Stop** while it shows “Deciding what to check next”. Next eligible prompt is [11](PROMPTS.md#phase-11).

### 2026-12-21 · Phase 10 follow-up · Which month cost the most

- The user asked “What month had the highest spending this year” and got the year's total instead. The router treated “month” as filler and answered a different question. The answer also led with a negative total caused by pay filed under Groceries.
- `spending` now has `group_by: month`. Questions such as “which month”, “each month”, “per month” and “monthly” rank every calendar month in the period, for spending or income. The default period is the past 12 months. The answer names the highest and lowest month, and the chart shows the months in calendar order.
- Months with nothing posted aren't ranked, and the answer says which ones were left out. If pay filed as spending distorts a month, the answer says the ranking may be wrong, names the month, and the chart is hidden.
- `testWhichMonthQuestionsRankEachMonth` covers routing, totals, empty months, order and the misfiled-pay warning. The full suite ran 233 tests in three parallel groups with 5 opt-in skips and no failures. The unsigned Debug Mac build passed.

### 2026-12-21 · Phase 10B · Verified on branch phase-8 (on top of b2e18a3)

- **Behaviour** — the selected model now writes every reply from what the app read. The router still picks the tool for questions it knows. Otherwise the model asks for one read at a time, or replies. Greetings, thanks and questions about Shepherd never load the ledger. Open questions read the overview, a comparison and, when asked what to look at, one-off purchases.
- **Loop** — `Sources/AI/ConversationService.swift`. Each read goes through the phase 10 executor: read limit, repeat check, ledger revision and area approvals. A read in another area pauses with **Allow once / Not now**, and the reply uses what was already read. Reaching the limit offers **Continue**. Full reviews still ask first.
- **Follow-ups** — `ConversationCue.swift` reads “is that normal?”, corrections and open questions with fixed rules. “Why?” after “which month was highest?” is about that month, and later questions stay on it. Two named categories are both read. New tool `typical` compares a month with the average of up to six earlier ones.
- **Checks** — `ReplyCheck.swift` and `AnswerVerifier.swift`. Every amount, percentage, count and date must be in the evidence and fit the month, category or merchant named with it. A change can't be stated as an amount spent, nor the usual amount as the actual one. Differences, shares and totals of two categories are allowed only when `DerivedFigures` calculated them. Replies are also refused for guessed reasons, claimed actions, links, a category nobody looked up, “nothing recorded” without evidence, and leaving out a misfiled deposit.
- **Fallback** — a failed reply is retried once with the specific problem. A second failure shows the template answer and a note. If the model stops responding, the template appears with its own note. Nothing is shown until it passes.
- **Brief answers** — a toggle in model settings, off by default, restores the phase 10 sentences for all models.
- **Schema** — migration `v13_reply_wording` adds `analyst_turns.reply_wording`. Older chats load unchanged. Back up before downgrading.
- **Tests** — `Tests/ConversationPhase10BTests.swift` (29 tests, one opt-in) covers the acceptance conversation in ten turns, every kind of refused claim, retry and fallback, names containing numbers and instructions, the read limit, approvals, stopping, a ledger change, custom reads, the v12 to v13 upgrade, and screens in light, dark and narrow. The full suite ran 262 tests in three parallel groups with 6 opt-in skips and no failures. The unsigned Debug Mac build, `git diff --check` and the secret scan passed.
- **Changed earlier tests** — the phase 08, 09, 10 and review-detection helpers now turn on Brief answers, because they assert the fixed sentences. Their assertions are unchanged.
- **Live 9B check with fictional data** — eleven turns on `qwen3.5:9b`, warm. Seconds per turn in the last run: greeting 0.4, “How am I doing?” 1.1, highest month 2.4, “Why?” 5.9, groceries 1.5, “Is that normal?” 2.2, correction 1.8, empty month 3.4, credit score 4.1, “Anything I should look at?” 2.8, thanks 0.6. Over earlier runs the slowest turn was 9.2. In the last run ten of eleven replies were the model's own and “Why?” used the template. Full runs during development had zero to two fallbacks each. One small date rule was fixed after the last run and is covered offline.
- **Decisions** — whole-dollar rounding is allowed from $100. Coarser rounding (“about $2,600”, “$2.6k”) and words like “half” are refused. A month with no records is never called $0.00.
- **Gaps** — statements without a number are checked only by patterns, so the 9B model can still word a true figure awkwardly or link facts loosely. Correct replies are sometimes refused and replaced. Not checked: the signed running app, keyboard use, VoiceOver, larger models and large real ledgers.
- **Manual check** — say “Hi”, then ask “How am I doing?”, “What month had the highest spending this year?”, “Why?”, “What about groceries?” and “No, I meant October”. Compare the amounts with **Calculated by Shepherd**. Turn on **Brief answers** and ask again. Next eligible prompt is [11](PROMPTS.md#phase-11).
