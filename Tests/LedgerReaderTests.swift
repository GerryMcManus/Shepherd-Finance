import XCTest
import GRDB
@testable import LocalFinanceApp

final class LedgerReaderTests: XCTestCase {
    private func withLedger(_ test: (LedgerReader) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 13, count: 32)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        let path = directory.appendingPathComponent("finance.sqlite").path
        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let writer = try DatabaseQueue(path: path, configuration: config)
        try await writer.write { db in
            try db.execute(sql: """
                CREATE TABLE private_notes (secret TEXT);
                INSERT INTO private_notes VALUES ('fictional secret');
                ALTER TABLE accounts ADD COLUMN private_note TEXT;
                WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<600)
                INSERT INTO accounts SELECT i, 'Sample', 'Demo', 'checking', '2', 1, 'hidden' FROM n;
                """)
        }
        try await test(LedgerReader(path: path, key: key))
    }

    func testAuthorizerAndSingleStatement() async throws {
        try await withLedger { reader in
            for sql in [
                "DELETE FROM accounts", "SELECT 1; SELECT 2", "SELECT 1\0; DELETE FROM accounts",
                "SELECT secret FROM private_notes", "SELECT COUNT(*) FROM private_notes",
                "SELECT name FROM accounts JOIN private_notes ON 1",
                "SELECT (SELECT secret FROM main.private_notes) FROM accounts",
                "SELECT name FROM accounts WHERE EXISTS (SELECT 1 FROM private_notes)",
                "SELECT name FROM accounts UNION SELECT secret FROM private_notes",
                "SELECT private_note FROM accounts", "SELECT * FROM accounts",
                "SELECT name FROM accounts ORDER BY private_note", "SELECT rowid FROM accounts",
                "SELECT sourceID FROM transactions", "SELECT brokerageNumber FROM brokerage_account_links",
                "SELECT * FROM analyst_threads", "SELECT * FROM analyst_turns", "SELECT * FROM analyst_ledger_state",
                "SELECT * FROM import_batches", "SELECT * FROM import_batch_items", "SELECT * FROM balance_observations", "SELECT * FROM transfer_candidates",
                "SELECT sql FROM sqlite_master", "SELECT * FROM pragma_table_info('accounts')",
                "SELECT sqlite_version()", "SELECT randomblob(10)", "SELECT load_extension('fictional')",
                "SELECT name FROM accounts WHERE id = ?"
            ] {
                do {
                    _ = try await reader.read(sql)
                    XCTFail("Accepted \(sql)")
                } catch let error as LedgerReadError {
                    XCTAssertFalse(error.localizedDescription.contains("private"))
                }
            }
            let total = try await reader.read("SELECT COUNT(*) AS n, SUM(CAST(balance AS REAL)) AS amount FROM accounts")
            XCTAssertEqual(total.rows, [["n": "600", "amount": "1200.0"]])
            let joined = try await reader.read("SELECT COUNT(a.id) AS n FROM accounts a LEFT JOIN transactions t ON t.accountID=a.id")
            XCTAssertEqual(joined.rows, [["n": "600"]])
        }
    }

    func testRowByteAndContextLimits() async throws {
        try await withLedger { reader in
            let query = "SELECT name FROM accounts"
            let partial = try await reader.read(query)
            XCTAssertEqual(partial.rows.count, 500)
            XCTAssertTrue(partial.truncated)
            let exact = try await reader.read(query + " LIMIT 500")
            XCTAssertFalse(exact.truncated)
            let bytes = try JSONEncoder().encode(Array(exact.rows.prefix(2))).count
            let small = try await reader.read(query, limits: .init(bytes: bytes))
            XCTAssertEqual(small.rows.count, 2)
            XCTAssertTrue(small.truncated)
            let service = SQLAnalystService(generate: { prompt in
                XCTAssertFalse(prompt.contains("Executed query:"))
                return #"{"sql":"SELECT name FROM accounts"}"#
            }, execute: { try await reader.read($0) })
            let result = try await service.answer(question: "Names")
            XCTAssertTrue(result.answer.contains("Partial"))
            XCTAssertEqual(result.rows.count, 500)

            let summary = SQLAnalystService(generate: { prompt in
                if prompt.contains("Executed query:") {
                    XCTAssertTrue(prompt.contains("First 50 of 60"))
                    return #"{"answer":"Sample"}"#
                }
                return #"{"sql":"SELECT name FROM accounts LIMIT 60"}"#
            }, execute: { try await reader.read($0) })
            let sampled = try await summary.answer(question: "Names")
            XCTAssertTrue(sampled.answer.contains("50 of 60"))
            XCTAssertEqual(sampled.rows.count, 60)
        }
    }

    func testOversizeRowAndMultibyteModelSample() async throws {
        try await withLedger { reader in
            let large = String(repeating: "🙂", count: 2001)
            let query = "SELECT '\(large)' AS name"
            let limited = try await reader.read(query, limits: .init(bytes: 8000))
            XCTAssertTrue(limited.truncated)
            XCTAssertTrue(limited.rows.isEmpty)
            let service = SQLAnalystService(generate: { prompt in
                if prompt.contains("Executed query:") {
                    XCTAssertTrue(prompt.contains("First 1 of 2"))
                    XCTAssertFalse(prompt.contains(large))
                    return #"{"answer":"First"}"#
                }
                return #"{"sql":"SELECT name FROM accounts LIMIT 2"}"#
            }, execute: { _ in [["name": "First"], ["name": large]] })
            let sampled = try await service.answer(question: "List")
            XCTAssertEqual(sampled.rows.count, 2)
            XCTAssertTrue(sampled.answer.contains("1 of 2"))
        }
    }

    func testDeniedReadAndExhaustionNeverRepair() async throws {
        for failure in [LedgerReadError.forbidden, .exhausted] {
            let service = SQLAnalystService(generate: { prompt in
                XCTAssertFalse(prompt.contains("previous SQLite query failed"))
                return #"{"sql":"SELECT name FROM accounts"}"#
            }, execute: { _ in throw failure })
            do {
                _ = try await service.answer(question: "List")
                XCTFail("Unexpected success")
            } catch let error as LedgerReadError {
                XCTAssertEqual(error, failure)
            }
        }
    }

    func testInterruptAndReuse() async throws {
        try await withLedger { reader in
            let slow = "SELECT count(*) FROM accounts a CROSS JOIN accounts b CROSS JOIN accounts c"
            for limits in [LedgerReader.Limits(steps: 2000), .init(steps: .max, time: .milliseconds(5))] {
                do {
                    _ = try await reader.read(slow, limits: limits)
                    XCTFail("Exceeded budget")
                } catch LedgerReadError.exhausted {}
            }
            let task = Task { try await reader.read(slow, limits: .init(steps: .max)) }
            try await Task.sleep(for: .milliseconds(20))
            let start = ContinuousClock.now
            task.cancel()
            do { _ = try await task.value; XCTFail("Ignored cancellation") } catch is CancellationError {}
            XCTAssertLessThan(start.duration(to: .now), .seconds(1))
            let next = try await reader.read("SELECT 1 AS ok")
            XCTAssertEqual(next.rows, [["ok": "1"]])
        }
    }

    func testNullZeroEmptyAndSafeRepair() async throws {
        try await withLedger { reader in
            let service = SQLAnalystService(generate: { prompt in
                if prompt.contains("previous SQLite query failed") {
                    XCTAssertFalse(prompt.contains("fictional_bad_identifier"))
                    return #"{"sql":"SELECT SUM(amount) AS total FROM transactions"}"#
                }
                XCTAssertFalse(prompt.contains("Executed query:"))
                return #"{"sql":"SELECT fictional_bad_identifier FROM accounts"}"#
            }, execute: { try await reader.read($0) })
            let result = try await service.answer(question: "Total")
            XCTAssertTrue(result.answer.contains("NULL"))
            XCTAssertEqual(result.rows, [["total": "Unavailable (NULL)"]])
            let zero = try await reader.read("SELECT count(*) AS n FROM transactions")
            XCTAssertEqual(zero.rows, [["n": "0"]])
            let empty = try await reader.read("SELECT amount FROM transactions")
            XCTAssertTrue(empty.rows.isEmpty)
        }
    }
}
