import AppKit
import SwiftUI
import XCTest
@testable import LocalFinanceApp

final class ShepherdUITests: XCTestCase {
    @MainActor
    func testBundledArtworkDecodes() throws {
        for name in ["Shepherd", "Overlook", "Analyst", "Statements", "Outlook"] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "png"), name)
            let image = try XCTUnwrap(NSImage(contentsOf: url), name)
            XCTAssertTrue(image.isValid, name)
        }
    }

    @MainActor
    func testAnalystRejectsBlankDraftAndClearsPreviousResultsOnFailure() async {
        struct Fixture: LocalModelProvider {
            func installedModels() async throws -> [String] { [QwenClient.defaultModel] }
            func complete(prompt: String, model: String) async throws -> String {
                if prompt.contains("Show my flights") { return #"{"error":"No flight data."}"# }
                return prompt.contains("Executed query:") ? #"{"answer":"You visited Example Market."}"#
                    : #"{"sql":"SELECT merchant FROM transactions"}"#
            }
        }
        let session = AnalystSession(provider: Fixture(), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                     execute: { _ in [["merchant": "Example Market"]] }, store: nil)
        await session.refreshModels()
        session.question = "  \n"
        XCTAssertFalse(session.canSubmit)
        session.question = "What stores have I visited?"
        XCTAssertTrue(session.canSubmit)

        await session.ask()
        XCTAssertEqual(session.answer, "You visited Example Market.")
        XCTAssertEqual(session.sql, "SELECT merchant FROM transactions")
        XCTAssertFalse(session.working)

        session.question = "Show my flights"
        await session.ask()
        XCTAssertTrue(session.failed)
        XCTAssertTrue(session.sql.isEmpty)
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertFalse(session.answer.contains("Example Market"))
        XCTAssertFalse(session.working)
    }

    @MainActor
    func testAnalystChatViewLayoutsAtWideAndNarrowWidths() async {
        struct Fixture: LocalModelProvider {
            func installedModels() async throws -> [String] { [QwenClient.defaultModel] }
            func complete(prompt: String, model: String) async throws -> String {
                prompt.contains("Executed query:") ? #"{"answer":"Checking balance is 500."}"#
                    : #"{"sql":"SELECT name, balance FROM accounts"}"#
            }
        }
        let session = AnalystSession(
            provider: Fixture(),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            execute: { _ in [["name": "Checking", "balance": "500"]] },
            store: nil
        )
        await session.refreshModels()
        session.question = "What is my checking balance?"
        await session.ask(clearDraftOnSuccess: true)

        let host = NSHostingView(rootView: AnalystChatView(session: session))
        host.frame = NSRect(x: 0, y: 0, width: 920, height: 700)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize.width > 0, true)

        host.frame = NSRect(x: 0, y: 0, width: 560, height: 700)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(session.turns.count, 1)
    }

    @MainActor
    func testReconciliationViewLayoutsCleanly() {
        let state = AppState()
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 1000)
        state.accounts = [checking]
        state.balanceObservations = [
            BalanceObservation(
                accountID: checking.id,
                effectiveDate: Date(timeIntervalSince1970: 1_700_000_000),
                rawAmount: 1000,
                accountKind: .checking,
                sourceKind: .manual,
                provenance: "Test"
            )
        ]
        let host = NSHostingView(rootView: ReconciliationView().environmentObject(state))
        host.frame = NSRect(x: 0, y: 0, width: 780, height: 600)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.fittingSize.width > 0)
    }

    @MainActor
    func testBatchFolderReviewSheetLayoutsCleanly() {
        let state = AppState()
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 1000)
        state.accounts = [checking]
        let sampleTx = Transaction(accountID: checking.id, postedAt: .now, merchant: "Corner Coffee", amount: Decimal(string: "-4.50")!)
        let staged = ImportStagingEngine.stage(
            account: checking,
            isNewAccount: false,
            parsed: [sampleTx],
            existing: [],
            sourceType: "Bank",
            sourceName: "checking.csv",
            fileFingerprint: "fp",
            signInterpretation: "Negative = outflow"
        )
        let plan = BatchFolderImportPlan(
            folderURL: URL(fileURLWithPath: "/tmp/Statements"),
            items: [
                BatchFolderItem(
                    id: UUID(),
                    url: URL(fileURLWithPath: "/tmp/Statements/checking.csv"),
                    fileName: "checking.csv",
                    fileFingerprint: "fp",
                    format: .bank,
                    accountMatch: .existing(checking, reason: "Filename matches Checking"),
                    selectedAccount: checking,
                    isNewAccount: false,
                    included: true,
                    brokerageNumber: nil,
                    stagedTransactions: staged,
                    positionsSnapshot: nil,
                    investmentHistory: nil,
                    errorMessage: nil
                ),
                BatchFolderItem(
                    id: UUID(),
                    url: URL(fileURLWithPath: "/tmp/Statements/notes.csv"),
                    fileName: "notes.csv",
                    fileFingerprint: "fp2",
                    format: .unsupported,
                    accountMatch: .unresolved(reason: "Unsupported"),
                    selectedAccount: nil,
                    isNewAccount: false,
                    included: false,
                    brokerageNumber: nil,
                    stagedTransactions: nil,
                    positionsSnapshot: nil,
                    investmentHistory: nil,
                    errorMessage: "Missing date column"
                )
            ],
            existingAccounts: [checking],
            existingTransactions: []
        )
        let host = NSHostingView(rootView: BatchFolderReviewSheet(plan: plan).environmentObject(state))
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.fittingSize.width > 0)
    }

    @MainActor
    func testDashboardViewLayoutsEmptyPopulatedNarrowAndSheetsCleanly() {
        // 1. Empty state layout
        let emptyState = AppState()
        let emptyHost = NSHostingView(
            rootView: DashboardView(
                selection: .constant(.dashboard),
                referenceNow: Date(timeIntervalSince1970: 1_797_811_200),
                calculationPolicy: FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
            ).environmentObject(emptyState)
        )
        emptyHost.frame = NSRect(x: 0, y: 0, width: 920, height: 700)
        emptyHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(emptyHost.fittingSize.width > 0)

        // 2. Populated reference-like state + sparse/missing exceptions + pending at wide & narrow widths
        let state = AppState()
        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_000)
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -1_000)
        state.accounts = [checking, card]
        let nov1 = Date(timeIntervalSince1970: 1_793_491_200) // 2026-11-01 00:00:00 UTC
        let dec10 = Date(timeIntervalSince1970: 1_796_860_800) // 2026-12-10 00:00:00 UTC
        let dec15 = Date(timeIntervalSince1970: 1_797_292_800) // 2026-12-15 00:00:00 UTC
        state.transactions = [
            Transaction(accountID: checking.id, postedAt: nov1, merchant: "Payroll", amount: 4_000, category: "Income"),
            Transaction(accountID: checking.id, postedAt: dec10, merchant: "Rent", amount: -1_200, category: "Rent"),
            Transaction(accountID: card.id, postedAt: dec10, merchant: "Market", amount: -300, category: "Groceries"),
            Transaction(accountID: card.id, postedAt: dec10, merchant: "Market Refund", amount: 50, category: "Groceries"),
            Transaction(accountID: checking.id, postedAt: dec10, merchant: "Mystery", amount: -45, category: nil)
        ]
        let pendingItem = PendingTransaction(accountID: card.id, day: dec10, merchant: "Cafe Hold", amount: -40, sourceID: "p-40")
        state.pending = [ReconciliationEngine.Review(item: pendingItem, candidates: [], automatic: nil)]
        state.balanceObservations = [
            BalanceObservation(accountID: checking.id, effectiveDate: nov1, rawAmount: 2_000, accountKind: .checking, sourceKind: .statementImport, provenance: "Nov")
        ]

        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
        let dashHost = NSHostingView(
            rootView: DashboardView(
                selection: .constant(.dashboard),
                transactionQuery: .constant(""),
                referenceNow: dec15,
                calculationPolicy: policy
            ).environmentObject(state)
        )
        dashHost.frame = NSRect(x: 0, y: 0, width: 980, height: 820)
        dashHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(dashHost.fittingSize.width > 0)

        dashHost.frame = NSRect(x: 0, y: 0, width: 540, height: 740)
        dashHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(dashHost.fittingSize.width > 0)

        // 3. Drill-down, runway, and coverage sheets layout cleanly.
        let report = DashboardReport.build(
            snapshot: state.financialSnapshot,
            dateOption: .currentMonthToDate,
            asOf: dec15,
            policy: policy
        )
        let drillHost = NSHostingView(rootView: DashboardDrillDownSheet(result: report.drillDown(for: .category("Groceries")), onJumpToTransactions: { _ in }))
        drillHost.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        drillHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(drillHost.fittingSize.width > 0)

        let runwayHost = NSHostingView(rootView: DashboardRunwaySheet(runway: report.overview.emergencyRunway))
        runwayHost.frame = NSRect(x: 0, y: 0, width: 640, height: 500)
        runwayHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(runwayHost.fittingSize.width > 0)

        let coverageHost = NSHostingView(rootView: DashboardCoverageSheet(report: report))
        coverageHost.frame = NSRect(x: 0, y: 0, width: 660, height: 520)
        coverageHost.layoutSubtreeIfNeeded()
        XCTAssertTrue(coverageHost.fittingSize.width > 0)
    }

    @MainActor
    func testCategoryEditorLaysOut() {
        let state = AppState()
        let account = Account(name: "A", institution: "Bank", kind: .checking, balance: 0)
        let rows: [LedgerRow] = [LedgerRow(accountID: account.id, postedAt: Date(), merchant: "Shop", amount: -5),
                    LedgerRow(accountID: account.id, postedAt: Date(), merchant: "shop", amount: -6)]
        state.accounts = [account]
        state.transactions = rows
        let view = NSHostingView(rootView: CategoryEditorView(edit: CategoryEdit(transactionIDs: [rows[0].id])).environmentObject(state))
        XCTAssertGreaterThan(view.fittingSize.height, 150)
    }
}
