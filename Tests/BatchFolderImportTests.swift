import XCTest
import GRDB
@testable import LocalFinanceApp

final class BatchFolderImportTests: XCTestCase {
    func testScanDetectsAllFormatsStagesOverlapsReassignsAndCommitsAtomically() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dbDir = root.appendingPathComponent("db")
        let folder = root.appendingPathComponent("Statements")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Checking part 1 + overlapping part 2 (same folder)
        try """
        Date,Description,Amount
        01/10/2026,Corner Coffee,-4.50
        01/15/2026,Payroll Direct Deposit,2500.00
        01/20/2026,Online Transfer to Savings,-500.00
        """.write(to: folder.appendingPathComponent("checking-2026-part1.csv"), atomically: true, encoding: .utf8)

        // Overlapping Corner Coffee row from part 1 (flagged as possibleOverlap conflict) plus one new row.
        try """
        Date,Description,Amount
        01/10/2026,Corner Coffee,-4.50
        01/22/2026,City Market,-32.10
        """.write(to: folder.appendingPathComponent("checking-2026-part2.csv"), atomically: true, encoding: .utf8)

        // 2. Posted activity (Credit Union / Savings)
        try """
        Transaction ID,Posting Date,Posting Status,Amount,Description,Balance
        cu-1,01/21/2026,Posted,500.00,Transfer from Checking,1500.00
        cu-2,01/25/2026,Posted,4.25,Monthly Interest,1504.25
        """.write(to: folder.appendingPathComponent("savings-2026.csv"), atomically: true, encoding: .utf8)

        // 3. Split Debit/Credit Bank CSV for credit card
        try """
        Date,Description,Debit,Credit
        01/18/2026,Metro Transit,12.00,
        01/24/2026,Card Cashback Reward,,15.00
        """.write(to: folder.appendingPathComponent("credit-card-2026.csv"), atomically: true, encoding: .utf8)

        // 4. Brokerage positions + linked investment trades
        try """
        Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value,Cost Basis Total
        DEMO9001,Brokerage,VTI,"Vanguard Total Stock",10,$250.00,"$2,500.00","$2,100.00"
        DEMO9001,Brokerage,**,Cash,,,150.00,--
        """.write(to: folder.appendingPathComponent("brokerage-positions.csv"), atomically: true, encoding: .utf8)

        try """
        Run Date,Trade Date,Account Number,Action,Symbol,Quantity,Amount ($),Currency
        01/12/2026,01/12/2026,DEMO9001,YOU BOUGHT Vanguard Total Stock (Cash),VTI,2,-500.00,USD
        01/28/2026,,DEMO9001,DIVIDEND RECEIVED,VTI,,12.50,USD
        """.write(to: folder.appendingPathComponent("brokerage-activity.csv"), atomically: true, encoding: .utf8)

        // 5. Generic filename (ambiguous/unresolved) + 6. Unsupported file
        try """
        Date,Description,Amount
        01/29/2026,Bookstore,-18.00
        """.write(to: folder.appendingPathComponent("statement.csv"), atomically: true, encoding: .utf8)

        try """
        Foo,Bar,Baz
        1,2,3
        """.write(to: folder.appendingPathComponent("readme-notes.csv"), atomically: true, encoding: .utf8)

        let db = DatabaseManager(directory: dbDir)
        try await db.open(key: Data(repeating: 41, count: 32))

        var plan = try BatchFolderScanner.scan(
            folderURL: folder,
            existingAccounts: try await db.fetchAccounts(),
            existingTransactions: try await db.fetchTransactions(),
            brokerageLinks: try await db.fetchBrokerageLinks()
        )

        XCTAssertEqual(plan.items.count, 8)
        XCTAssertEqual(plan.unsupportedCount, 1)
        XCTAssertEqual(plan.needsAttentionCount, 1) // statement.csv

        let part1 = try XCTUnwrap(plan.items.first { $0.fileName == "checking-2026-part1.csv" })
        let part2 = try XCTUnwrap(plan.items.first { $0.fileName == "checking-2026-part2.csv" })
        let savings = try XCTUnwrap(plan.items.first { $0.fileName == "savings-2026.csv" })
        let card = try XCTUnwrap(plan.items.first { $0.fileName == "credit-card-2026.csv" })
        let positions = try XCTUnwrap(plan.items.first { $0.fileName == "brokerage-positions.csv" })
        let history = try XCTUnwrap(plan.items.first { $0.fileName == "brokerage-activity.csv" })
        let unresolved = try XCTUnwrap(plan.items.first { $0.fileName == "statement.csv" })
        let unsupported = try XCTUnwrap(plan.items.first { $0.fileName == "readme-notes.csv" })

        XCTAssertEqual(part1.format, .bank)
        XCTAssertEqual(part1.selectedAccount?.kind, .checking)
        XCTAssertEqual(part1.stagedTransactions?.newCount, 3)

        // Part 2 must share the exact same planned Checking account UUID and detect exact overlap duplicate against Part 1.
        XCTAssertEqual(part2.selectedAccount?.id, part1.selectedAccount?.id)
        XCTAssertEqual(part2.stagedTransactions?.duplicateCount, 1)
        XCTAssertEqual(part2.stagedTransactions?.conflictCount, 0)
        XCTAssertEqual(part2.stagedTransactions?.newCount, 1)

        XCTAssertEqual(savings.format, .postedActivity)
        XCTAssertEqual(savings.selectedAccount?.kind, .savings)

        XCTAssertEqual(card.format, .bank)
        XCTAssertEqual(card.selectedAccount?.kind, .creditCard)
        XCTAssertEqual(card.stagedTransactions?.newTransactions.map(\.amount), [-12, 15])

        XCTAssertEqual(positions.format, .brokeragePositions)
        XCTAssertEqual(positions.positionsSnapshot?.total, 2650)

        XCTAssertEqual(history.format, .investmentHistory)
        XCTAssertEqual(history.selectedAccount?.id, positions.selectedAccount?.id)
        XCTAssertEqual(history.investmentHistory?.trades.count, 2)

        XCTAssertEqual(unresolved.format, .bank)
        XCTAssertNil(unresolved.selectedAccount)
        XCTAssertFalse(unresolved.included)

        XCTAssertEqual(unsupported.format, .unsupported)
        XCTAssertFalse(unsupported.included)

        // Assign unresolved statement.csv to Checking and restage.
        let stmtIndex = try XCTUnwrap(plan.items.firstIndex { $0.fileName == "statement.csv" })
        plan.items[stmtIndex].selectedAccount = part1.selectedAccount
        plan.items[stmtIndex].included = true
        plan = BatchFolderScanner.restagePlan(plan)

        XCTAssertEqual(plan.needsAttentionCount, 0)
        XCTAssertEqual(plan.items[stmtIndex].stagedTransactions?.newCount, 1)
        XCTAssertTrue(plan.items[stmtIndex].canCommit)

        // Commit all 7 ready items in one atomic write.
        let result = try await db.commitBatchFolderImport(plan)
        XCTAssertEqual(result.committedFiles, 7)
        // Checking part1 (3) + part2 (1 new, 1 conflict skipped) + savings (2) + card (2) + statement (1) = 9
        XCTAssertEqual(result.newTransactions, 9)
        XCTAssertEqual(result.positionsImported, 2)
        XCTAssertEqual(result.investmentTradesAdded, 2)
        XCTAssertEqual(result.batchIDs.count, 5)
        XCTAssertGreaterThanOrEqual(result.transferCandidatesCount, 1)

        let accounts = try await db.fetchAccounts()
        XCTAssertEqual(accounts.count, 4) // Checking, Savings, Credit Card, Brokerage
        let tx = try await db.fetchTransactions()
        XCTAssertEqual(tx.count, 9)
        let holdings = try await db.fetchHoldings()
        XCTAssertEqual(holdings.count, 2)
        let links = try await db.fetchBrokerageLinks()
        XCTAssertEqual(links.values.sorted(), ["DEMO9001"])
    }

    func testAmbiguousAccountMatchNeedsReviewAndAtomicFailureRollsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dbDir = root.appendingPathComponent("db")
        let folder = root.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let c1 = Account(name: "Primary Checking", institution: "Bank", kind: .checking, balance: 100)
        let c2 = Account(name: "Travel Checking", institution: "Bank", kind: .checking, balance: 200)
        let b1 = Account(name: "Main Brokerage", institution: "Brokerage", kind: .brokerage, balance: 0)

        let db = DatabaseManager(directory: dbDir)
        try await db.open(key: Data(repeating: 42, count: 32))
        try await db.save(accounts: [c1, c2, b1])

        // Two existing checking accounts make "checking-jan.csv" ambiguous.
        try """
        Date,Description,Amount
        02/01/2026,Bakery,-9.00
        """.write(to: folder.appendingPathComponent("checking-jan.csv"), atomically: true, encoding: .utf8)

        let plan = try BatchFolderScanner.scan(
            folderURL: folder,
            existingAccounts: [c1, c2, b1],
            existingTransactions: [],
            brokerageLinks: [:]
        )
        XCTAssertEqual(plan.items.count, 1)
        if case .ambiguous(let candidates, _) = plan.items[0].accountMatch {
            XCTAssertEqual(candidates.count, 2)
        } else {
            XCTFail("Expected ambiguous match when two checking accounts exist")
        }
        XCTAssertFalse(plan.items[0].included)

        // Build a plan containing one valid bank import AND one mismatched investment history
        // to prove atomic rollback when the second item fails mid-commit.
        try """
        Run Date,Trade Date,Account Number,Action,Symbol,Quantity,Amount ($),Currency
        02/01/2026,02/01/2026,WRONG999,YOU BOUGHT Example,ABC,1,-100.00,USD
        """.write(to: folder.appendingPathComponent("bad-trades.csv"), atomically: true, encoding: .utf8)

        let activity = try XCTUnwrap(try ActivityFile(folder.appendingPathComponent("bad-trades.csv")))
        let invalidHistory = try InvestmentHistoryParser.parse(activity, accountID: b1.id, linkedNumber: "WRONG999")
        let parsedBank = try BankCSVParser().parse(folder.appendingPathComponent("checking-jan.csv"), accountID: c1.id)
        let stagedBank = ImportStagingEngine.stage(
            account: c1,
            isNewAccount: false,
            parsed: parsedBank,
            existing: [],
            sourceType: "Bank",
            sourceName: "checking-jan.csv",
            fileFingerprint: "fp1",
            signInterpretation: "Standard signed ledger"
        )

        let failingPlan = BatchFolderImportPlan(
            folderURL: folder,
            items: [
                BatchFolderItem(
                    id: UUID(),
                    url: folder.appendingPathComponent("checking-jan.csv"),
                    fileName: "checking-jan.csv",
                    fileFingerprint: "fp1",
                    format: .bank,
                    accountMatch: .existing(c1, reason: "Assigned"),
                    selectedAccount: c1,
                    isNewAccount: false,
                    included: true,
                    brokerageNumber: nil,
                    stagedTransactions: stagedBank,
                    positionsSnapshot: nil,
                    investmentHistory: nil,
                    errorMessage: nil
                ),
                BatchFolderItem(
                    id: UUID(),
                    url: folder.appendingPathComponent("bad-trades.csv"),
                    fileName: "bad-trades.csv",
                    fileFingerprint: "fp2",
                    format: .investmentHistory,
                    accountMatch: .existing(b1, reason: "Manual"),
                    selectedAccount: b1,
                    isNewAccount: false,
                    included: true,
                    brokerageNumber: "WRONG999",
                    stagedTransactions: nil,
                    positionsSnapshot: nil,
                    investmentHistory: invalidHistory,
                    errorMessage: nil
                )
            ],
            existingAccounts: [c1, c2, b1],
            existingTransactions: []
        )

        do {
            _ = try await db.commitBatchFolderImport(failingPlan)
            XCTFail("Expected mismatched brokerage link to throw and roll back entire batch")
        } catch {
            let committedTx = try await db.fetchTransactions()
            XCTAssertTrue(committedTx.isEmpty)
            let batches = try await db.fetchImportBatches()
            XCTAssertTrue(batches.isEmpty)
        }
    }
}
