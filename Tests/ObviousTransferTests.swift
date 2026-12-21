import XCTest
@testable import LocalFinanceApp

final class ObviousTransferTests: XCTestCase {
    private let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 0)
    private let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 0)
    private let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: 0)

    private func row(_ account: Account, _ day: Int, _ merchant: String, _ amount: Decimal, month: Int = 3,
                     category: String? = nil, reviewed: Bool = false) -> Transaction {
        let date = LedgerCalendar.gmt.date(from: DateComponents(year: 2026, month: month, day: day))!
        return Transaction(accountID: account.id, postedAt: date, merchant: merchant, amount: amount, category: category, needsReview: !reviewed)
    }

    private func obvious(_ rows: [Transaction]) -> [TransferCandidate] {
        let accounts = [checking, savings, card]
        return TransferCandidateDetector.obviousMatches(
            in: TransferCandidateDetector.detect(accounts: accounts, transactions: rows), accounts: accounts, transactions: rows)
    }

    func testOnlyClearTransfersAreObvious() {
        let out = row(checking, 5, "Online Transfer to Savings", -500), into = row(savings, 6, "Transfer from Checking", 500)
        XCTAssertEqual(obvious([out, into]).count, 1)
        XCTAssertTrue(obvious([out, into])[0].evidence.contains("Mar 5, 2026"))
        XCTAssertEqual(obvious([row(checking, 5, "Rewards Card Autopay", -80), row(card, 6, "Payment Thank You", 80)]).count, 1)

        let rejected: [(String, [Transaction])] = [
            ("equal amounts without transfer wording", [row(checking, 5, "Shoe Store", -60), row(savings, 6, "Mobile Deposit", 60)]),
            ("only one side reads like a transfer", [out, row(savings, 6, "Mobile Deposit", 500)]),
            ("two possible matches", [out, into, row(card, 6, "Payment Thank You", 500)]),
            ("person-to-person payment", [row(checking, 5, "Zelle transfer to Sam", -500), row(savings, 6, "Zelle transfer from Ana", 500)]),
            ("money leaving a credit card", [row(card, 5, "Transfer fee refund", -500), into]),
            ("different month", [row(checking, 31, "Online Transfer to Savings", -500), row(savings, 1, "Transfer from Checking", 500, month: 4)]),
            ("transfer fee", [row(checking, 5, "Wire transfer", -505), into]),
            ("split payment", [row(checking, 5, "Card Payment 1", -30), row(savings, 5, "Card Payment 2", -50), row(card, 6, "Payment Thank You", 80)]),
            ("user chose another category", [row(checking, 5, "Online Transfer to Savings", -500, category: "Gifts", reviewed: true), into]),
            ("one side missing", [out])
        ]
        for (reason, rows) in rejected { XCTAssertEqual(obvious(rows), [], reason) }
        XCTAssertEqual(obvious([row(checking, 5, "Online Transfer", -500, category: "Transfer", reviewed: true), into]).count, 1)
    }

    func testApprovingTogetherIsAllOrNoneAndUndoesOneByOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 5, count: 32))
        try await db.save(accounts: [checking, savings, card])
        let rows = [row(checking, 5, "Online Transfer to Savings", -500), row(savings, 6, "Transfer from Checking", 500),
                    row(checking, 10, "Rewards Card Autopay", -80), row(card, 11, "Payment Thank You", 80),
                    row(checking, 20, "Shoe Store", -60), row(savings, 21, "Mobile Deposit", 60)]
        try await db.save(transactions: rows)
        let all = try await db.syncTransferCandidates()
        XCTAssertEqual(all.count, 3)
        let clear = Set(TransferCandidateDetector.obviousMatches(in: all, accounts: [checking, savings, card], transactions: rows).map(\.id))
        XCTAssertEqual(clear.count, 2)

        // Asking for a pair that is not obvious changes nothing.
        do {
            try await db.approveObviousTransfers(ids: Set(all.map(\.id)))
            XCTFail("Expected an unclear pair to be refused")
        } catch {}
        var flagged = try await db.fetchTransactions().filter(\.isTransfer)
        XCTAssertTrue(flagged.isEmpty)

        try await db.approveObviousTransfers(ids: clear)
        flagged = try await db.fetchTransactions().filter(\.isTransfer)
        XCTAssertEqual(Set(flagged.map(\.id)), Set(rows.prefix(4).map(\.id)))
        let transfer = try XCTUnwrap(all.first { $0.outflowID == rows[0].id })
        try await db.resolveTransferCandidate(id: transfer.id, decision: .pendingReview)
        flagged = try await db.fetchTransactions().filter(\.isTransfer)
        XCTAssertEqual(Set(flagged.map(\.id)), Set(rows[2...3].map(\.id)))
    }

    func testListThatChangedSinceItWasShownIsRefused() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 6, count: 32))
        try await db.save(accounts: [checking, savings, card])
        try await db.save(transactions: [row(checking, 5, "Online Transfer to Savings", -500), row(savings, 6, "Transfer from Checking", 500)])
        let shown = try await db.syncTransferCandidates()
        try await db.save(transactions: [row(card, 7, "Payment Thank You", 500)])
        do {
            try await db.approveObviousTransfers(ids: Set(shown.map(\.id)))
            XCTFail("Expected a new competing match to be refused")
        } catch {}
        let flagged = try await db.fetchTransactions().filter(\.isTransfer)
        XCTAssertTrue(flagged.isEmpty)
    }
}
