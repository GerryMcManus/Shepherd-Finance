import XCTest
@testable import LocalFinanceApp

final class CreditUnionTests: XCTestCase {
    func testPostedTransactionsAndStableIDs() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let header = "Transaction ID,Posting Date,Effective Date,Transaction Type,Posting Status,Amount,Check Number,Reference Number,Description,Transaction Category,Type,Balance,Memo,Extended Description\n"
        let row = "\"id,123\",03/15/2024,,Debit,Posted,-8.75000,,123,Example,Supplies,Debit Card,250.25000,,\"Purchase, Example\"\n"
        try (header + row).write(to: url, atomically: true, encoding: .utf8)
        let accountID = UUID(); let first = try CreditUnionParser().parse(url, accountID: accountID); let second = try CreditUnionParser().parse(url, accountID: accountID)
        XCTAssertEqual(first.count, 1); XCTAssertEqual(first[0].amount, Decimal(string: "-8.75")); XCTAssertEqual(first[0].merchant, "Example"); XCTAssertEqual(first[0].category, "Supplies"); XCTAssertEqual(first[0].memo, "Purchase, Example"); XCTAssertEqual(first[0].sourceID, second[0].sourceID)
        try (header + row + row).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CreditUnionParser().parse(url, accountID: accountID))
        try (header + row.replacingOccurrences(of: ",Posted,", with: ",Pending,")).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CreditUnionParser().parse(url, accountID: accountID))
    }
    func testImportDeduplicatesAndPreservesBalance() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 42, count: 32))
        let account = Account(name: "Checking", institution: "Credit union", kind: .checking, balance: 250.25)
        try await db.save(accounts: [account])
        let transaction = Transaction(accountID: account.id, postedAt: Date(), merchant: "Example", amount: -8.75, sourceID: "credit-union|test-id")
        try await db.save(transactions: [transaction]); try await db.save(transactions: [transaction])
        let saved = try await db.fetchTransactions(); let accounts = try await db.fetchAccounts()
        XCTAssertEqual(saved.count, 1); XCTAssertEqual(accounts.first?.balance, Decimal(string: "250.25"))
    }
    func testSpecificValidationAndExtendedDescription() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let header = "Transaction ID,Posting Date,Posting Status,Amount,Description,Extended Description\n"
        try (header + "id1,1/2/2024,Posted,-8.75,,Example purchase\n").write(to: url, atomically: true, encoding: .utf8)
        let rows = try CreditUnionParser().parse(url, accountID: UUID()); XCTAssertEqual(rows.first?.merchant, "Example purchase")
        for (line, expected) in [("id1,02/30/2024,Posted,-8.75,Example,\n", "Posting Date"), ("id1,01/02/2024,Posted,invalid,Example,\n", "Amount"), ("id1,01/02/2024,Posted,8.75,,\n", "Description")] {
            try (header + line).write(to: url, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try CreditUnionParser().parse(url, accountID: UUID())) { XCTAssertTrue($0.localizedDescription.contains(expected)) }
        }
    }
}
