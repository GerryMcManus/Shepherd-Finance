import XCTest
@testable import LocalFinanceApp

final class InboxIntegrationTests: XCTestCase {
    @MainActor func testInboxDiscoveryAndFileEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appendingPathComponent("existing.csv")
        try "header\n".write(to: existing, atomically: true, encoding: .utf8)
        let watcher = InboxFolderWatcher(folder: directory)
        var callbacks = 0
        try watcher.start { callbacks += 1 }
        XCTAssertEqual(try watcher.files().map(\.lastPathComponent), ["existing.csv"])
        let newFile = directory.appendingPathComponent("new.csv")
        try "header\n".write(to: newFile, atomically: true, encoding: .utf8)
        for _ in 0..<50 { if callbacks > 1 { break }; try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThan(callbacks, 1)
        XCTAssertEqual(try watcher.files().count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path))
    }
    func testAtomicImportAndRepeat() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 22, count: 32))
        let account = Account(name: "Test", institution: "Credit union", kind: .checking, balance: 20)
        let invalid = Transaction(accountID: UUID(), postedAt: Date(), merchant: "Test", amount: -1, sourceID: "invalid")
        do { _ = try await db.importTransactions(account: account, transactions: [invalid]); XCTFail("Invalid foreign key accepted") } catch {}
        let afterFailure = try await db.fetchAccounts(); XCTAssertTrue(afterFailure.isEmpty)
        let transaction = Transaction(accountID: account.id, postedAt: Date(), merchant: "Test", amount: -1, sourceID: "valid")
        let first = try await db.importTransactions(account: account, transactions: [transaction])
        let second = try await db.importTransactions(account: account, transactions: [transaction])
        XCTAssertEqual(first, 1); XCTAssertEqual(second, 0)
        let saved = try await db.fetchAccounts(); XCTAssertEqual(saved.first?.balance, 20)
    }
    func testEachInstitutionFromCSVToEncryptedStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 31, count: 32))
        let cases: [(String, String, any TransactionParser)] = [
            ("Bank", "Transaction Date,Description,Debit,Credit\n03/15/2024,Example,8.75,\n", BankCSVParser()),
            ("Credit union", "Transaction ID,Posting Date,Posting Status,Amount,Description\ntest-1,03/15/2024,Posted,-8.75,Example\n", CreditUnionParser()),
            ("Brokerage", "Run Date,Account,Account Number,Action,Description,Amount ($)\n03/15/2024,Test,DEMO0001,BUY,Example,-8.75\n", BrokerageCSVParser())
        ]
        for (institution, csv, parser) in cases {
            let file = directory.appendingPathComponent(UUID().uuidString + ".csv")
            try csv.write(to: file, atomically: true, encoding: .utf8)
            let account = Account(name: "Test", institution: institution, kind: .checking, balance: 0)
            let parsed = try parser.parse(file, accountID: account.id)
            let added = try await db.importTransactions(account: account, transactions: parsed)
            let duplicate = try await db.importTransactions(account: account, transactions: parsed)
            XCTAssertEqual(added, 1); XCTAssertEqual(duplicate, 0)
        }
        let reopened = DatabaseManager(directory: directory); try await reopened.open(key: Data(repeating: 31, count: 32))
        let saved = try await reopened.fetchTransactions(); XCTAssertEqual(saved.count, 3)
        XCTAssertTrue(saved.allSatisfy { $0.amount == Decimal(string: "-8.75") })
    }
}
