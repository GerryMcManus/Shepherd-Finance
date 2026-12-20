import AppKit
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
        let session = AnalystSession()
        session.question = "  \n"
        XCTAssertFalse(session.canSubmit)
        session.question = "What stores have I visited?"
        XCTAssertTrue(session.canSubmit)

        let example = SQLAnalystService(
            generate: { prompt in
                prompt.contains("Executed query:") ? #"{"answer":"You visited Example Market."}"#
                    : #"{"sql":"SELECT merchant FROM transactions"}"#
            },
            execute: { _ in [["merchant": "Example Market"]] }
        )
        await session.ask(using: example)
        XCTAssertEqual(session.answer, "You visited Example Market.")
        XCTAssertEqual(session.sql, "SELECT merchant FROM transactions")
        XCTAssertFalse(session.working)

        session.question = "Show my flights"
        let unsupported = SQLAnalystService(
            generate: { _ in #"{"error":"No flight data."}"# },
            execute: { _ in XCTFail("No query was generated"); return [] }
        )
        await session.ask(using: unsupported)
        XCTAssertTrue(session.failed)
        XCTAssertTrue(session.sql.isEmpty)
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertFalse(session.answer.contains("Example Market"))
        XCTAssertFalse(session.working)
    }
}
