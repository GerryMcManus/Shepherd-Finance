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
}
