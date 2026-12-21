import XCTest
@testable import LocalFinanceApp

private actor QuietModel: LocalModelProvider {
    private(set) var prompts: [String] = []
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) async -> String {
        prompts.append(prompt)
        return #"{"observation":""}"#
    }
}

/// Which questions stop for a full review, and which are answered directly.
final class ReviewDetectionTests: XCTestCase {
    private let affects = "Just do you think it would affect my overall finances"

    func testPropertyQuestionsAskForAReviewHoweverTheyAreWorded() {
        for question in [
            "Should I buy a second property?", "Can I afford a second home?", "Is a second home affordable?",
            "Would a second home be affordable for me?", "What if I got a second home?", "Can I get a second home?",
            "Would getting a second home affect my finances?", "How would a second home affect my overall finances?",
            "I’m thinking about a vacation home", "What if we bought a bigger house?", "Tell me about affording a second home",
            "Is a second property smart?", "How are my overall finances?", affects
        ] {
            XCTAssertNotNil(ReviewPolicy.reason(for: question), question)
        }
    }

    func testEverydayQuestionsDoNotAskForAReview() {
        for question in [
            "Can I afford a $500 bike?", "What did I buy at Home Depot?", "How much did I spend on home insurance?",
            "Can I see a home improvement breakdown?", "Did I buy a home office chair?", "How much did I spend on my second home last month?",
            "Show transactions for my rental property", "How much was my mortgage last month?", "Would you show my groceries?",
            "Did my spending go up this month?", "What is my net worth?"
        ] {
            XCTAssertNil(ReviewPolicy.reason(for: question), question)
        }
    }

    func testFollowUpKeepsTheTopicOnlyWhileItIsStillTheTopic() {
        let home = "Can I afford a second home?"
        for question in ["Would it affect my savings?", "Should I do it?", "Could I still afford it?", affects] {
            XCTAssertNotNil(ReviewPolicy.reason(for: question, after: [home]), question)
        }
        XCTAssertNotNil(ReviewPolicy.reason(for: "Is it worth it?", after: [home, "Would it affect my savings?"]))
        // No topic, a new topic, and requests to look at the answer already given.
        XCTAssertNil(ReviewPolicy.reason(for: "Would it affect my savings?"))
        XCTAssertNil(ReviewPolicy.reason(for: "Would it affect my savings?", after: [home, "How much did I spend on groceries?"]))
        for question in ["Would that include groceries?", "Can I see it by category?", "How much did I spend last month?", "What is my runway?",
                         "Can I spend more this month?"] {
            XCTAssertNil(ReviewPolicy.reason(for: question, after: [home]), question)
        }
    }

    @MainActor
    func testFollowUpNeedsItsOwnApprovalAndReadsNothingFirst() async throws {
        let model = QuietModel()
        let checking = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 5_000)
        let snapshot = FinancialLedgerSnapshot(accounts: [checking], transactions: [], pendingTransactions: [], balanceObservations: [], holdings: [])
        let session = AnalystSession(
            provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!,
            execute: { _ in XCTFail("Read the ledger with SQL"); return [] }, store: nil,
            toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) })
        )
        await session.refreshModels(); session.briefAnswers = true
        session.selectModel("fake:9b")
        func ask(_ question: String) async -> ConversationTurn? {
            session.question = question
            await session.ask(clearDraftOnSuccess: true)
            return session.turns.last
        }

        let first = await ask("Would a second home be affordable for me?")
        XCTAssertEqual(first?.status, .reviewRequired)
        await session.approveReview()
        XCTAssertEqual(session.turns.last?.status, .completed)
        let before = await model.prompts.count

        let followUp = await ask("Would it affect my savings?")
        XCTAssertEqual(session.turns.count, 2)
        XCTAssertEqual(followUp?.status, .reviewRequired)
        XCTAssertEqual(followUp?.evidence.isEmpty, true)
        XCTAssertNotNil(session.pendingReview)
        let after = await model.prompts.count
        XCTAssertEqual(after, before)

        // A cancelled review leaves the topic in place, still without permission.
        await session.cancelReview()
        let again = await ask("Should I do it?")
        XCTAssertEqual(again?.status, .reviewRequired)

        session.newThread()
        let fresh = await ask("Should I do it?")
        XCTAssertNotEqual(fresh?.status, .reviewRequired)
    }
}
