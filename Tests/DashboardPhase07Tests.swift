import XCTest
@testable import LocalFinanceApp

final class DashboardPhase07Tests: XCTestCase {
    private var gmt: Calendar { LedgerCalendar.gmt }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        gmt.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    func testReferenceMonthEveryDisplayedTotalMatchesUnderlyingDrillDownRowsAndSwitchesFilters() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 4_000)
        let brokerage = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 3_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)
        let inactive = Account(name: "Old Card", institution: "Bank", kind: .creditCard, balance: -50, isActive: false)

        let obs = [
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 10, 31, hour: 23, minute: 59, second: 59), rawAmount: 1_500, accountKind: .checking, sourceKind: .statementImport, provenance: "Oct"),
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 2_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Nov"),
            BalanceObservation(accountID: savings.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 4_000, accountKind: .savings, sourceKind: .statementImport, provenance: "Nov"),
            BalanceObservation(accountID: brokerage.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 3_000, accountKind: .brokerage, sourceKind: .brokerageSnapshot, provenance: "Nov"),
            BalanceObservation(accountID: card.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 1_000, accountKind: .creditCard, debtConvention: .positiveMeansDebt, sourceKind: .statementImport, provenance: "Nov")
        ]

        // 3 prior complete months (Aug, Sep, Oct) at 1,500 essentials + Nov reference month.
        var txs: [Transaction] = []
        for month in [8, 9, 10] {
            txs.append(Transaction(accountID: checking.id, postedAt: utcDate(2026, month, 1), merchant: "Rent", amount: -1_200, category: "Rent"))
            txs.append(Transaction(accountID: card.id, postedAt: utcDate(2026, month, 10), merchant: "Groceries", amount: -300, category: "Groceries"))
        }
        let novTransactions = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Employer Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "Oakridge Rent", amount: -1_200, category: "Rent"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Green Market", amount: -300, category: "Groceries"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 8), merchant: "Green Market Refund", amount: 50, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 12), merchant: "Transfer Out", amount: -500, isTransfer: true),
            Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 12), merchant: "Transfer In", amount: 500, isTransfer: true),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Card Autopay", amount: -300, isTransfer: true),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 15), merchant: "Payment Thank You", amount: 300, isTransfer: true)
        ]
        txs.append(contentsOf: novTransactions)

        let pending = [
            PendingTransaction(accountID: card.id, day: utcDate(2026, 11, 29), merchant: "Pending Cafe", amount: -40, sourceID: "p-40")
        ]

        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking, savings, brokerage, card, inactive],
            transactions: txs,
            pendingTransactions: pending,
            balanceObservations: obs
        )

        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        // Reference month via .previousMonth when "today" is Dec 21, 2026.
        let report = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .previousMonth,
            accountOption: .allActive,
            asOf: utcDate(2026, 12, 21),
            policy: policy
        )

        XCTAssertTrue(report.hasAnyData)
        XCTAssertEqual(report.overview.recordedNetWorth.combinedNetWorth, 8_000)
        XCTAssertEqual(report.overview.recordedNetWorth.excludedInactiveAccounts.map(\.id), [inactive.id])
        XCTAssertTrue(report.balanceExceptions.contains { $0.code == "inactive_nonzero_balance" })

        let novFlow = try XCTUnwrap(report.overview.cashFlow.singleCurrencyResult)
        XCTAssertEqual(novFlow.income, 4_000)
        XCTAssertEqual(novFlow.grossExpenses, 1_500)
        XCTAssertEqual(novFlow.identifiedRefunds, 50)
        XCTAssertEqual(novFlow.netExpenses, 1_450)
        XCTAssertEqual(novFlow.operatingSurplus, 2_550)
        XCTAssertEqual(novFlow.savingsRate.percentage, Decimal(string: "63.75")!)
        XCTAssertEqual(novFlow.pending.pendingOutflows, 40)
        // Runway as of Dec 21 averages Sep (1,500), Oct (1,500), and Nov (1,450 net after the 50 refund).
        XCTAssertEqual(report.overview.emergencyRunway.averageMonthlyEssentialExpenses, Decimal(4_450) / Decimal(3))
        XCTAssertEqual(report.overview.emergencyRunway.runwayMonths, Decimal(6_000) / (Decimal(4_450) / Decimal(3)))
        XCTAssertEqual(report.overview.emergencyRunway.runwayMonthsRounded, 4)

        // With 3 complete months before Nov 30 (Aug, Sep, Oct each at 1,500 essentials), runway is exactly 4 months.
        let novEndReport = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .currentMonthToDate,
            accountOption: .allActive,
            asOf: utcDate(2026, 11, 30),
            policy: policy
        )
        XCTAssertEqual(novEndReport.overview.emergencyRunway.runwayMonths, 4)

        // Verify EVERY displayed total reconciles row-for-row against underlying transactions!
        let incomeDrill = report.drillDown(for: .income)
        XCTAssertEqual(incomeDrill.rows.count, 1)
        XCTAssertEqual(incomeDrill.displayMagnitudeOrNet, novFlow.income)

        let grossDrill = report.drillDown(for: .grossExpenses)
        XCTAssertEqual(grossDrill.rows.count, 2)
        XCTAssertEqual(grossDrill.displayMagnitudeOrNet, novFlow.grossExpenses)

        let refundDrill = report.drillDown(for: .refunds)
        XCTAssertEqual(refundDrill.rows.count, 1)
        XCTAssertEqual(refundDrill.displayMagnitudeOrNet, novFlow.identifiedRefunds)

        let groceriesDrill = report.drillDown(for: .category("Groceries"))
        XCTAssertEqual(groceriesDrill.rows.count, 2) // -300 and +50
        XCTAssertEqual(groceriesDrill.displayMagnitudeOrNet, 250)

        let rentDrill = report.drillDown(for: .category("Rent"))
        XCTAssertEqual(rentDrill.rows.count, 1)
        XCTAssertEqual(rentDrill.displayMagnitudeOrNet, 1_200)

        let transfersDrill = report.drillDown(for: .transfers)
        XCTAssertEqual(transfersDrill.rows.count, 4)
        XCTAssertEqual(transfersDrill.signedTransactionSum, 0)

        let allPostedDrill = report.drillDown(for: .allPosted)
        XCTAssertEqual(allPostedDrill.rows.count, 8)
        XCTAssertEqual(allPostedDrill.signedTransactionSum, novFlow.postedMovement.totalNetMovement)

        // Monthly series includes Aug, Sep, Oct, Nov (with Nov matching 4,000 / 1,450).
        let novChartPoint = try XCTUnwrap(report.monthlySeries.first { $0.month == LedgerYearMonth(year: 2026, month: 11) })
        XCTAssertEqual(novChartPoint.income, 4_000)
        XCTAssertEqual(novChartPoint.netExpenses, 1_450)

        // Historical net worth series includes Oct 31 (partial, 1,500) and Nov 30 (complete, 8,000).
        let octPt = try XCTUnwrap(report.plottedHistoricalPoints.first { $0.day == LedgerDay(year: 2026, month: 10, day: 31) })
        XCTAssertFalse(octPt.isComplete)
        XCTAssertEqual(octPt.combinedNetWorth, 1_500)
        let novPt = try XCTUnwrap(report.plottedHistoricalPoints.first { $0.day == LedgerDay(year: 2026, month: 11, day: 30) })
        XCTAssertTrue(novPt.isComplete)
        XCTAssertEqual(novPt.combinedNetWorth, 8_000)

        // Switch account filter to Card only -> Net Worth -1,000, Net Expenses 250, Pending 40.
        let cardReport = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .previousMonth,
            accountOption: .account(card.id),
            asOf: utcDate(2026, 12, 21),
            policy: policy
        )
        XCTAssertEqual(cardReport.overview.recordedNetWorth.combinedNetWorth, -1_000)
        XCTAssertEqual(cardReport.overview.cashFlow.singleCurrencyResult?.netExpenses, 250)
        XCTAssertEqual(cardReport.overview.cashFlow.singleCurrencyResult?.pending.pendingOutflows, 40)

        // Switch date option to invalid custom range -> scope invalid, validation message surfaced.
        let invalidCustom = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .custom,
            customStart: LedgerDay(year: 2026, month: 11, day: 20),
            customEnd: LedgerDay(year: 2026, month: 11, day: 10),
            accountOption: .allActive,
            asOf: utcDate(2026, 12, 21),
            policy: policy
        )
        XCTAssertFalse(invalidCustom.scope.isValid)
        XCTAssertNotNil(invalidCustom.scope.validationMessage)
    }

    func testSparseHistoryMissingBalancesAndPartialMonthDashboardReport() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 3_000)
        let tx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 5), merchant: "Nov Market", amount: -100, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 25), merchant: "Nov Late", amount: -500, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 12, 10), merchant: "Dec Market", amount: -150, category: "Groceries")
        ]
        let snapshot = FinancialLedgerSnapshot(accounts: [checking], transactions: tx)
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // No dated balance observations -> historical chart has 0 plotted points and explains why.
        let report = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .currentMonthToDate,
            accountOption: .allActive,
            asOf: utcDate(2026, 12, 15),
            policy: policy
        )
        XCTAssertTrue(report.scope.isPartial)
        XCTAssertEqual(report.scope.elapsedDays, 15)
        XCTAssertEqual(report.overview.cashFlow.comparison?.netExpenses?.current, 150)
        XCTAssertEqual(report.overview.cashFlow.comparison?.netExpenses?.baseline, 100) // Nov 1..15 only (excludes Nov 25)
        XCTAssertTrue(report.plottedHistoricalPoints.isEmpty)
        XCTAssertNotNil(report.historicalSeriesNote)
        XCTAssertTrue(report.balanceExceptions.contains { $0.code == "missing_observation_fallback" })
    }

    func testEncryptedDatabaseSnapshotDrivesDashboardReport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 71, count: 32))

        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 6_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)
        try await db.save(accounts: [checking, card])
        try await db.saveBalanceObservation(BalanceObservation(
            accountID: checking.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
            rawAmount: 6_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Nov"
        ))
        try await db.saveBalanceObservation(BalanceObservation(
            accountID: card.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
            rawAmount: 1_000, accountKind: .creditCard, debtConvention: .positiveMeansDebt, sourceKind: .statementImport, provenance: "Nov"
        ))
        try await db.save(transactions: [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "Rent", amount: -1_200, category: "Rent"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Groceries", amount: -300, category: "Groceries"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 8), merchant: "Groceries Refund", amount: 50, category: "Groceries")
        ])

        let snapshot = try await db.fetchFinancialSnapshot()
        let report = DashboardReport.build(
            snapshot: snapshot,
            dateOption: .previousMonth,
            accountOption: .allActive,
            asOf: utcDate(2026, 12, 21),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(report.overview.recordedNetWorth.combinedNetWorth, 5_000)
        XCTAssertEqual(report.overview.cashFlow.singleCurrencyResult?.operatingSurplus, 2_550)
        XCTAssertEqual(report.drillDown(for: .category("Groceries")).displayMagnitudeOrNet, 250)
    }
}
