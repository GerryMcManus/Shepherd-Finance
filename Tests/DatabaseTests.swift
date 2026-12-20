import XCTest
import GRDB
@testable import LocalFinanceApp

final class DatabaseTests: XCTestCase {
    func testLegacyLinksAndDuplicateProtectionSurviveUpgrade() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 42, count: 32)
        let account = Account(name: "Test", institution: "Example", kind: .brokerage, balance: 10)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        try await store.importBrokeragePositions(account: account, brokerageNumber: "DEMO", holdings: [])
        var row = Transaction(accountID: account.id, postedAt: Date(), merchant: "Example", amount: 1, sourceID: "legacy|\(account.id.uuidString)|sample")
        try await store.save(transactions: [row])

        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let legacy = try DatabaseQueue(path: directory.appendingPathComponent("finance.sqlite").path, configuration: config)
        try await legacy.write { db in
            try db.execute(sql: """
                ALTER TABLE brokerage_account_links RENAME TO example_account_links;
                ALTER TABLE example_account_links RENAME COLUMN brokerageNumber TO exampleNumber;
                UPDATE grdb_migrations SET identifier = 'v2_example_positions' WHERE identifier = 'v3_generic_imports';
                """)
        }
        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        row.id = UUID()
        row.sourceID = "credit-union|\(account.id.uuidString)|sample"
        let count = try await upgraded.importTransactions(account: account, transactions: [row])
        XCTAssertEqual(count, 0)
        do {
            try await upgraded.importBrokeragePositions(account: account, brokerageNumber: "OTHER", holdings: [])
            XCTFail("Existing account link was lost")
        } catch CSVError.invalid(_) {}
    }

    func testEncryptedPersistenceAndReadOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 42, count: 32)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        let account = Account(name: "Test", institution: "Example", kind: .checking, balance: 123.45)
        try await store.save(accounts: [account])
        try await store.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Test merchant", amount: -12.34)])
        let second = DatabaseManager(directory: directory)
        try await second.open(key: key)
        let accounts = try await second.fetchAccounts()
        let transactions = try await second.fetchTransactions()
        XCTAssertEqual(accounts.first?.balance, 123.45)
        XCTAssertEqual(transactions.first?.merchant, "Test merchant")
        let rows = try await second.executeReadOnly(sql: "SELECT name FROM accounts")
        XCTAssertEqual(rows.count, 1)
        do { _ = try await second.executeReadOnly(sql: "DELETE FROM accounts"); XCTFail("Write accepted") } catch {}
        let encrypted = try Data(contentsOf: directory.appendingPathComponent("finance.sqlite"))
        XCTAssertFalse(encrypted.starts(with: Data("SQLite format 3".utf8)))
        let wrong = DatabaseManager(directory: directory)
        do { try await wrong.open(key: Data(repeating: 1, count: 32)); XCTFail("Wrong key accepted") } catch {}
        try await wrong.validateRecoveryKey(key)
        do { try await wrong.validateRecoveryKey(Data(repeating: 1, count: 32)); XCTFail("Wrong recovery key accepted") } catch {}
    }
}
