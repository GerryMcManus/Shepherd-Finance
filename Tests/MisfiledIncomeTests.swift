import XCTest
@testable import LocalFinanceApp

final class MisfiledIncomeTests: XCTestCase {
    private let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    private let account = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 0)
    private func day(_ value: Int) -> Date { LedgerDay(year: 2026, month: 11, day: value)!.startOfDay(in: LedgerCalendar.gmt) }
    private var now: Date { LedgerDay(year: 2026, month: 12, day: 21)!.startOfDay(in: LedgerCalendar.gmt).addingTimeInterval(43_200) }

    private func snapshot(_ rows: [(String, Decimal, String?)], pay: String = "Discretionary") -> FinancialLedgerSnapshot {
        FinancialLedgerSnapshot(accounts: [account], transactions: rows.enumerated().map {
            LedgerRow(accountID: account.id, postedAt: day($0.offset + 1), merchant: $0.element.0, amount: $0.element.1, category: $0.element.2)
        }, categories: [LedgerCategoryRecord(name: "Work", parentGroup: pay)])
    }

    private func answer(_ snapshot: FinancialLedgerSnapshot, _ request: FinancialToolRequest) -> ToolEvidence {
        FinancialToolRunner(read: LedgerSnapshotRead(snapshot: snapshot, revision: 1), policy: policy, now: now).run(request).evidence
    }

    private let spending = FinancialToolRequest(tool: .spending, period: .previousMonth)

    func testPayFiledAsSpendingIsExplainedInChatAndOnTheDashboard() {
        let rows: [(String, Decimal, String?)] = [("Example Employer Payroll", 2_850, "Work"), ("Example Employer Payroll", 2_850, "Work"), ("Market", -100, nil)]
        let headline = answer(snapshot(rows), spending).headline
        XCTAssertFalse(headline.contains("-$"), headline)
        XCTAssertTrue(headline.hasPrefix("Refunds were $5,700.00 more than purchases in Nov 2026."), headline)
        XCTAssertTrue(headline.contains("$5,700.00 from Example Employer Payroll is filed under “Work”"), headline)
        XCTAssertTrue(headline.contains("set its category to Income"))
        let report = DashboardReport.build(snapshot: snapshot(rows), dateOption: .previousMonth, asOf: now, policy: policy)
        XCTAssertTrue(headline.contains(report.overview.cashFlow.misfiledDeposits!.message))
        for request in [FinancialToolRequest(tool: .overview, period: .previousMonth), FinancialToolRequest(tool: .compareSpending, period: .previousMonth)] {
            XCTAssertTrue(answer(snapshot(rows), request).headline.contains("filed under “Work”"))
        }

        // Filing it as income clears the warning and fixes the totals.
        let fixed = snapshot(rows.map { ($0.0, $0.1, $0.1 > 0 ? "Income" : "Shopping") })
        XCTAssertEqual(answer(fixed, spending).headline, "You spent $100.00 in Nov 2026. The largest category was Shopping, at $100.00.")
        XCTAssertEqual(answer(fixed, spending).figures.first { $0.label == "Income" }?.value, 5_700)
    }

    func testPayIsStillFlaggedWhenPurchasesHideIt() {
        let evidence = answer(snapshot([("ACME PAYROLL", 1_000, "Work"), ("Market", -3_000, "Shopping")]), spending)
        XCTAssertTrue(evidence.headline.contains("ACME PAYROLL"))
        XCTAssertEqual(evidence.completeness, .partial)
    }

    func testOrdinaryRefundsAreNotFlagged() {
        for merchant in ["Market Refund", "Payroll software refund", "Dir Deposits Cafe"] {
            let evidence = answer(snapshot([(merchant, 50, "Shopping"), ("Market", -300, "Shopping")]), spending)
            XCTAssertTrue(evidence.headline.hasPrefix("You spent $250.00 in Nov 2026, after $50.00 in refunds."), evidence.headline)
            XCTAssertFalse(evidence.headline.contains("Income"), evidence.headline)
        }
    }

    func testNewCategoriesForDepositsSuggestIncome() {
        let roles = TransactionClassifier.mergedCategoryRoles(policy: policy, records: snapshot([]).categories
            + [LedgerCategoryRecord(name: "Paycheck", parentGroup: "Discretionary")])
        func suggest(_ name: String, _ moneyIn: Bool) -> CategoryGroup { .suggested(for: name, moneyIn: moneyIn, roles: roles) }
        XCTAssertEqual(suggest("", true), .income)
        XCTAssertEqual(suggest("My job", true), .income)
        XCTAssertEqual(suggest("Work", true), .income)      // Filed as spending earlier by mistake.
        XCTAssertEqual(suggest("Paycheck", true), .income)
        XCTAssertEqual(suggest("Rent", true), .essential)   // Keeps its meaning, and the window warns.
        XCTAssertEqual(suggest("Pets", false), .discretionary)
        XCTAssertEqual(suggest("rent", false), .essential)
        XCTAssertEqual(suggest("Transfer", true), .transfer)
    }
}
