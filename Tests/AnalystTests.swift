import XCTest
@testable import LocalFinanceApp

private actor MockAnalystModel {
    private var requests: [String] = []
    func generate(_ prompt: String) -> String {
        requests.append(prompt)
        if requests.count == 1 { return #"{"sql":"SELECT UNIX_TIMESTAMP(NOW()) FROM transactions"}"# }
        return #"{"sql":"SELECT merchant, amount FROM transactions WHERE postedAt >= CAST(strftime('%s', 'now', '-30 days') AS INTEGER)"}"#
    }
    func allRequests() -> [String] { requests }
}

final class AnalystTests: XCTestCase {
    func testRetriesInvalidSQLiteAndReturnsResults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 71, count: 32))
        let account = Account(name: "Test", institution: "Test", kind: .checking, balance: 0)
        try await db.save(accounts: [account])
        try await db.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Example", amount: -10)])
        let model = MockAnalystModel()
        let service = SQLAnalystService(generate: { await model.generate($0) }, execute: { try await db.executeReadOnly(sql: $0) })
        let result = try await service.answer(question: "Transactions in the last 30 days")
        XCTAssertEqual(result.rows.count, 1)
        let prompts = await model.allRequests(); XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[1].contains("previous SQLite query failed"))
    }
    func testRejectsMutation() async throws {
        let service = SQLAnalystService(generate: { _ in #"{"sql":"DELETE FROM accounts"}"# }, execute: { _ in XCTFail("Mutation must not execute"); return [] })
        do { _ = try await service.answer(question: "test"); XCTFail("Mutation accepted") } catch {}
    }
}
