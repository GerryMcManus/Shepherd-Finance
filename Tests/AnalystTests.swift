import XCTest
@testable import LocalFinanceApp

private actor MockAnalystModel {
    private var requests: [String] = []
    func generate(_ prompt: String) -> String {
        requests.append(prompt)
        if requests.count == 3 { return #"{"answer":"You spent 10 at Example."}"# }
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
        let prompts = await model.allRequests(); XCTAssertEqual(prompts.count, 3)
        XCTAssertEqual(result.answer, "You spent 10 at Example.")
        let summary = try XCTUnwrap(prompts.last)
        XCTAssertTrue(summary.contains(result.sql))
        XCTAssertTrue(summary.contains("Transactions in the last 30 days"))
        XCTAssertTrue(summary.contains("Example"))
        XCTAssertTrue(summary.contains("-10"))
        XCTAssertTrue(prompts[1].contains("previous SQLite query failed"))
    }
    func testNoRowsSkipsSummary() async throws {
        let service = SQLAnalystService(generate: { prompt in
            XCTAssertFalse(prompt.contains("Executed query:"))
            return #"{"sql":"SELECT name FROM accounts"}"#
        }, execute: { _ in [] })
        let result = try await service.answer(question: "List accounts")
        XCTAssertTrue(result.answer.contains("couldn’t find"))
    }

    func testMalformedSummaryKeepsData() async throws {
        let service = SQLAnalystService(generate: { _ in #"{"sql":"SELECT name FROM accounts"}"# },
                                        execute: { _ in [["name": "Checking"]] })
        let result = try await service.answer(question: "List accounts")
        XCTAssertTrue(result.answer.contains("View data"))
        XCTAssertEqual(result.rows.first?["name"], "Checking")
    }

    func testLocalQwenWithSyntheticAccount() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_LOCAL_QWEN"] == "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 71, count: 32))
        try await db.save(accounts: [Account(name: "Checking", institution: "Test", kind: .checking, balance: 425)])
        let service = SQLAnalystService(execute: { try await db.executeReadOnly(sql: $0) })
        let result = try await service.answer(question: "What is the balance of each account?")
        XCTAssertTrue(result.answer.contains("425"))
        XCTAssertFalse(result.answer.uppercased().contains("SELECT "))
    }

    func testAcceptsFormattedSelectButRejectsMultipleStatements() async throws {
        let formatted = SQLAnalystService(generate: { _ in #"{"sql":"SELECT\n name FROM accounts;"}"# },
                                           execute: { sql in
            XCTAssertEqual(sql, "SELECT name FROM accounts")
            return []
        })
        _ = try await formatted.answer(question: "List accounts")
        let multiple = SQLAnalystService(generate: { _ in #"{"sql":"SELECT 1; SELECT 2;"}"# },
                                          execute: { _ in XCTFail("Multiple statements executed"); return [] })
        do {
            _ = try await multiple.answer(question: "test")
            XCTFail("Multiple statements accepted")
        } catch AnalystError.invalidResponse {}
    }

    func testRejectsMutation() async throws {
        let service = SQLAnalystService(generate: { _ in #"{"sql":"DELETE FROM accounts"}"# }, execute: { _ in XCTFail("Mutation must not execute"); return [] })
        do { _ = try await service.answer(question: "test"); XCTFail("Mutation accepted") } catch {}
    }
}
