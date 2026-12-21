# Shepherd • Implementation record

[Roadmap](ROADMAP.md) · [Spec](SPEC.md) · [Prompts](PROMPTS.md)

**Next chat** — [08 · Verified financial tools and review consent](PROMPTS.md#phase-08). Phases 01–07 are verified, with review fixes to 04–07 recorded below. Before starting, do the manual app check in the last entry. Start Phase 08 by adding typed financial tools routed through `Sources/Finance/` services and enforcing the full-review consent gate across tools and SQL.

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
| [08](PROMPTS.md#phase-08) | Verified financial tools and review consent | Planned | — |
| [09](PROMPTS.md#phase-09) | Approved memory and change proposals | Planned | — |
| [10](PROMPTS.md#phase-10) | Multi-step investigations | Planned | — |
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
