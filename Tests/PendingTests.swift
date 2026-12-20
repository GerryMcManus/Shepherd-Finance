import XCTest
@testable import LocalFinanceApp

final class PendingTests: XCTestCase {
    let account = Account(name: "Checking", institution: "Credit union", kind: .checking, balance: 120)
    let day = Date(timeIntervalSince1970: 1_704_067_200)

    private func hold(_ source: String) -> PendingTransaction {
        PendingTransaction(accountID: account.id, day: day, merchant: "Cafe #5", amount: -12, sourceID: source)
    }

    private func posting(_ offset: Int, amount: Decimal = -12) -> Transaction {
        Transaction(accountID: account.id, postedAt: day.addingTimeInterval(Double(offset) * 86400),
                    merchant: "CAFE 5", amount: amount, sourceID: UUID().uuidString)
    }

    func testSpendingExcludesTransfersAndCredits() {
        let transfer = PendingTransaction(accountID: account.id, day: day, merchant: "Savings", amount: -50,
                                          sourceID: "transfer", isTransfer: true)
        let deposit = PendingTransaction(accountID: account.id, day: day, merchant: "Deposit", amount: 80, sourceID: "credit")
        var payment = posting(0)
        payment.isTransfer = true
        let summary = SpendingSummary(accounts: [account], posted: [payment, posting(0, amount: -20), posting(0, amount: 4)],
                                      pending: [hold("a"), transfer, deposit])
        XCTAssertEqual(summary.pending, 12)
        XCTAssertEqual(summary.total, 32)
    }

    func testBoundariesAndAmbiguity() throws {
        let engine = ReconciliationEngine()
        let last = posting(7)
        var other = posting(1)
        other.accountID = UUID()
        let review = try XCTUnwrap(engine.reviews([hold("a")], available: [
            posting(-1), last, posting(8), other, posting(1, amount: 12)
        ]).first)
        XCTAssertEqual(review.candidates, [last])
        XCTAssertEqual(review.automatic, last.id)
        XCTAssertFalse(review.isStale(on: posting(13).postedAt))
        XCTAssertTrue(review.isStale(on: posting(14).postedAt))
        XCTAssertNil(engine.reviews([hold("a")], available: [last, posting(0)]).first?.automatic)
        XCTAssertTrue(engine.reviews([hold("a"), hold("b")], available: [last]).allSatisfy { $0.automatic == nil })
    }

    func testCSVAndReplayAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 17, count: 32)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        try await store.save(accounts: [account])
        let added = try await store.addPending([hold("a"), hold("a")])
        XCTAssertEqual(added, 1)
        let before = try await store.fetchTransactions()
        XCTAssertTrue(before.isEmpty)
        var invalid = posting(2)
        invalid.accountID = UUID()
        do {
            _ = try await store.importTransactions(account: account, transactions: [posting(1), invalid])
            XCTFail("Expected rollback")
        } catch {}
        let stillPending = try await store.fetchPending()
        XCTAssertEqual(stillPending.map(\.sourceID), ["a"])
        let file = directory.appendingPathComponent("example.csv")
        try "Posting Date,Amount,Description\n01/03/2024,-12.00,CAFE 5\n".write(to: file, atomically: true, encoding: .utf8)
        let rows = try CreditUnionParser().parse(file, accountID: account.id)
        let first = try await store.importTransactions(account: account, transactions: rows, today: posting(3).postedAt)
        XCTAssertEqual(first, 1)
        let reopened = DatabaseManager(directory: directory)
        try await reopened.open(key: key)
        let repeatCount = try await reopened.importTransactions(account: account, transactions: rows)
        let replay = try await reopened.addPending([hold("a")])
        let pending = try await reopened.fetchPending()
        let ledger = try await reopened.fetchTransactions()
        let accounts = try await reopened.fetchAccounts()
        XCTAssertEqual(repeatCount, 0)
        XCTAssertEqual(replay, 0)
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(ledger, rows)
        XCTAssertEqual(SpendingSummary(accounts: accounts, posted: ledger, pending: pending).total, 12)
        XCTAssertEqual(accounts.first?.balance, 120)
    }

    func testLateCSVRequiresReviewEvenForExactMatch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DatabaseManager(directory: directory)
        try await store.open(key: Data(repeating: 11, count: 32))
        try await store.save(accounts: [account])
        let item = hold("stale"), row = posting(1)
        try await store.addPending([item], today: day)
        _ = try await store.importTransactions(account: account, transactions: [row], today: posting(14).postedAt)
        let reviews = try await store.pendingReviews()
        XCTAssertEqual(reviews.first?.candidates, [row])
        try await store.resolvePending(id: item.id, postedID: row.id)
        let open = try await store.fetchPending()
        XCTAssertTrue(open.isEmpty)
    }

    func testManualReviewAndDismissal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DatabaseManager(directory: directory)
        try await store.open(key: Data(repeating: 7, count: 32))
        let tip = posting(1, amount: -15)
        _ = try await store.importTransactions(account: account, transactions: [tip])
        let first = hold("one"), second = hold("two")
        try await store.addPending([first, second])
        let reviews = try await store.pendingReviews()
        XCTAssertEqual(reviews.count, 2)
        XCTAssertEqual(reviews.first?.candidates, [tip])
        try await store.resolvePending(id: first.id, postedID: tip.id)
        do {
            try await store.resolvePending(id: second.id, postedID: tip.id)
            XCTFail("Posting was already linked")
        } catch CSVError.invalid(_) {}
        try await store.resolvePending(id: second.id, postedID: nil)
        let replay = try await store.addPending([first, second])
        let open = try await store.fetchPending()
        let posted = try await store.fetchTransactions()
        XCTAssertTrue(open.isEmpty)
        XCTAssertEqual(replay, 0)
        XCTAssertEqual(posted, [tip])
    }
}
