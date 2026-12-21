import XCTest
import GRDB
@testable import LocalFinanceApp

final class FinancialCalculationsPhase06Tests: XCTestCase {
    private var gmt: Calendar { LedgerCalendar.gmt }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        gmt.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func localDate(
        timeZoneIdentifier: String,
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 12,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZoneIdentifier)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    // MARK: - SPEC Section 2 Reference Fixtures

    func testSpecReferenceOperatingCashFlowPendingAndSavingsRateFixture() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 9_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 0)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)

        let transactions = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Example Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "Oakridge Rent", amount: -1_200, category: "Rent"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Green Market", amount: -300, category: "Groceries"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 8), merchant: "Green Market Refund", amount: 50, category: "Groceries"),
            // Confirmed owned-account transfer of 500 (2 legs)
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 10), merchant: "Transfer to Savings", amount: -500, isTransfer: true),
            Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 10), merchant: "Transfer from Checking", amount: 500, isTransfer: true),
            // Confirmed card payment of 300 (2 legs)
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Card Autopay", amount: -300, isTransfer: true),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 15), merchant: "Payment Thank You", amount: 300, isTransfer: true)
        ]

        let pending = [
            PendingTransaction(accountID: card.id, day: utcDate(2026, 11, 28), merchant: "Pending Corner Shop", amount: -40, sourceID: "pending-40")
        ]

        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking, savings, card],
            transactions: transactions,
            pendingTransactions: pending
        )

        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        let result = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30, hour: 18),
            policy: policy
        )

        let usd = try XCTUnwrap(result.singleCurrencyResult)
        XCTAssertEqual(usd.currency, .code("USD"))
        XCTAssertEqual(usd.income, 4_000)
        XCTAssertEqual(usd.grossExpenses, 1_500)
        XCTAssertEqual(usd.identifiedRefunds, 50)
        XCTAssertEqual(usd.netExpenses, 1_450)
        XCTAssertEqual(usd.operatingSurplus, 2_550)
        XCTAssertEqual(usd.savingsRate.rate, Decimal(string: "0.6375")!)
        XCTAssertEqual(usd.savingsRate.percentage, Decimal(string: "63.75")!)
        XCTAssertEqual(usd.pending.pendingOutflows, 40)
        XCTAssertEqual(usd.grossSpendingIncludingPending, 1_540)

        let groceries = try XCTUnwrap(usd.categoryTotals.first { $0.category == "Groceries" })
        XCTAssertEqual(groceries.grossExpenses, 300)
        XCTAssertEqual(groceries.refunds, 50)
        XCTAssertEqual(groceries.netExpenses, 250)

        let rent = try XCTUnwrap(usd.categoryTotals.first { $0.category == "Rent" })
        XCTAssertEqual(rent.grossExpenses, 1_200)
        XCTAssertEqual(rent.netExpenses, 1_200)

        // Total posted movement across all owned accounts equals operating net + transfer net (0) + financing + trades + unclassified.
        XCTAssertEqual(usd.postedMovement.totalNetMovement, 2_550)
        XCTAssertEqual(usd.postedMovement.transferInflows, 800)
        XCTAssertEqual(usd.postedMovement.transferOutflows, 800)
        XCTAssertEqual(
            usd.postedMovement.operatingNet + usd.postedMovement.transferNet
                + usd.postedMovement.financingNet + usd.postedMovement.assetTradeNet
                + usd.postedMovement.unclassifiedNet,
            usd.postedMovement.totalNetMovement
        )

        // Filtering to Checking alone includes Checking's transfer outflows in Checking's posted movement while keeping operating surplus scoped.
        let checkingOnly = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30, hour: 18),
            filter: FinancialAccountFilter(accountIDs: [checking.id], includeInactive: true),
            policy: policy
        )
        let checkingUSD = try XCTUnwrap(checkingOnly.singleCurrencyResult)
        XCTAssertEqual(checkingUSD.postedMovement.transferOutflows, 800)
        XCTAssertEqual(checkingUSD.postedMovement.totalNetMovement, 2_000) // 4000 - 1200 - 500 - 300
    }

    func testSpecReferenceBalanceNetWorthAndNoHoldingsDoubleCountFixture() {
        let cash = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 9_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)
        let brokerage = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 5_000)

        let obs = [
            BalanceObservation(
                accountID: cash.id,
                effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
                rawAmount: 9_000,
                accountKind: .checking,
                debtConvention: .signed,
                sourceKind: .statementImport,
                provenance: "Nov stmt"
            ),
            BalanceObservation(
                accountID: card.id,
                effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
                rawAmount: 1_000,
                accountKind: .creditCard,
                debtConvention: .positiveMeansDebt,
                sourceKind: .statementImport,
                provenance: "Nov card stmt"
            )
        ]

        // 9,000 cash and 1,000 owed -> 8,000 net worth
        let baseSnapshot = FinancialLedgerSnapshot(accounts: [cash, card], balanceObservations: obs)
        let baseResult = NetWorthCalculator.recordedNetWorth(
            snapshot: baseSnapshot,
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(baseResult.combinedAssetsTotal, 9_000)
        XCTAssertEqual(baseResult.combinedLiabilitiesOwed, 1_000)
        XCTAssertEqual(baseResult.combinedNetWorth, 8_000)

        // Signed debt must never be negated twice.
        let signedObs = [
            obs[0],
            BalanceObservation(
                accountID: card.id,
                effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
                rawAmount: -1_000,
                accountKind: .creditCard,
                debtConvention: .signed,
                sourceKind: .manual,
                provenance: "Manual signed"
            )
        ]
        let signedResult = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [cash, card], balanceObservations: signedObs),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(signedResult.combinedNetWorth, 8_000)

        // Holdings on a brokerage account must never be added on top of the brokerage account balance.
        let holding = Holding(accountID: brokerage.id, symbol: "VTI", name: "Total Market", quantity: 20, costBasis: 4_000, marketPrice: 250, currentValue: 5_000)
        let brokObs = obs + [
            BalanceObservation(
                accountID: brokerage.id,
                effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
                rawAmount: 5_000,
                accountKind: .brokerage,
                debtConvention: .signed,
                sourceKind: .brokerageSnapshot,
                provenance: "Positions"
            )
        ]
        let withBrokerage = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [cash, card, brokerage], balanceObservations: brokObs, holdings: [holding]),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(withBrokerage.combinedNetWorth, 13_000) // 9,000 + 5,000 - 1,000 (not 18,000!)
        XCTAssertEqual(withBrokerage.holdingsNotAddedValueByCurrency["USD"], 5_000)
    }

    func testSpecReferenceEmergencyRunwayFixtureAndEditableScope() {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 4_000)
        let retirement = Account(name: "IRA", institution: "Brokerage", kind: .retirement, balance: 50_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -500)

        let observations = [
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 12, 1), rawAmount: 2_000, accountKind: .checking, sourceKind: .manual, provenance: "Current"),
            BalanceObservation(accountID: savings.id, effectiveDate: utcDate(2026, 12, 1), rawAmount: 4_000, accountKind: .savings, sourceKind: .manual, provenance: "Current"),
            BalanceObservation(accountID: retirement.id, effectiveDate: utcDate(2026, 12, 1), rawAmount: 50_000, accountKind: .retirement, sourceKind: .brokerageSnapshot, provenance: "IRA")
        ]

        // Three complete months (Sep, Oct, Nov 2026), each with 1,500 essential expenses + non-essential dining.
        var transactions: [Transaction] = []
        for month in [9, 10, 11] {
            transactions.append(Transaction(accountID: checking.id, postedAt: utcDate(2026, month, 1), merchant: "Landlord", amount: -1_200, category: "Rent"))
            transactions.append(Transaction(accountID: card.id, postedAt: utcDate(2026, month, 10), merchant: "Market", amount: -300, category: "Groceries"))
            transactions.append(Transaction(accountID: card.id, postedAt: utcDate(2026, month, 15), merchant: "Cafe", amount: -200, category: "Dining"))
        }

        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking, savings, retirement, card],
            transactions: transactions,
            balanceObservations: observations
        )
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        let runway = RunwayCalculator.calculate(
            snapshot: snapshot,
            asOf: utcDate(2026, 12, 15),
            policy: policy
        )

        XCTAssertTrue(runway.isAvailable)
        XCTAssertEqual(runway.eligibleLiquidCash, 6_000)
        XCTAssertEqual(runway.averageMonthlyEssentialExpenses, 1_500)
        XCTAssertEqual(runway.runwayMonths, 4)
        XCTAssertEqual(runway.windowMonths, [
            LedgerYearMonth(year: 2026, month: 9)!,
            LedgerYearMonth(year: 2026, month: 10)!,
            LedgerYearMonth(year: 2026, month: 11)!
        ])

        // Editable essential categories: remove Groceries so essentials = 1,200/month -> 6,000 / 1,200 = 5 months.
        var editedPolicy = policy
        editedPolicy.essentialCategories = ["rent"]
        let editedRunway = RunwayCalculator.calculate(
            snapshot: snapshot,
            asOf: utcDate(2026, 12, 15),
            policy: editedPolicy
        )
        XCTAssertEqual(editedRunway.averageMonthlyEssentialExpenses, 1_200)
        XCTAssertEqual(editedRunway.runwayMonths, 5)
    }

    // MARK: - Acceptance Edge Cases

    func testZeroIncomeAndNegativeSavings() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 3_000)
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // 1. Zero income with expenses
        let zeroIncomeTx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 1), merchant: "Rent", amount: -1_450, category: "Rent")
        ]
        let zeroResult = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: zeroIncomeTx),
            preset: .month(year: 2026, month: 10),
            asOf: utcDate(2026, 10, 31),
            policy: policy
        )
        let zeroUSD = try XCTUnwrap(zeroResult.singleCurrencyResult)
        XCTAssertEqual(zeroUSD.income, 0)
        XCTAssertEqual(zeroUSD.netExpenses, 1_450)
        XCTAssertEqual(zeroUSD.operatingSurplus, -1_450)
        XCTAssertFalse(zeroUSD.savingsRate.isAvailable)
        XCTAssertEqual(zeroUSD.savingsRate.unavailableReason, .nonPositiveIncome(income: 0))

        // 2. Negative savings with positive income (2,000 income, 2,500 expenses -> -500 surplus, -25% rate)
        let negativeSavingsTx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 1), merchant: "Pay", amount: 2_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 5), merchant: "Rent", amount: -2_500, category: "Rent")
        ]
        let negResult = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: negativeSavingsTx),
            preset: .month(year: 2026, month: 10),
            asOf: utcDate(2026, 10, 31),
            policy: policy
        )
        let negUSD = try XCTUnwrap(negResult.singleCurrencyResult)
        XCTAssertEqual(negUSD.operatingSurplus, -500)
        XCTAssertEqual(negUSD.savingsRate.rate, Decimal(string: "-0.25")!)
        XCTAssertEqual(negUSD.savingsRate.percentage, -25)
    }

    func testMissingCoverageAcrossHistoricalNetWorthCashFlowAndRunway() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 9_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 5_000)
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // Savings only has an observation on Nov 30, none on Oct 31 -> must NEVER project 5,000 back to Oct 31!
        let obs = [
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 10, 31, hour: 23, minute: 59, second: 59), rawAmount: 4_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Oct"),
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 4_500, accountKind: .checking, sourceKind: .statementImport, provenance: "Nov"),
            BalanceObservation(accountID: savings.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 5_000, accountKind: .savings, sourceKind: .statementImport, provenance: "Nov")
        ]
        let tx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Payroll", amount: 2_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 20), merchant: "Rent", amount: -1_500, category: "Rent")
        ]

        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking, savings],
            transactions: tx,
            balanceObservations: obs,
            accountCoverage: [
                savings.id: AccountCoverageExpectation(
                    accountID: savings.id,
                    coveredFrom: LedgerDay(year: 2026, month: 11, day: 15),
                    coveredThrough: LedgerDay(year: 2026, month: 11, day: 30),
                    note: "Savings statement starts Nov 15"
                )
            ]
        )

        let history = NetWorthCalculator.historicalNetWorth(
            snapshot: snapshot,
            dates: [
                LedgerDay(year: 2026, month: 10, day: 31)!,
                LedgerDay(year: 2026, month: 11, day: 15)!,
                LedgerDay(year: 2026, month: 11, day: 30)!
            ],
            policy: policy
        )
        XCTAssertFalse(history.allRequestedPointsComplete)
        // Recorded net worth for a past asOf date relative to referenceNow also refuses Account.balance fallback when observations are missing.
        let pastRecorded = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [savings]),
            asOf: utcDate(2026, 10, 31),
            referenceNow: utcDate(2026, 12, 1),
            policy: policy
        )
        XCTAssertNil(pastRecorded.combinedNetWorth)
        XCTAssertEqual(pastRecorded.coverage.completeness, .missing)
        XCTAssertEqual(pastRecorded.coverage.missingAccountIDs, [savings.id])
        // Oct 31: Savings missing -> known net worth is 4,000 only.
        XCTAssertEqual(history.points[0].missingAccountIDs, [savings.id])
        XCTAssertEqual(history.points[0].combinedNetWorth, 4_000)
        XCTAssertFalse(history.points[0].isComplete)
        // Nov 15: Checking derived from reconciled movement (4,000 + 2,000 = 6,000), Savings still missing.
        XCTAssertEqual(history.points[1].derivedAccountIDs, [checking.id])
        XCTAssertEqual(history.points[1].missingAccountIDs, [savings.id])
        XCTAssertEqual(history.points[1].combinedNetWorth, 6_000)
        // Nov 30: Both observed -> complete 9,500.
        XCTAssertTrue(history.points[2].isComplete)
        XCTAssertEqual(history.points[2].combinedNetWorth, 9_500)

        // Cash flow in Nov flags Savings' partial statement coverage and blocks savings rate.
        let flow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: policy
        )
        XCTAssertEqual(flow.coverage.completeness, .partial)
        XCTAssertEqual(flow.coverage.missingAccountIDs, [savings.id])
        XCTAssertFalse(flow.singleCurrencyResult?.savingsRate.isAvailable ?? true)

        // Runway requires 3 complete months; here Sep and Oct lack coverage -> missingHistory.
        let runway = RunwayCalculator.calculate(
            snapshot: snapshot,
            asOf: utcDate(2026, 12, 5),
            policy: policy
        )
        XCTAssertFalse(runway.isAvailable)
        if case .missingHistory(let missing, let required) = runway.unavailableReason {
            XCTAssertEqual(required, 3)
            XCTAssertEqual(missing.count, 3) // Sep & Oct have no tx; Nov has Savings coverage gap
        } else {
            XCTFail("Expected missingHistory reason, got \(String(describing: runway.unavailableReason))")
        }

        // Unknown essentials: 3 complete months of unclassified outflows with no essential spend -> unknownEssentials.
        let unclassifiedMonths = [9, 10, 11].map {
            Transaction(accountID: checking.id, postedAt: utcDate(2026, $0, 5), merchant: "Unlabeled", amount: -900, category: nil)
        }
        let unknownEssentialsRunway = RunwayCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(
                accounts: [checking],
                transactions: unclassifiedMonths,
                balanceObservations: [obs[1]]
            ),
            asOf: utcDate(2026, 12, 5),
            policy: policy
        )
        if case .unknownEssentials = unknownEssentialsRunway.unavailableReason {} else {
            XCTFail("Expected unknownEssentials reason, got \(String(describing: unknownEssentialsRunway.unavailableReason))")
        }
    }

    func testStaleDataAndUnverifiedMovementsAfterObservation() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_500)
        let obs = BalanceObservation(
            accountID: checking.id,
            effectiveDate: utcDate(2026, 10, 1, hour: 23, minute: 59, second: 59),
            rawAmount: 3_000,
            accountKind: .checking,
            sourceKind: .statementImport,
            provenance: "Oct 1"
        )
        let tx = Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 15), merchant: "Store", amount: -500, category: "Groceries")
        let pending = PendingTransaction(accountID: checking.id, day: utcDate(2026, 11, 1), merchant: "Old Hold", amount: -25, sourceID: "old-hold")

        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT", staleObservationDays: 30, pendingStaleDays: 14)
        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking],
            transactions: [tx],
            pendingTransactions: [pending],
            balanceObservations: [obs]
        )

        let netWorth = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: utcDate(2026, 11, 20), policy: policy)
        XCTAssertEqual(netWorth.coverage.completeness, .partial)
        XCTAssertEqual(netWorth.coverage.staleAccountIDs, [checking.id])
        let accSnap = try XCTUnwrap(netWorth.accountSnapshots.first)
        XCTAssertTrue(accSnap.isStale)
        XCTAssertEqual(accSnap.ageDays, 50)
        XCTAssertEqual(accSnap.unverifiedMovementsAfterObservationCount, 1)

        let flow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 20),
            policy: policy
        )
        XCTAssertEqual(flow.singleCurrencyResult?.pending.stalePendingCount, 1)
    }

    func testInactiveAccountsAndStatusHistory() {
        let active = Account(name: "Active Checking", institution: "Bank", kind: .checking, balance: 3_000, isActive: true)
        let closed = Account(name: "Closed Card", institution: "Bank", kind: .creditCard, balance: -200, isActive: false)

        let statusHistories: [UUID: AccountStatusHistory] = [
            closed.id: AccountStatusHistory(
                accountID: closed.id,
                openedOn: LedgerDay(year: 2026, month: 1, day: 1),
                closedOn: LedgerDay(year: 2026, month: 7, day: 1)
            )
        ]
        let obs = [
            BalanceObservation(accountID: active.id, effectiveDate: utcDate(2026, 3, 31), rawAmount: 3_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Mar"),
            BalanceObservation(accountID: closed.id, effectiveDate: utcDate(2026, 3, 31), rawAmount: -200, accountKind: .creditCard, sourceKind: .statementImport, provenance: "Mar")
        ]
        let historicalSpend = [
            Transaction(accountID: closed.id, postedAt: utcDate(2026, 3, 12), merchant: "Market", amount: -120, category: "Groceries"),
            Transaction(accountID: active.id, postedAt: utcDate(2026, 3, 15), merchant: "Payroll", amount: 1_000, category: "Income")
        ]

        let snapshot = FinancialLedgerSnapshot(
            accounts: [active, closed],
            transactions: historicalSpend,
            balanceObservations: obs,
            accountStatusHistories: statusHistories
        )
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // Recorded net worth in Aug excludes closed card and warns about nonzero inactive stored balance.
        let recordedAug = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: utcDate(2026, 8, 1), policy: policy)
        XCTAssertEqual(recordedAug.combinedNetWorth, 3_000)
        XCTAssertEqual(recordedAug.excludedInactiveAccounts.map(\.id), [closed.id])
        XCTAssertTrue(recordedAug.coverage.warnings.contains { $0.code == "inactive_nonzero_balance" })

        // Historical net worth includes closed card in March (before Jul 1 close) and excludes it in July.
        let history = NetWorthCalculator.historicalNetWorth(
            snapshot: snapshot,
            dates: [LedgerDay(year: 2026, month: 3, day: 31)!, LedgerDay(year: 2026, month: 7, day: 1)!],
            policy: policy
        )
        XCTAssertEqual(history.points[0].combinedNetWorth, 2_800) // 3000 - 200
        XCTAssertEqual(history.points[1].combinedNetWorth, 3_000) // closed excluded from Jul 1 onward

        // Past cash flow in March retains spending from the closed card.
        let marchFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 3),
            asOf: utcDate(2026, 8, 1),
            policy: policy
        )
        XCTAssertEqual(marchFlow.singleCurrencyResult?.netExpenses, 120)
        XCTAssertEqual(marchFlow.singleCurrencyResult?.operatingSurplus, 880)
    }

    func testCardOverpaymentAndUnknownDebtSignConvention() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 9_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: 20)

        // Overpayment via positiveMeansDebt (-20 raw -> +20 signed)
        let obs = [
            BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 11, 30), rawAmount: 9_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Stmt"),
            BalanceObservation(accountID: card.id, effectiveDate: utcDate(2026, 11, 30), rawAmount: -20, accountKind: .creditCard, debtConvention: .positiveMeansDebt, sourceKind: .statementImport, provenance: "Card Stmt")
        ]
        let result = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [checking, card], balanceObservations: obs),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(result.combinedAssetsTotal, 9_020)
        XCTAssertEqual(result.combinedLiabilitiesOwed, 0)
        XCTAssertEqual(result.combinedOverpaymentTotal, 20)
        XCTAssertEqual(result.combinedNetWorth, 9_020)
        XCTAssertTrue(try XCTUnwrap(result.accountSnapshots.first { $0.accountID == card.id }).isOverpayment)

        // Unknown sign blocks combined net worth and flags unknownSignAccountIDs.
        let unknownResult = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(
                accounts: [checking, card],
                balanceObservations: obs,
                accountSignStatuses: [card.id: .unknown]
            ),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertNil(unknownResult.combinedNetWorth)
        XCTAssertEqual(unknownResult.coverage.unknownSignAccountIDs, [card.id])
        XCTAssertTrue(unknownResult.coverage.warnings.contains { $0.code == "unknown_debt_sign" })
    }

    func testMixedAndUnknownCurrenciesBlockedFromCombinedTotals() throws {
        let usdChecking = Account(name: "USD Checking", institution: "Bank", kind: .checking, balance: 5_000)
        let eurSavings = Account(name: "EUR Savings", institution: "Bank", kind: .savings, balance: 2_000)

        let obs = [
            BalanceObservation(accountID: usdChecking.id, effectiveDate: utcDate(2026, 11, 30), rawAmount: 5_000, accountKind: .checking, currency: "USD", sourceKind: .statementImport, provenance: "USD"),
            BalanceObservation(accountID: eurSavings.id, effectiveDate: utcDate(2026, 11, 30), rawAmount: 2_000, accountKind: .savings, currency: "EUR", sourceKind: .statementImport, provenance: "EUR")
        ]
        let tx = [
            Transaction(accountID: usdChecking.id, postedAt: utcDate(2026, 11, 2), merchant: "Payroll", amount: 3_000, category: "Income"),
            Transaction(accountID: usdChecking.id, postedAt: utcDate(2026, 11, 3), merchant: "Groceries", amount: -300, category: "Groceries"),
            Transaction(accountID: eurSavings.id, postedAt: utcDate(2026, 11, 4), merchant: "Euro Groceries", amount: -200, category: "Groceries")
        ]

        let snapshot = FinancialLedgerSnapshot(accounts: [usdChecking, eurSavings], transactions: tx, balanceObservations: obs)
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        let netWorth = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: utcDate(2026, 11, 30), policy: policy)
        XCTAssertNil(netWorth.combinedNetWorth)
        XCTAssertEqual(netWorth.currencyResolution, .mixed(["EUR", "USD"]))
        XCTAssertEqual(netWorth.coverage.completeness, .mixedCurrencies)
        XCTAssertEqual(netWorth.byCurrency.first { $0.currency == .code("EUR") }?.netWorth, 2_000)
        XCTAssertEqual(netWorth.byCurrency.first { $0.currency == .code("USD") }?.netWorth, 5_000)

        let flow = CashFlowCalculator.calculate(snapshot: snapshot, preset: .month(year: 2026, month: 11), asOf: utcDate(2026, 11, 30), policy: policy)
        XCTAssertNil(flow.singleCurrencyResult)
        XCTAssertEqual(flow.currencyResolution, .mixed(["EUR", "USD"]))
        XCTAssertEqual(flow.byCurrency.first { $0.currency == .code("USD") }?.operatingSurplus, 2_700)
        XCTAssertEqual(flow.byCurrency.first { $0.currency == .code("EUR") }?.netExpenses, 200)

        // Unknown currency explicitly separated.
        let unknownSnap = FinancialLedgerSnapshot(
            accounts: [usdChecking],
            transactions: [tx[0]],
            accountCurrencies: [usdChecking.id: ""]
        )
        let unknownNW = NetWorthCalculator.recordedNetWorth(snapshot: unknownSnap, asOf: utcDate(2026, 11, 30), policy: policy)
        XCTAssertNil(unknownNW.combinedNetWorth)
        XCTAssertEqual(unknownNW.currencyResolution, .unknown)

        // Mixed currency runway unavailable.
        let runway = RunwayCalculator.calculate(snapshot: snapshot, asOf: utcDate(2026, 12, 1), policy: policy)
        XCTAssertFalse(runway.isAvailable)
        if case .mixedOrUnknownCurrencies = runway.unavailableReason {} else {
            XCTFail("Expected mixedOrUnknownCurrencies")
        }
    }

    func testRefundOnlyPeriodAndRunwayZeroDenominator() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 6_000)
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // Period with only a $75 grocery refund and $0 purchases / $0 income.
        let refundOnly = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 12), merchant: "Market Return", amount: 75, category: "Groceries")
        ]
        let flow = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: refundOnly),
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: policy
        )
        let usd = try XCTUnwrap(flow.singleCurrencyResult)
        XCTAssertEqual(usd.grossExpenses, 0)
        XCTAssertEqual(usd.identifiedRefunds, 75)
        XCTAssertEqual(usd.netExpenses, -75)
        XCTAssertEqual(usd.operatingSurplus, 75)
        XCTAssertFalse(usd.savingsRate.isAvailable)
        XCTAssertEqual(usd.categoryTotals.first?.netExpenses, -75)

        // Refund-only with positive income (1,000 income, -75 net expenses -> 1,075 surplus, 107.5% savings rate)
        let withIncome = refundOnly + [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Payroll", amount: 1_000, category: "Income")
        ]
        let flowWithIncome = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: withIncome),
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: policy
        )
        let usdIncome = try XCTUnwrap(flowWithIncome.singleCurrencyResult)
        XCTAssertEqual(usdIncome.operatingSurplus, 1_075)
        XCTAssertEqual(usdIncome.savingsRate.rate, Decimal(string: "1.075")!)

        // Runway across 3 refund-only months -> nonPositiveMonthlyEssentials explanation.
        let threeRefundMonths = [9, 10, 11].map {
            Transaction(accountID: checking.id, postedAt: utcDate(2026, $0, 12), merchant: "Return", amount: 50, category: "Groceries")
        }
        let runway = RunwayCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: threeRefundMonths),
            asOf: utcDate(2026, 12, 5),
            policy: policy
        )
        XCTAssertFalse(runway.isAvailable)
        if case .nonPositiveMonthlyEssentials(let avg) = runway.unavailableReason {
            XCTAssertEqual(avg, -50)
        } else {
            XCTFail("Expected nonPositiveMonthlyEssentials, got \(String(describing: runway.unavailableReason))")
        }
    }

    func testLeapDayAndDaylightSavingTimeAndPartialComparisons() throws {
        let nyTimeZone = "America/New_York"
        let nyPolicy = FinancialCalculationPolicy(timeZoneIdentifier: nyTimeZone)
        let nyCal = nyPolicy.calendar
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 5_000)

        // 1. Leap day 2024-02-29: included in Feb 2024, excluded from Mar 2024, 12M window = 366 days.
        let leapTx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2024, 2, 29), merchant: "Leap Day Rent", amount: -1_000, category: "Rent"),
            Transaction(accountID: checking.id, postedAt: utcDate(2024, 3, 1), merchant: "March Groceries", amount: -100, category: "Groceries")
        ]
        let leapSnap = FinancialLedgerSnapshot(accounts: [checking], transactions: leapTx)
        let febFlow = CashFlowCalculator.calculate(
            snapshot: leapSnap,
            preset: .month(year: 2024, month: 2),
            asOf: localDate(timeZoneIdentifier: nyTimeZone, 2024, 2, 29),
            policy: nyPolicy
        )
        XCTAssertEqual(febFlow.singleCurrencyResult?.netExpenses, 1_000)
        XCTAssertEqual(febFlow.scope.totalPeriodDays, 29)

        let trailing12M = LedgerCalendar.resolveScope(
            .trailing12Months,
            asOf: localDate(timeZoneIdentifier: nyTimeZone, 2024, 2, 29),
            calendar: nyCal
        )
        XCTAssertEqual(trailing12M.startDay, LedgerDay(year: 2023, month: 3, day: 1))
        XCTAssertEqual(trailing12M.endDay, LedgerDay(year: 2024, month: 2, day: 29))
        XCTAssertEqual(trailing12M.totalPeriodDays, 366)

        // 2. Spring forward DST (2026-03-08 in America/New_York, 23h day) & Fall back DST (2026-11-01, 25h day).
        // Imported midnight-UTC CSV row for 2026-03-08 MUST stay on Mar 8 even in America/New_York.
        let dstTransactions = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 3, 8), merchant: "CSV Mar 8", amount: -25, category: "Groceries"),
            // 2026-03-09 00:30 EDT = 23.5h after start of Mar 8 -> must be EXCLUDED from Mar 8!
            Transaction(accountID: checking.id, postedAt: localDate(timeZoneIdentifier: nyTimeZone, 2026, 3, 9, hour: 0, minute: 30), merchant: "Early Mar 9 Local", amount: -40, category: "Groceries"),
            // 2026-11-01 23:30 EST = 24.5h after start of Nov 1 -> must be INCLUDED in Nov 1!
            Transaction(accountID: checking.id, postedAt: localDate(timeZoneIdentifier: nyTimeZone, 2026, 11, 1, hour: 23, minute: 30), merchant: "Late Nov 1 Local", amount: -60, category: "Groceries")
        ]
        let dstSnap = FinancialLedgerSnapshot(accounts: [checking], transactions: dstTransactions)

        let mar8Flow = CashFlowCalculator.calculate(
            snapshot: dstSnap,
            preset: .custom(start: LedgerDay(year: 2026, month: 3, day: 8)!, end: LedgerDay(year: 2026, month: 3, day: 8)!),
            asOf: localDate(timeZoneIdentifier: nyTimeZone, 2026, 3, 10),
            policy: nyPolicy,
            includeComparison: false
        )
        XCTAssertEqual(mar8Flow.singleCurrencyResult?.netExpenses, 25)

        let nov1Flow = CashFlowCalculator.calculate(
            snapshot: dstSnap,
            preset: .custom(start: LedgerDay(year: 2026, month: 11, day: 1)!, end: LedgerDay(year: 2026, month: 11, day: 1)!),
            asOf: localDate(timeZoneIdentifier: nyTimeZone, 2026, 11, 2),
            policy: nyPolicy,
            includeComparison: false
        )
        XCTAssertEqual(nov1Flow.singleCurrencyResult?.netExpenses, 60)

        // 3. Partial month elapsed comparison (Dec 1-15 vs Nov 1-15; Nov 20 excluded; zero baseline explained).
        let partialTx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 5), merchant: "Nov Early", amount: -200, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 20), merchant: "Nov Late", amount: -900, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 12, 10), merchant: "Dec Early", amount: -300, category: "Groceries")
        ]
        let partialFlow = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: partialTx),
            preset: .currentMonthToDate,
            asOf: localDate(timeZoneIdentifier: nyTimeZone, 2026, 12, 15),
            policy: nyPolicy
        )
        XCTAssertTrue(partialFlow.scope.isPartial)
        XCTAssertEqual(partialFlow.comparison?.comparisonScope.endDay, LedgerDay(year: 2026, month: 11, day: 15))
        XCTAssertEqual(partialFlow.comparison?.netExpenses?.current, 300)
        XCTAssertEqual(partialFlow.comparison?.netExpenses?.baseline, 200)
        XCTAssertEqual(partialFlow.comparison?.netExpenses?.difference, 100)
        XCTAssertEqual(partialFlow.comparison?.netExpenses?.percentChange, 50)
        XCTAssertNotNil(partialFlow.comparison?.income?.baselineZeroExplanation)
    }

    func testCrossMonthTransfersUnresolvedImpactFinancingAssetTradesAndPostedMovementInvariant() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 10_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 2_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -500)
        let brokerage = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 5_000)

        let crossOut = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 30), merchant: "Transfer to Savings", amount: -500, isTransfer: true)
        let crossIn = Transaction(accountID: savings.id, postedAt: utcDate(2026, 12, 2), merchant: "Transfer from Checking", amount: 500, isTransfer: true)
        let unreviewedTransfer = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 20), merchant: "Pending Xfer Review", amount: -250, isTransfer: false)
        let candidate = TransferCandidate(
            id: UUID(),
            kind: .missingLeg,
            outflowID: unreviewedTransfer.id,
            secondaryOutflowID: nil,
            inflowID: nil,
            amount: 250,
            feeDifference: nil,
            crossesMonth: false,
            requiresReview: true,
            uncertaintyReason: .missingCounterpart,
            evidence: "Unmatched",
            status: .pendingReview,
            previousOutflowIsTransfer: false,
            previousSecondaryOutflowIsTransfer: nil,
            previousInflowIsTransfer: nil,
            decidedAt: nil,
            createdAt: Date()
        )

        let transactions = [
            crossOut, crossIn, unreviewedTransfer,
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Late Fee", amount: -35, category: "Fees"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 6), merchant: "Interest Charge", amount: -15, category: "Interest Charge"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 10), merchant: "Auto Loan Proceeds", amount: 10_000, category: "Loan Proceeds"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Loan Principal", amount: -400, category: "Loan Principal"),
            Transaction(accountID: brokerage.id, postedAt: utcDate(2026, 11, 18), merchant: "VTI Buy", amount: -1_000, category: nil),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 22), merchant: "Mystery Deposit", amount: 75, category: nil)
        ]

        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking, savings, card, brokerage],
            transactions: transactions,
            transferCandidates: [candidate]
        )
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        let novFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: policy
        )
        let novUSD = try XCTUnwrap(novFlow.singleCurrencyResult)
        XCTAssertEqual(novUSD.income, 4_000) // Loan proceeds & unclassified deposit excluded
        XCTAssertEqual(novUSD.grossExpenses, 50) // Fee + Interest kept; transfer, principal, asset trade, unclassified excluded
        XCTAssertEqual(novUSD.operatingSurplus, 3_950)
        XCTAssertEqual(novUSD.postedMovement.transferOutflows, 500)
        XCTAssertEqual(novUSD.postedMovement.financingInflows, 10_000)
        XCTAssertEqual(novUSD.postedMovement.financingOutflows, 400)
        XCTAssertEqual(novUSD.postedMovement.assetTradeOutflows, 1_000)
        XCTAssertEqual(novUSD.unclassified.inflows, 75)
        XCTAssertEqual(novUSD.unclassified.outflows, 250)
        XCTAssertEqual(novUSD.unresolvedTransferOutflowImpact, 250)
        XCTAssertEqual(novUSD.unresolvedTransferCandidateCount, 1)
        XCTAssertEqual(
            novUSD.postedMovement.operatingNet + novUSD.postedMovement.transferNet
                + novUSD.postedMovement.financingNet + novUSD.postedMovement.assetTradeNet
                + novUSD.postedMovement.unclassifiedNet,
            novUSD.postedMovement.totalNetMovement
        )

        // Dec flow excludes the cross-month transfer inflow leg from income.
        let decFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 12),
            asOf: utcDate(2026, 12, 5),
            policy: policy,
            includeComparison: false
        )
        let decUSD = try XCTUnwrap(decFlow.singleCurrencyResult)
        XCTAssertEqual(decUSD.income, 0)
        XCTAssertEqual(decUSD.postedMovement.transferInflows, 500)
        XCTAssertEqual(decUSD.postedMovement.totalNetMovement, 500)
    }

    func testHistoricalDiscrepancyStopsMovementInterpolationAndDecimalPrecision() {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 1_250)
        let obs1 = BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 10, 31, hour: 23, minute: 59, second: 59), rawAmount: 1_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Oct")
        // Closing is 1,250, but posted tx is only +300 -> discrepancy of -50!
        let obs2 = BalanceObservation(accountID: checking.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59), rawAmount: 1_250, accountKind: .checking, sourceKind: .statementImport, provenance: "Nov")
        let tx = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Deposit", amount: 300, category: "Income")

        let history = NetWorthCalculator.historicalNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: [tx], balanceObservations: [obs1, obs2]),
            dates: [LedgerDay(year: 2026, month: 11, day: 20)!],
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        // Must carry forward 1,000 with discrepancy warning instead of pretending 1,300 was reconciled.
        XCTAssertEqual(history.points[0].combinedNetWorth, 1_000)
        XCTAssertEqual(history.points[0].carriedForwardAccountIDs, [checking.id])
        XCTAssertTrue(history.points[0].warnings.contains { $0.code == "interval_discrepancy_carry_forward" })

        // Decimal exactness check (avoiding binary floating point 0.1 + 0.2 != 0.3).
        let centsTx = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "A", amount: Decimal(string: "-0.10")!, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "B", amount: Decimal(string: "-0.20")!, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 3), merchant: "Big", amount: Decimal(string: "1000000.01")!, category: "Income")
        ]
        let precisionFlow = CashFlowCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [checking], transactions: centsTx),
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        XCTAssertEqual(precisionFlow.singleCurrencyResult?.netExpenses, Decimal(string: "0.30")!)
        XCTAssertEqual(precisionFlow.singleCurrencyResult?.operatingSurplus, Decimal(string: "999999.71")!)
        XCTAssertEqual(FinancialRounding.currencyDisplay(Decimal(string: "12.345")!), Decimal(string: "12.34")!)
    }

    func testEncryptedDatabaseEndToEndSharedCalculationsOverview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 61, count: 32))

        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 4_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)
        let brokerage = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 3_000)
        try await db.save(accounts: [checking, savings, card])

        try await db.saveBalanceObservation(BalanceObservation(
            accountID: checking.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
            rawAmount: 2_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Chk"
        ))
        try await db.saveBalanceObservation(BalanceObservation(
            accountID: savings.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
            rawAmount: 4_000, accountKind: .savings, sourceKind: .statementImport, provenance: "Sav"
        ))
        try await db.saveBalanceObservation(BalanceObservation(
            accountID: card.id, effectiveDate: utcDate(2026, 11, 30, hour: 23, minute: 59, second: 59),
            rawAmount: 1_000, accountKind: .creditCard, debtConvention: .positiveMeansDebt,
            sourceKind: .statementImport, provenance: "Card"
        ))

        try await db.importBrokeragePositions(
            account: brokerage,
            brokerageNumber: "BRK-06",
            holdings: [
                Holding(accountID: brokerage.id, symbol: "VTI", name: "VTI", quantity: 10, costBasis: 2_500, marketPrice: 300, currentValue: 3_000)
            ],
            importedAt: utcDate(2026, 11, 30, hour: 16)
        )

        // Populate 3 complete prior months (Aug, Sep, Oct) at 1,500 essentials each + Nov reference month!
        var txs: [Transaction] = []
        for month in [8, 9, 10] {
            txs.append(Transaction(accountID: checking.id, postedAt: utcDate(2026, month, 1), merchant: "Rent", amount: -1_200, category: "Rent"))
            txs.append(Transaction(accountID: card.id, postedAt: utcDate(2026, month, 10), merchant: "Groceries", amount: -300, category: "Groceries"))
        }
        txs.append(contentsOf: [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 1), merchant: "Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "Rent", amount: -1_200, category: "Rent"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Groceries", amount: -300, category: "Groceries"),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 8), merchant: "Groceries Refund", amount: 50, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 12), merchant: "Transfer Out", amount: -500, isTransfer: true),
            Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 12), merchant: "Transfer In", amount: 500, isTransfer: true),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Card Payment", amount: -300, isTransfer: true),
            Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 15), merchant: "Payment Thank You", amount: 300, isTransfer: true)
        ])
        try await db.save(transactions: txs)
        try await db.addPending([
            PendingTransaction(accountID: card.id, day: utcDate(2026, 11, 29), merchant: "Pending Cafe", amount: -40, sourceID: "p-nov-40")
        ], today: utcDate(2026, 11, 30))

        let snapshot = try await db.fetchFinancialSnapshot()
        let overview = FinancialMetricsService.overview(
            snapshot: snapshot,
            flowPreset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )

        // Net worth = 2,000 + 4,000 + 3,000 (brokerage) - 1,000 (card) = 8,000 (holdings not double-counted!)
        XCTAssertEqual(overview.recordedNetWorth.combinedNetWorth, 8_000)
        // Nov cash flow matches SPEC reference fixture
        let flow = try XCTUnwrap(overview.cashFlow.singleCurrencyResult)
        XCTAssertEqual(flow.income, 4_000)
        XCTAssertEqual(flow.netExpenses, 1_450)
        XCTAssertEqual(flow.operatingSurplus, 2_550)
        XCTAssertEqual(flow.savingsRate.percentage, Decimal(string: "63.75")!)
        XCTAssertEqual(flow.pending.pendingOutflows, 40)
        // Runway = (2,000 + 4,000) / 1,500 = 4 months
        XCTAssertEqual(overview.emergencyRunway.runwayMonths, 4)
        // Portfolio preserved separately
        XCTAssertEqual(overview.portfolio.recordedAccountBalancesTotal, 3_000)
        XCTAssertEqual(overview.portfolio.currentEstimatedHoldingsTotal, 3_000)
        XCTAssertEqual(overview.portfolio.unrealizedGain, 500)
    }

    func testAdditionalPresetsPendingDedupUnclassifiedPolicyAndHistoricalSeriesCadence() throws {
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_500)
        let obs = BalanceObservation(
            accountID: checking.id,
            effectiveDate: utcDate(2026, 10, 1, hour: 23, minute: 59, second: 59),
            rawAmount: 2_000,
            accountKind: .checking,
            sourceKind: .statementImport,
            provenance: "Oct 1"
        )
        let posted = [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 10), merchant: "Payroll", amount: 1_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 12), merchant: "Cafe #5", amount: -12, category: "Dining"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 10, 15), merchant: "Corner Shop", amount: -38, category: nil)
        ]
        // Pending item matching posted "Cafe #5" -12 within 7 days must NOT double count; unmatched -20 DOES count.
        let pending = [
            PendingTransaction(accountID: checking.id, day: utcDate(2026, 10, 11), merchant: "CAFE 5", amount: -12, sourceID: "dup-pending"),
            PendingTransaction(accountID: checking.id, day: utcDate(2026, 10, 20), merchant: "Bookstore", amount: -20, sourceID: "open-pending")
        ]
        let snapshot = FinancialLedgerSnapshot(
            accounts: [checking],
            transactions: posted,
            pendingTransactions: pending,
            balanceObservations: [obs]
        )
        let gmtPolicy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")

        // Default unclassified policy keeps -38 out of classified expenses, excludes duplicate pending -12, keeps open pending -20.
        let prevMonthFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .previousMonth,
            asOf: utcDate(2026, 11, 5),
            policy: gmtPolicy
        )
        let octUSD = try XCTUnwrap(prevMonthFlow.singleCurrencyResult)
        XCTAssertEqual(octUSD.netExpenses, 12)
        XCTAssertEqual(octUSD.unclassified.outflows, 38)
        XCTAssertEqual(octUSD.pending.pendingOutflows, 20)
        XCTAssertEqual(octUSD.pending.duplicateMatchWarningCount, 1)

        // Opt-in policy includes uncategorized outflows under "Unclassified" expense bucket.
        var includeUnclassPolicy = gmtPolicy
        includeUnclassPolicy.unclassifiedPolicy = .includeUncategorizedOutflowsAsExpenses
        let optInFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .allTime,
            asOf: utcDate(2026, 11, 5),
            policy: includeUnclassPolicy
        )
        XCTAssertEqual(optInFlow.singleCurrencyResult?.netExpenses, 50)
        XCTAssertEqual(optInFlow.singleCurrencyResult?.categoryTotals.first { $0.category == "Unclassified" }?.netExpenses, 38)

        // Trailing 30 days & YTD presets + historical month-end series.
        let trailing30 = LedgerCalendar.resolveScope(.trailing30Days, asOf: utcDate(2026, 10, 31), calendar: gmt)
        XCTAssertEqual(trailing30.startDay, LedgerDay(year: 2026, month: 10, day: 2))
        XCTAssertEqual(trailing30.endDay, LedgerDay(year: 2026, month: 10, day: 31))
        XCTAssertEqual(trailing30.elapsedDays, 30)

        let ytd = LedgerCalendar.resolveScope(.yearToDate, asOf: utcDate(2024, 2, 29), calendar: gmt)
        XCTAssertEqual(ytd.startDay, LedgerDay(year: 2024, month: 1, day: 1))
        XCTAssertEqual(ytd.endDay, LedgerDay(year: 2024, month: 2, day: 29))
        XCTAssertEqual(ytd.comparisonScope?.endDay, LedgerDay(year: 2023, month: 2, day: 28))

        // Applying movements after the last observation is opt-in, so the default history
        // ends on the same balance as recorded net worth.
        var movementPolicy = gmtPolicy
        movementPolicy.historicalMovementPolicy = .observationsAndDefensibleMovements
        let series = NetWorthCalculator.historicalNetWorthSeries(
            snapshot: snapshot,
            from: LedgerDay(year: 2026, month: 10, day: 1)!,
            through: LedgerDay(year: 2026, month: 10, day: 31)!,
            cadence: .monthEnds,
            policy: movementPolicy
        )
        XCTAssertEqual(series.points.count, 1)
        XCTAssertEqual(series.points[0].day, LedgerDay(year: 2026, month: 10, day: 31))
        XCTAssertEqual(series.points[0].combinedNetWorth, 2_950) // 2000 + 1000 - 12 - 38

        let dailySeries = NetWorthCalculator.historicalNetWorthSeries(
            snapshot: snapshot,
            from: LedgerDay(year: 2026, month: 10, day: 10)!,
            through: LedgerDay(year: 2026, month: 10, day: 12)!,
            cadence: .daily,
            policy: movementPolicy
        )
        XCTAssertEqual(dailySeries.points.map(\.combinedNetWorth), [3_000, 3_000, 2_988])
    }

    func testSingleNonUSDCurrencyOverdraftRunwayAndPortfolioSeparation() throws {
        // 1. Single non-USD currency ("EUR") works end-to-end across Net Worth, Cash Flow, Savings Rate, and Runway.
        let eurChecking = Account(name: "EUR Giro", institution: "Bank", kind: .checking, balance: 6_000)
        let eurObs = BalanceObservation(
            accountID: eurChecking.id,
            effectiveDate: utcDate(2026, 12, 1),
            rawAmount: 6_000,
            accountKind: .checking,
            currency: "EUR",
            sourceKind: .statementImport,
            provenance: "EUR Dec"
        )
        var eurTx: [Transaction] = []
        for month in [9, 10, 11] {
            eurTx.append(Transaction(accountID: eurChecking.id, postedAt: utcDate(2026, month, 1), merchant: "Payroll", amount: 3_000, category: "Income"))
            eurTx.append(Transaction(accountID: eurChecking.id, postedAt: utcDate(2026, month, 5), merchant: "Rent", amount: -1_500, category: "Rent"))
        }
        let eurSnapshot = FinancialLedgerSnapshot(
            accounts: [eurChecking],
            transactions: eurTx,
            balanceObservations: [eurObs],
            accountCurrencies: [eurChecking.id: "EUR"]
        )
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        let eurOverview = FinancialMetricsService.overview(
            snapshot: eurSnapshot,
            flowPreset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 12, 10),
            policy: policy
        )
        XCTAssertEqual(eurOverview.recordedNetWorth.currencyResolution, .single("EUR"))
        XCTAssertEqual(eurOverview.recordedNetWorth.combinedNetWorth, 6_000)
        XCTAssertEqual(eurOverview.cashFlow.singleCurrencyResult?.currency, .code("EUR"))
        XCTAssertEqual(eurOverview.cashFlow.singleCurrencyResult?.savingsRate.percentage, 50)
        XCTAssertEqual(eurOverview.emergencyRunway.currency, .code("EUR"))
        XCTAssertEqual(eurOverview.emergencyRunway.runwayMonths, 4)

        // 2. Overdrawn checking account (-50) appears as liability in net worth and blocks runway.
        let overdrawn = Account(name: "Overdrawn", institution: "Bank", kind: .checking, balance: -50)
        let overdrawnObs = BalanceObservation(
            accountID: overdrawn.id,
            effectiveDate: utcDate(2026, 12, 1),
            rawAmount: -50,
            accountKind: .checking,
            sourceKind: .statementImport,
            provenance: "Overdrawn"
        )
        let overdrawnNW = NetWorthCalculator.recordedNetWorth(
            snapshot: FinancialLedgerSnapshot(accounts: [overdrawn], balanceObservations: [overdrawnObs]),
            asOf: utcDate(2026, 12, 1),
            policy: policy
        )
        XCTAssertEqual(overdrawnNW.combinedAssetsTotal, 0)
        XCTAssertEqual(overdrawnNW.combinedLiabilitiesOwed, 50)
        XCTAssertEqual(overdrawnNW.combinedNetWorth, -50)

        let overdrawnRunway = RunwayCalculator.calculate(
            snapshot: FinancialLedgerSnapshot(accounts: [overdrawn], transactions: eurTx, balanceObservations: [overdrawnObs]),
            asOf: utcDate(2026, 12, 10),
            policy: policy
        )
        XCTAssertFalse(overdrawnRunway.isAvailable)
        XCTAssertEqual(overdrawnRunway.unavailableReason, .negativeLiquidCash(balance: -50))

        // 3. PortfolioMetricsSnapshot preserves InvestmentPerformance XIRR & quote-vs-recorded separation.
        let brok = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 1_200)
        let day0 = MarketDay.date(utcDate(2026, 1, 2, hour: 15))
        let day1 = MarketDay.date(utcDate(2026, 12, 1, hour: 15))
        let trade = try InvestmentTrade(accountID: brok.id, symbol: "AAA", day: day0, kind: .buy, shares: 10, amount: 1_000)
        let holding = Holding(accountID: brok.id, symbol: "AAA", name: "Example ETF", quantity: 10, costBasis: 1_000, marketPrice: 120, currentValue: 1_200)
        let market = MarketSecurity(symbol: "AAA", price: 130, asOf: day1, fetchedAt: day1, instrument: "ETF", history: [day0: 100, day1: 130])
        let portfolioData = PortfolioData(
            securities: ["AAA": market],
            records: [PortfolioRecord(accountID: brok.id, importedAt: day0, value: 1_200)],
            trades: [trade]
        )
        let portSnap = FinancialLedgerSnapshot(accounts: [brok], holdings: [holding], portfolio: portfolioData)
        let portMetrics = PortfolioMetricsSnapshot.evaluate(snapshot: portSnap, asOf: day1, policy: policy)
        XCTAssertEqual(portMetrics.recordedAccountBalancesTotal, 1_200)
        XCTAssertEqual(portMetrics.currentEstimatedHoldingsTotal, 1_300)
        XCTAssertEqual(portMetrics.unrealizedGain, 300)
        XCTAssertEqual(portMetrics.quotedPositionCount, 1)
        XCTAssertEqual(portMetrics.actualTradesGain, 300)
        XCTAssertNotNil(portMetrics.actualTradesXIRR)
    }

    func testEncryptedCategoriesTableOverridesCalculationRoles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 62, count: 32)
        let db = DatabaseManager(directory: directory)
        try await db.open(key: key)

        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 3_000)
        try await db.save(accounts: [checking])
        try await db.save(transactions: [
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 2), merchant: "Client A", amount: 2_000, category: "Consulting Gig"),
            Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 4), merchant: "Co-op", amount: -800, category: "Housing Co-op")
        ])

        // Populate categories table via GRDB using the same SQLCipher passphrase.
        let path = directory.appendingPathComponent("finance.sqlite").path
        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let rawDB = try DatabaseQueue(path: path, configuration: config)
        try await rawDB.write { conn in
            try conn.execute(sql: """
                INSERT INTO categories (id, name, parent_group, monthly_budget) VALUES
                (1, 'Consulting Gig', 'income', NULL),
                (2, 'Housing Co-op', 'essential', '900')
                """)
        }

        let snapshot = try await db.fetchFinancialSnapshot()
        XCTAssertEqual(snapshot.categories.count, 2)

        let flow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: .month(year: 2026, month: 11),
            asOf: utcDate(2026, 11, 30),
            policy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        )
        let usd = try XCTUnwrap(flow.singleCurrencyResult)
        XCTAssertEqual(usd.income, 2_000)
        XCTAssertEqual(usd.netExpenses, 800)
        XCTAssertEqual(usd.operatingSurplus, 1_200)
        XCTAssertEqual(usd.categoryTotals.first?.isEssential, true)
    }
}
