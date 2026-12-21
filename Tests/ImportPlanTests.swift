import XCTest
@testable import LocalFinanceApp

final class ImportPlanTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func plan(_ accounts: [Account] = [], history: [ImportBatchRecord] = []) -> BatchFolderImportPlan {
        BatchFolderImportPlan(items: [], existingAccounts: accounts, existingTransactions: [], importHistory: history)
    }

    private func record(_ name: String, _ account: Account, undone: Bool = false) -> ImportBatchRecord {
        ImportBatchRecord(id: UUID(), accountID: account.id, sourceType: "Bank", sourceName: name, fileFingerprint: "", status: "committed",
                          parsedCount: 1, newCount: 1, duplicateCount: 0, conflictCount: 0, skippedCount: 0, dateStart: nil, dateEnd: nil,
                          signSummary: "", balanceEffect: "", createdAt: .now, rolledBackAt: undone ? .now : nil)
    }

    func testAddingFilesKeepsChoicesAndMatchesWaitingFiles() throws {
        let checking = try file("checking.csv", "Date,Description,Amount\n01/10/2026,Coffee,-4.50\n")
        let trades = try file("trades.csv", """
            Run Date,Trade Date,Account Number,Action,Symbol,Quantity,Amount ($),Currency
            01/12/2026,01/12/2026,DEMO9001,YOU BOUGHT Example,VTI,2,-500.00,USD
            """)
        var current = try BatchFolderScanner.add([checking, trades], to: plan())
        XCTAssertEqual(current.needsAttentionCount, 1)
        let account = try XCTUnwrap(current.items.first { $0.fileName == "checking.csv" }?.selectedAccount)
        current.updateNewAccount(id: account.id, name: "Everyday", kind: .checking)

        // The positions file identifies the account the trades were waiting for. The folder holds all three.
        _ = try file("positions.csv", """
            Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value,Cost Basis Total
            DEMO9001,Growth,VTI,Example,10,$250.00,"$2,500.00","$2,100.00"
            """)
        current = try BatchFolderScanner.add([folder], to: current)
        XCTAssertEqual(current.items.count, 3)
        XCTAssertEqual(current.readyCount, 3)
        XCTAssertEqual(current.items.first { $0.fileName == "checking.csv" }?.selectedAccount?.name, "Everyday")
        XCTAssertEqual(current.items.first { $0.fileName == "trades.csv" }?.selectedAccount?.name, "Growth")

        let other = try BatchFolderScanner.add([file("statement.pdf", "x")], to: current)
        XCTAssertEqual(other.unsupportedCount, 1)
        XCTAssertEqual(other.readyCount, 3)
    }

    func testOneChoiceCoversOverlapsBetweenFilesAndSurvivesLaterChanges() async throws {
        // Different date styles make the overlap a likely match rather than an exact duplicate.
        let first = try file("checking-a.csv", "Date,Description,Amount\n2026-01-10,Coffee,-4.50\n2026-01-11,Lunch,-9\n")
        let second = try file("checking-b.csv", "Date,Description,Amount\n01/10/2026,Coffee,-4.50\n01/11/2026,Lunch,-9\n01/12/2026,Bus,-2\n")
        var current = try BatchFolderScanner.add([first, second], to: plan())
        XCTAssertEqual(current.conflictCount, 2)
        XCTAssertEqual(current.sharedResolution, .skip)
        current.resolveAllConflicts(.importAsNew)
        XCTAssertEqual(current.sharedResolution, .importAsNew)
        current.items[1].stagedTransactions?.conflicts[0].resolution = .skip
        current = BatchFolderScanner.restagePlan(current)
        XCTAssertNil(current.sharedResolution)
        XCTAssertEqual(current.items[1].stagedTransactions?.conflicts.map(\.resolution), [.skip, .importAsNew])

        let db = DatabaseManager(directory: folder.appendingPathComponent("db"))
        try await db.open(key: Data(repeating: 9, count: 32))
        let result = try await db.commitBatchFolderImport(current)
        XCTAssertEqual(result.newTransactions, 4)
        XCTAssertEqual(result.skippedTransactions, 1)
    }

    func testEarlierImportsIdentifyAccount() throws {
        let a = Account(name: "Alpha", institution: "Bank", kind: .checking, balance: 0)
        let b = Account(name: "Beta", institution: "Bank", kind: .checking, balance: 0)
        let row = "Date,Description,Amount\n01/10/2026,Coffee,-4.50\n"
        let history = [record("Northbank1234_Activity_20251201.csv", a), record("Northbank5678_Activity_20251201.csv", b),
                       record("export.csv", a), record("Southbank_Jan.csv", b, undone: true)]
        let current = try BatchFolderScanner.add([
            file("Northbank1234_Activity_20260101.csv", row), file("Northbank5678_Activity_20260101.csv", row),
            file("export.csv", row), file("Southbank_Feb.csv", row)
        ], to: plan([a, b], history: history))
        // A generic name or an undone import is not evidence.
        XCTAssertEqual(current.items.map { $0.selectedAccount?.name }, ["Alpha", "Beta", nil, nil])
    }

    func testColumnsSetByHandAndReversedCardCharges() throws {
        let odd = try file("checking-odd.csv", "When;What;Value paid\n23/04/2024;Café;8,50\n")
        var current = try BatchFolderScanner.add([odd], to: plan())
        XCTAssertEqual(current.unsupportedCount, 1)
        let id = current.items[0].id
        XCTAssertThrowsError(try BatchFolderScanner.applySettings(BankCSVParser(), format: .bank, toItem: id, in: current))
        var settings = BankCSVParser(date: "When", description: "What", amount: "Value paid")
        settings.dayFirst = true; settings.decimalComma = true; settings.reverseSign = true
        current = try BatchFolderScanner.applySettings(settings, format: .bank, toItem: id, in: current)
        XCTAssertEqual(current.items[0].parsedRows.map(\.amount), [Decimal(string: "-8.5")!])
        XCTAssertEqual(current.items[0].selectedAccount?.kind, .checking)
        XCTAssertEqual(current.readyCount, 1)

        let card = try file("card.csv", "Date,Description,Amount\n01/10/2026,Shoes,60\n01/11/2026,Lunch,9\n01/12/2026,Payment,-50\n")
        current = try BatchFolderScanner.add([card], to: current)
        let item = try XCTUnwrap(current.items.last)
        XCTAssertTrue(item.chargesLookReversed)
        current = try BatchFolderScanner.applySettings(BankCSVParser(reverseSign: true), format: .bank, toItem: item.id, in: current)
        XCTAssertFalse(try XCTUnwrap(current.items.last).chargesLookReversed)
        XCTAssertEqual(current.items.last?.parsedRows.map(\.amount), [-60, -9, 50])
        XCTAssertEqual(current.items[0].parsedRows.count, 1)
    }

    func testEditingNewAccountUpdatesEveryFileButNeverSavedAccounts() throws {
        let saved = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 5)
        let row = "Date,Description,Amount\n01/10/2026,Coffee,-4.50\n"
        var current = try BatchFolderScanner.add([file("checking-1.csv", row), file("checking-2.csv", row + "01/12/2026,Bus,-2\n"),
                                                  file("savings.csv", row)], to: plan([saved]))
        let id = try XCTUnwrap(current.items[0].selectedAccount?.id)
        current.updateNewAccount(id: id, name: "Joint", kind: .checking)
        current.updateNewAccount(id: saved.id, name: "Hijacked", kind: .loan)
        XCTAssertEqual(current.items.map { $0.selectedAccount?.name }, ["Joint", "Joint", "Savings"])
        XCTAssertEqual(current.items.map { $0.stagedTransactions?.account.name }, ["Joint", "Joint", "Savings"])
        XCTAssertEqual(Set(current.availableAccounts.map(\.name)), ["Joint", "Savings"])
    }
}
