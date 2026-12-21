import XCTest
import SwiftUI
@testable import LocalFinanceApp

final class AccountBalanceTests: XCTestCase {
    private var directory: URL!
    private let now = Date()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func database() async throws -> DatabaseManager {
        let database = DatabaseManager(directory: directory.appendingPathComponent("db"))
        try await database.open(key: Data(repeating: 5, count: 32))
        return database
    }

    private func netWorth(_ database: DatabaseManager) async throws -> DashboardReport {
        DashboardReport.build(snapshot: try await database.fetchFinancialSnapshot(), asOf: now, policy: FinancialCalculationPolicy())
    }

    func testAmountOwedIsSubtractedFromNetWorthAndClearsTheWarning() async throws {
        let database = try await database()
        let checking = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 0)
        let card = Account(name: "Card", institution: "Demo", kind: .creditCard, balance: 0)
        let loan = Account(name: "Car loan", institution: "Bank", kind: .loan, balance: 0)
        try await database.save(accounts: [checking, card])
        let before = try await netWorth(database)
        XCTAssertTrue(before.balanceExceptions.contains { $0.accountID == card.id && $0.code == "missing_observation_fallback" })

        try await database.recordBalance(.entered(5_000, for: checking, now: now), now: now)
        try await database.recordBalance(.entered(Decimal(string: "850.25")!, for: card, now: now), now: now)
        try await database.recordBalance(.entered(1_000, for: loan, now: now), newAccount: loan, now: now)
        let report = try await netWorth(database)
        XCTAssertEqual(report.overview.recordedNetWorth.combinedNetWorth, Decimal(string: "3149.75"))
        XCTAssertFalse(report.balanceExceptions.contains { $0.severity != .info })
        // The stored balance, which custom questions read, agrees.
        let stored = try await database.fetchAccounts()
        XCTAssertEqual(stored.first { $0.id == card.id }?.balance, Decimal(string: "-850.25"))

        // A second entry on the same day replaces the first. An overpaid card counts as money you have.
        try await database.recordBalance(.entered(-20, for: card, now: now.addingTimeInterval(1)), now: now)
        let overpaid = try await netWorth(database)
        XCTAssertEqual(overpaid.overview.recordedNetWorth.combinedNetWorth, 4_020)
    }

    func testOlderFutureAndInvestmentEntriesLeaveTheStoredBalanceAlone() async throws {
        let database = try await database()
        let card = Account(name: "Card", institution: "Demo", kind: .creditCard, balance: 0)
        let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 900)
        try await database.save(accounts: [card, brokerage])
        try await database.recordBalance(.entered(100, for: card, now: now), now: now)
        for offset in [-30.0, 30.0] {
            var entry = BalanceObservation.entered(700, for: card, now: now)
            entry.id = UUID()
            entry.effectiveDate = entry.effectiveDate.addingTimeInterval(offset * 86_400)
            try await database.recordBalance(entry, now: now)
        }
        try await database.recordBalance(.entered(1, for: brokerage, now: now), now: now)
        let stored = try await database.fetchAccounts()
        XCTAssertEqual(stored.first { $0.id == card.id }?.balance, -100)
        XCTAssertEqual(stored.first { $0.id == brokerage.id }?.balance, 900)
        // An account that no longer exists is refused, and nothing is saved.
        let missing = Account(name: "Gone", institution: "Demo", kind: .loan, balance: 0)
        do { try await database.recordBalance(.entered(1, for: missing, now: now)); XCTFail("Saved") } catch {}
        let saved = try await database.fetchBalanceObservations(accountID: missing.id)
        XCTAssertTrue(saved.isEmpty)
    }

    func testImportAsksOnceForANewCardAndSavesWhatIsOwed() async throws {
        var files: [URL] = []
        for (name, day) in [("credit card nov.csv", "11/10/2026"), ("credit card dec.csv", "12/10/2026")] {
            let url = directory.appendingPathComponent(name)
            try "Date,Description,Amount\n\(day),Coffee,-4.50\n".write(to: url, atomically: true, encoding: .utf8)
            files.append(url)
        }
        var plan = try BatchFolderScanner.add(files, to: BatchFolderImportPlan(items: [], existingAccounts: [], existingTransactions: []))
        let card = Account(name: "My card", institution: "Bank", kind: .creditCard, balance: 0)
        for index in plan.items.indices { plan.items[index].selectedAccount = card; plan.items[index].included = true }
        plan = BatchFolderScanner.restagePlan(plan)
        XCTAssertEqual(plan.items.filter(plan.asksForBalance).count, 1)

        let database = try await database()
        plan.balanceEntries[card.id] = "lots"
        do { _ = try await database.commitBatchFolderImport(plan); XCTFail("Accepted a bad amount") } catch {}
        let nothing = try await database.fetchTransactions()
        XCTAssertTrue(nothing.isEmpty) // All or nothing.

        plan.balanceEntries[card.id] = "$1,250.40"
        plan = BatchFolderScanner.restagePlan(plan)
        _ = try await database.commitBatchFolderImport(plan)
        let observations = try await database.fetchBalanceObservations()
        XCTAssertEqual(observations.map(\.signedBalance), [Decimal(string: "-1250.40")])
        let accounts = try await database.fetchAccounts()
        XCTAssertEqual(accounts.first?.balance, Decimal(string: "-1250.40"))

        // An account that already exists is never asked about.
        let again = BatchFolderScanner.restagePlan(BatchFolderImportPlan(items: plan.items, existingAccounts: accounts, existingTransactions: []))
        XCTAssertFalse(again.items.contains(where: again.asksForBalance))
    }

    func testBlankImportBalanceStaysUnknown() async throws {
        let url = directory.appendingPathComponent("credit card.csv")
        try "Date,Description,Amount\n12/10/2026,Coffee,-4.50\n".write(to: url, atomically: true, encoding: .utf8)
        var plan = try BatchFolderScanner.add([url], to: BatchFolderImportPlan(items: [], existingAccounts: [], existingTransactions: []))
        let id = try XCTUnwrap(plan.items.first?.selectedAccount?.id)
        plan.balanceEntries[id] = " "
        let database = try await database()
        _ = try await database.commitBatchFolderImport(plan)
        let observations = try await database.fetchBalanceObservations()
        XCTAssertTrue(observations.isEmpty)
    }

    func testAmountsAreReadAsTyped() {
        for (text, value) in [("$1,234.56", "1234.56"), (" 20 ", "20"), ("-5.1", "-5.1"), ("0", "0")] {
            XCTAssertEqual(BalanceObservation.parseAmount(text), Decimal(string: value), text)
        }
        for text in ["", "abc", "1.234", "1e5", "--2", "NaN"] { XCTAssertNil(BalanceObservation.parseAmount(text), text) }
    }
}
