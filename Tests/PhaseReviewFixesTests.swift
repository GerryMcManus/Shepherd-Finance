import XCTest
@testable import LocalFinanceApp

/// Lets SwiftUI test files name the ledger type, which SwiftUI also calls Transaction.
typealias LedgerRow = Transaction

/// Regressions found reviewing phases 04–07.
final class PhaseReviewFixesTests: XCTestCase {
    private let policy = FinancialCalculationPolicy(timeZoneIdentifier: "America/Denver")
    private var now: Date { date(2026, 12, 21, hour: 18) }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        LedgerCalendar.gmt.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func flow(_ rows: [Transaction], _ account: Account, _ categories: [LedgerCategoryRecord] = []) -> CashFlowCurrencyResult {
        CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [account], transactions: rows, categories: categories),
            preset: .previousMonth, asOf: now, policy: policy
        ).singleCurrencyResult!
    }

    private func openDatabase() async throws -> DatabaseManager {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 7, count: 32))
        return db
    }

    private func importCSV(_ text: String, into account: Account, db: DatabaseManager) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: file) }
        try text.write(to: file, atomically: true, encoding: .utf8)
        let staged = try await db.stageTransactionImport(
            account: account, isNewAccount: true, parsed: BankCSVParser().parse(file, accountID: account.id),
            sourceType: "Bank", sourceName: "test.csv", fileFingerprint: "", signInterpretation: "")
        try await db.commitStagedImport(staged)
    }

    func testBankCategoriesReachDashboard() async throws {
        let db = try await openDatabase()
        let account = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 0)
        try await importCSV("""
            Date,Description,Category,Amount
            2026-11-02,Payroll,Income,4000
            2026-11-03,Landlord,Rent,-1200
            2026-11-05,Market,Groceries,-300
            2026-11-06,Mystery,,-10
            """, into: account, db: db)
        let snapshot = try await db.fetchFinancialSnapshot()
        let result = DashboardReport.build(snapshot: snapshot, dateOption: .previousMonth, asOf: now, policy: policy)
            .overview.cashFlow.singleCurrencyResult!
        XCTAssertEqual(result.income, 4_000)
        XCTAssertEqual(result.netExpenses, 1_500)
        XCTAssertEqual(result.savingsRate.percentage, Decimal(string: "62.5"))
        XCTAssertEqual(result.unclassified.outflows, 10)
    }

    func testSettingCategoriesClassifiesUncategorizedImport() async throws {
        let db = try await openDatabase()
        let account = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 0)
        let csv = "Date,Description,Amount\n2026-11-02,Client,2000\n2026-11-03,Vet,-80\n"
        try await importCSV(csv, into: account, db: db)
        let rows = try await db.fetchTransactions()
        try await db.setCategory("Side Work", group: .income, transactionIDs: Set(rows.filter { $0.amount > 0 }.map(\.id)))
        try await db.setCategory("Pets", group: .discretionary, transactionIDs: Set(rows.filter { $0.amount < 0 }.map(\.id)))
        var snapshot = try await db.fetchFinancialSnapshot()
        let result = flow(snapshot.transactions, account, snapshot.categories)
        XCTAssertEqual(result.income, 2_000)
        XCTAssertEqual(result.netExpenses, 80)
        XCTAssertTrue(snapshot.transactions.allSatisfy { !$0.needsReview })

        // One missing row rejects the whole change.
        do {
            try await db.setCategory("Travel", transactionIDs: Set(rows.map(\.id) + [UUID()]))
            XCTFail("Expected a missing row to fail")
        } catch {}
        snapshot = try await db.fetchFinancialSnapshot()
        XCTAssertFalse(snapshot.transactions.contains { $0.category == "Travel" })

        try await db.setCategory(nil, transactionIDs: Set(rows.map(\.id)))
        snapshot = try await db.fetchFinancialSnapshot()
        XCTAssertTrue(snapshot.transactions.allSatisfy { $0.category == nil && $0.needsReview })
    }

    func testReplacingRowKeepsReviewedCategory() async throws {
        let db = try await openDatabase()
        let account = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 0)
        try await db.save(accounts: [account])
        let old = Transaction(accountID: account.id, postedAt: date(2026, 11, 5), merchant: "Shop", amount: -10, sourceID: "a")
        try await db.save(transactions: [old])
        try await db.setCategory("Gifts", transactionIDs: [old.id])
        var incoming = old
        incoming.id = UUID(); incoming.amount = -12; incoming.category = "Shopping"
        var staged = try await db.stageTransactionImport(
            account: account, isNewAccount: false, parsed: [incoming], sourceType: "Bank",
            sourceName: "b.csv", fileFingerprint: "", signInterpretation: "")
        staged.conflicts[0].resolution = .replaceExisting
        try await db.commitStagedImport(staged)
        let row = try await db.fetchTransactions()[0]
        XCTAssertEqual(row.amount, -12)
        XCTAssertEqual(row.category, "Gifts")
    }

    func testImportedLabelsNeverMasqueradeAsRefundsOrSpending() {
        let account = Account(name: "Checking", institution: "CU", kind: .checking, balance: 0)
        func row(_ category: String, _ amount: Decimal, reviewed: Bool = false) -> Transaction {
            Transaction(accountID: account.id, postedAt: date(2026, 11, 5), merchant: "m", amount: amount,
                        category: category, needsReview: !reviewed)
        }
        XCTAssertEqual(flow([row("Direct Deposit", 4_000)], account).income, 4_000)
        let deposit = flow([row("Deposit", 4_000)], account)
        XCTAssertEqual(deposit.netExpenses, 0)
        XCTAssertEqual(deposit.unclassified.inflows, 4_000)
        for label in ["Transfer", "Credit Card Payments"] {
            let unreviewed = flow([row(label, -500)], account)
            XCTAssertEqual(unreviewed.netExpenses, 0, label)
            XCTAssertEqual(unreviewed.unclassified.outflows, 500, label)
            XCTAssertEqual(flow([row(label, -500, reviewed: true)], account).postedMovement.transferOutflows, 500, label)
        }
        XCTAssertEqual(flow([row("Groceries", 50)], account).identifiedRefunds, 50)
    }

    func testChartEndsOnHeadlineNetWorth() {
        let account = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 1_000)
        let observation = BalanceObservation(accountID: account.id, effectiveDate: date(2026, 11, 30), rawAmount: 1_000,
                                             accountKind: .checking, sourceKind: .manual, provenance: "")
        let row = Transaction(accountID: account.id, postedAt: date(2026, 12, 5), merchant: "Shop", amount: -400, category: "Shopping")
        let report = DashboardReport.build(
            snapshot: FinancialLedgerSnapshot(accounts: [account], transactions: [row], balanceObservations: [observation]),
            asOf: now, policy: policy)
        XCTAssertEqual(report.overview.recordedNetWorth.combinedNetWorth, 1_000)
        XCTAssertEqual(report.plottedHistoricalPoints.last?.combinedNetWorth, 1_000)
        XCTAssertEqual(report.movementsSinceRecordedBalances, 1)
    }

    func testRunwayFilterNeverCountsRetirementMoney() {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 6_000)
        let ira = Account(name: "IRA", institution: "Broker", kind: .retirement, balance: 90_000)
        let rows = [9, 10, 11].map {
            Transaction(accountID: checking.id, postedAt: date(2026, $0, 5), merchant: "Rent", amount: -1_500, category: "Rent")
        }
        let snapshot = FinancialLedgerSnapshot(accounts: [checking, ira], transactions: rows)
        func runway(_ option: DashboardAccountOption) -> RunwayResult {
            DashboardReport.build(snapshot: snapshot, accountOption: option, asOf: now, policy: policy).overview.emergencyRunway
        }
        XCTAssertEqual(runway(.allActive).runwayMonths, 4)
        XCTAssertEqual(runway(.account(checking.id)).runwayMonths, 4)
        for option in [DashboardAccountOption.kind(.retirement), .account(ira.id)] {
            XCTAssertNil(runway(option).runwayMonths)
            XCTAssertEqual(runway(option).unavailableReason, .missingEligibleAccounts)
        }
        let overview = FinancialMetricsService.overview(
            snapshot: snapshot, asOf: now, accountFilter: FinancialAccountFilter(accountKinds: [.retirement]), policy: policy)
        XCTAssertNil(overview.emergencyRunway.runwayMonths)
    }

    func testTransferLegBelongsToOneApproval() async throws {
        let db = try await openDatabase()
        let accounts = ["A", "B", "C"].map { Account(name: $0, institution: "Bank", kind: .checking, balance: 0) }
        try await db.save(accounts: accounts)
        let out = Transaction(accountID: accounts[0].id, postedAt: date(2026, 11, 5), merchant: "out", amount: -500)
        let first = Transaction(accountID: accounts[1].id, postedAt: date(2026, 11, 5), merchant: "one", amount: 500)
        let second = Transaction(accountID: accounts[2].id, postedAt: date(2026, 11, 6), merchant: "two", amount: 500)
        try await db.save(transactions: [out, first, second])
        let found = try await db.syncTransferCandidates()
        XCTAssertEqual(found.count, 2)
        let chosen = found.first { $0.inflowID == first.id }!, other = found.first { $0.inflowID == second.id }!
        try await db.resolveTransferCandidate(id: chosen.id, decision: .approved)
        do {
            try await db.resolveTransferCandidate(id: other.id, decision: .approved)
            XCTFail("A withdrawal cannot fund two approved transfers")
        } catch {}
        let settled = try await db.syncTransferCandidates()
        XCTAssertEqual(settled.map(\.id), [chosen.id])
        try await db.resolveTransferCandidate(id: chosen.id, decision: .pendingReview)
        let reopened = try await db.syncTransferCandidates()
        XCTAssertEqual(reopened.count, 2)
        let rows = try await db.fetchTransactions()
        XCTAssertTrue(rows.allSatisfy { !$0.isTransfer })
    }

    func testMatchedAndFlaggedTransfersNeedNoReview() {
        let a = Account(name: "A", institution: "Bank", kind: .checking, balance: 0)
        let b = Account(name: "B", institution: "Bank", kind: .savings, balance: 0)
        let out = Transaction(accountID: a.id, postedAt: date(2026, 11, 5), merchant: "Transfer", amount: -500, isTransfer: true)
        let into = Transaction(accountID: b.id, postedAt: date(2026, 11, 5), merchant: "Transfer", amount: 500, isTransfer: true)
        let alone = TransferCandidateDetector.detect(accounts: [a, b], transactions: [out])
        XCTAssertEqual(alone.map(\.kind), [.missingLeg])
        // The counterpart arrives, so the open one-sided notice goes away.
        let pair = TransferCandidateDetector.detect(accounts: [a, b], transactions: [out, into], existingDecisions: alone)
        XCTAssertEqual(pair.map(\.kind), [.internalTransfer])
        XCTAssertEqual(TransferCandidateDetector.summarizeUnresolved(candidates: pair, transactions: [out, into]).pendingReviewCount, 0)
    }

    func testEveningBalanceExcludesNextDayPosting() {
        let account = Account(name: "A", institution: "Bank", kind: .checking, balance: 0)
        func observation(_ day: Date) -> BalanceObservation {
            BalanceObservation(accountID: account.id, effectiveDate: day, rawAmount: 1_000, accountKind: .checking, sourceKind: .manual, provenance: "")
        }
        // 03:00 UTC on the 22nd is the evening of the 21st in Denver.
        let report = BalanceReconciliationEngine.reconcile(
            account: account, observations: [observation(date(2026, 11, 30)), observation(date(2026, 12, 22, hour: 3))],
            postedTransactions: [Transaction(accountID: account.id, postedAt: date(2026, 12, 22), merchant: "Next day", amount: -50)],
            pendingTransactions: [], calendar: policy.calendar)
        XCTAssertEqual(report.intervals.map(\.discrepancy), [0])
        XCTAssertEqual(report.unreconciledAfterClosingCount, 1)
    }

    private func scopes(_ questions: [String], now: Date? = nil) -> [ConversationScope] {
        var prior: ConversationScope?
        return questions.enumerated().map { index, question in
            let scope = ConversationScopeResolver.resolve(
                question: question, priorScope: prior, hasPriorTurns: index > 0, now: now ?? self.now).scope
            prior = scope
            return scope
        }
    }

    func testNewQuestionDropsOldFilters() {
        let result = scopes(["What did I spend on groceries in November 2026?", "What is my checking balance?",
                             "What did I spend last year?", "Which holdings are largest?"])
        XCTAssertNil(result[1].category)
        XCTAssertNil(result[1].period)
        XCTAssertEqual(result[1].accountName, "Checking")
        XCTAssertNil(result[2].category)
        XCTAssertNil(result[2].accountName)
        XCTAssertEqual(result[2].period?.label, "2025")
        XCTAssertEqual(result[3].summaryLines, ["Topic: holdings"])
        XCTAssertEqual(scopes(["What did I spend in November?", "What did I spend in the last 30 days?"])[1].period?.window, .trailing30Days)
        // Dates the resolver can't express are left out, never replaced with old ones.
        XCTAssertNil(scopes(["What did I spend in November?", "What did I spend last week?"])[1].period)
    }

    func testFollowUpsKeepFilters() {
        let result = scopes(["What did I spend on groceries in November 2026?", "And October?", "Compare those"])
        XCTAssertEqual(result[1].category, "groceries")
        XCTAssertEqual(result[1].period?.label, "October 2026")
        XCTAssertTrue(result[2].isComparison)
        XCTAssertEqual(result[2].category, "groceries")
        XCTAssertEqual(result[2].previousPeriod?.label, "November 2026")
        let restated = scopes(["Groceries spending in November 2026", "How much did I spend on groceries in October?", "Compare those"])
        XCTAssertEqual(restated[2].previousPeriod?.label, "November 2026")
        XCTAssertEqual(restated[2].period?.label, "October 2026")
    }

    func testMonthsAndNamedComparisons() {
        XCTAssertEqual(scopes(["What did I spend in November?"], now: date(2027, 1, 10))[0].period?.label, "November 2026")
        XCTAssertNil(scopes(["May I see my balances?"])[0].period)
        XCTAssertEqual(scopes(["What did I spend in May?"])[0].period?.label, "May 2026")
        let named = scopes(["Compare October and November spending"])[0]
        XCTAssertTrue(named.isComparison)
        XCTAssertEqual([named.previousPeriod?.label, named.period?.label], ["October 2026", "November 2026"])
        let relative = scopes(["Is spending this month higher vs last month?"])[0]
        XCTAssertEqual([relative.previousPeriod?.label, relative.period?.label], ["November 2026", "December 2026"])
    }

    func testRetryingOlderTurnKeepsLatestThreadScope() async throws {
        let db = try await openDatabase()
        let turnScopes = scopes(["Groceries spending in November 2026", "And October?"])
        let thread = ConversationThread(id: UUID(), title: "T", createdAt: now, updatedAt: now)
        try await db.saveConversationThread(thread)
        let turns = turnScopes.enumerated().map { index, scope in
            ConversationTurn(id: UUID(), threadID: thread.id, sequence: index, question: "q", answer: "a", status: .completed,
                             model: "m", mode: .balanced, sql: "", rows: [], truncated: false, scope: scope,
                             ledgerRevision: 1, createdAt: now, updatedAt: now)
        }
        for turn in turns + [turns[0]] { try await db.saveConversationTurn(turn) }
        let saved = try await db.fetchConversationThreads()
        XCTAssertEqual(saved.first?.scope, turnScopes[1])
    }
}
