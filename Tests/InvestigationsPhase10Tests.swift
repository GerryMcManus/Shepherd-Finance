import AppKit
import GRDB
import SwiftUI
import XCTest
@testable import LocalFinanceApp

/// Fictional ledger with a November spending spike. "Today" is 21 December 2026.
private struct Spike {
    static let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    static let today = day(2026, 12, 21).addingTimeInterval(43_200)
    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        LedgerDay(year: year, month: month, day: day)!.startOfDay(in: LedgerCalendar.gmt)
    }

    let checking = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 6_000)
    let card = Account(name: "Demo Card", institution: "Demo", kind: .creditCard, balance: -500)
    let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 3_000)
    var accounts: [Account] { [checking, card, brokerage] }

    /// Regular months cost 1,560. November adds 80 of groceries, 40 of dining and a 900 sofa: 2,580.
    var transactions: [LedgerRow] {
        var rows: [LedgerRow] = []
        for month in 7...11 {
            rows.append(LedgerRow(accountID: checking.id, postedAt: Self.day(2026, month, 1), merchant: "Employer", amount: 4_000, category: "Income"))
            rows.append(LedgerRow(accountID: checking.id, postedAt: Self.day(2026, month, 2), merchant: "Oak Rent", amount: -1_200, category: "Rent"))
            rows.append(LedgerRow(accountID: card.id, postedAt: Self.day(2026, month, 6), merchant: "Green Market", amount: -150, category: "Groceries"))
            rows.append(LedgerRow(accountID: card.id, postedAt: Self.day(2026, month, 20), merchant: "Green Market", amount: month == 11 ? -230 : -150, category: "Groceries"))
            rows.append(LedgerRow(accountID: card.id, postedAt: Self.day(2026, month, 12), merchant: "Corner Cafe", amount: month == 11 ? -100 : -60, category: "Dining"))
        }
        rows.append(LedgerRow(accountID: card.id, postedAt: Self.day(2026, 11, 14), merchant: "Sofa World", amount: -900, category: "Home"))
        rows.append(LedgerRow(accountID: checking.id, postedAt: Self.day(2026, 12, 3), merchant: "Oak Rent", amount: -1_200, category: "Rent"))
        return rows
    }
    var observations: [BalanceObservation] {
        accounts.map {
            BalanceObservation(accountID: $0.id, effectiveDate: Self.day(2026, 12, 15).addingTimeInterval(86_399), rawAmount: abs($0.balance),
                               accountKind: $0.kind, debtConvention: $0.kind == .creditCard ? .positiveMeansDebt : .signed,
                               sourceKind: .manual, provenance: "Test")
        }
    }
    var holdings: [Holding] {
        [Holding(accountID: brokerage.id, symbol: "DEMO", name: "Demo Fund", quantity: 10, costBasis: 2_500, marketPrice: 300, currentValue: 3_000)]
    }
    var snapshot: FinancialLedgerSnapshot {
        FinancialLedgerSnapshot(accounts: accounts, transactions: transactions, balanceObservations: observations, holdings: holdings)
    }
}

private actor ScriptedModel: LocalModelProvider {
    var replies: [String]
    private(set) var prompts: [String] = []
    private let delay: Duration
    init(_ replies: [String] = [], delay: Duration = .zero) { self.replies = replies; self.delay = delay }
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) async -> String {
        prompts.append(prompt)
        if delay > .zero { try? await Task.sleep(for: delay) }
        return replies.isEmpty ? #"{"done":true}"# : replies.removeFirst()
    }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
final class InvestigationsPhase10Tests: XCTestCase {
    private let why = "Why did my spending go up in November?"
    private let sofa = "Sofa World"

    private func makeSession(
        _ model: ScriptedModel, mode: AnalystMode = .balanced, snapshot: Box<FinancialLedgerSnapshot> = Box(Spike().snapshot),
        revision: Box<Int64> = Box(1), store: (any ConversationStore)? = nil, queries: Box<[String]> = Box([]), readLimit: Int? = nil
    ) async -> AnalystSession {
        let session = AnalystSession(
            provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!,
            execute: { queries.value.append($0); return [] }, store: store, clock: { Spike.today },
            toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot.value, revision: revision.value) }, policy: Spike.policy,
                                      clock: { Spike.today }, revision: { revision.value }),
            executeReview: { queries.value.append($0); return [] },
            executeInvestigation: { sql, _ in queries.value.append(sql); return [["n": "3"]] }
        )
        await session.refreshModels(); session.briefAnswers = true
        session.selectModel("fake:9b")
        session.mode = mode
        if let readLimit { var settings = session.settings; settings.readLimit = readLimit; session.settings = settings }
        return session
    }

    @discardableResult
    private func ask(_ session: AnalystSession, _ question: String) async throws -> ConversationTurn {
        session.question = question
        await session.ask(clearDraftOnSuccess: true)
        return try XCTUnwrap(session.turns.last)
    }

    /// The dates the chat resolves before the service runs.
    private func context(_ question: String) -> ConversationPromptContext {
        ConversationContextBuilder.build(question: question, turns: [], priorScope: nil, historyBudgetCharacters: 2_000, now: Spike.day(2026, 12, 21))
    }

    private func tools(_ turn: ConversationTurn) -> [FinancialToolName?] {
        turn.investigation?.steps.map { $0.request?.tool } ?? []
    }

    private func figure(_ evidence: ToolEvidence?, _ label: String) -> Decimal? {
        evidence?.figures.first { $0.label == label }?.value
    }

    // MARK: Explaining a spike

    func testSpikeIsSplitByCategoryAndMerchantAndTheOneOffIsIsolated() async throws {
        let model = ScriptedModel()
        let session = await makeSession(model, mode: .fast)
        let turn = try await ask(session, why)
        let investigation = try XCTUnwrap(turn.investigation)
        XCTAssertEqual(turn.status, .completed)
        XCTAssertEqual(tools(turn), [.compareSpending, .compareSpending, .oneOffs])
        XCTAssertEqual(investigation.steps[1].request?.category, "Home")
        XCTAssertEqual(investigation.stop, .finished)
        XCTAssertFalse(turn.truncated)

        let comparison = turn.evidence[0]
        XCTAssertEqual(comparison.period, "Nov 2026 and Oct 2026")
        XCTAssertEqual(figure(comparison, "Change"), 1_020)
        XCTAssertEqual(figure(turn.evidence[1], "Change"), 900)
        let oneOff = turn.evidence[2]
        XCTAssertEqual(figure(oneOff, "Change, without one-offs"), 120)
        XCTAssertEqual(oneOff.figures.filter(\.isDetail).map(\.label), ["Sofa World, 2026-11-14"])
        XCTAssertEqual(investigation.steps[2].rows.map { $0["Merchant"] }, [sofa])

        // The groceries and dining rises are regular spending, not one-offs.
        XCTAssertFalse(oneOff.figures.contains { $0.subjects.contains("Green Market") || $0.subjects.contains("Corner Cafe") })
        XCTAssertTrue(turn.answer.hasPrefix("Spending was $2,580.00 in Nov 2026 and $1,560.00 in Oct 2026, up $1,020.00"), turn.answer)
        XCTAssertTrue(turn.answer.contains("Most of the increase came from Home, up $900.00, all at Sofa World. Also up: Groceries by $80.00 and Dining by $40.00."), turn.answer)
        XCTAssertTrue(turn.answer.contains("$900.00 at Sofa World on 2026-11-14 looks like a one-off. Without it, spending would have been $1,680.00 in Nov 2026 and $1,560.00 in Oct 2026, up $120.00."), turn.answer)
        // Fast mode uses no model at all.
        let prompts = await model.prompts
        XCTAssertTrue(prompts.isEmpty)
        // The follow-up keeps the comparison.
        XCTAssertEqual(turn.scope?.lastTool?.tool, .compareSpending)
    }

    func testTheModelMayAddACheckedStepButItsReasoningIsNeverKept() async throws {
        let model = ScriptedModel([
            #"{"tool":"transactions","merchant":"Green Market","period":"2026-11","thought":"SECRET-PLAN"}"#,
            #"{"done":true,"reasoning":"SECRET-PLAN"}"#,
            #"{"observation":"Groceries rose by $80.00."}"#
        ])
        let session = await makeSession(model)
        let turn = try await ask(session, why)
        XCTAssertEqual(tools(turn), [.compareSpending, .compareSpending, .oneOffs, .transactions])
        let added = try XCTUnwrap(turn.investigation?.steps.last)
        XCTAssertTrue(added.chosenByModel)
        XCTAssertEqual(added.request?.merchant, "Green Market")
        XCTAssertEqual(added.rows.count, 2)
        XCTAssertTrue(turn.answer.hasSuffix("Groceries rose by $80.00."), turn.answer)
        let saved = String(decoding: try JSONEncoder().encode(turn), as: UTF8.self)
        XCTAssertFalse(saved.contains("SECRET-PLAN"))
        let prompts = await model.prompts
        XCTAssertFalse(prompts.dropFirst().contains { $0.contains("SECRET-PLAN") })
        XCTAssertTrue(prompts[0].contains("Looking for one-off purchases"))
        XCTAssertTrue(prompts[0].contains("Dates must stay within 2026-07-01 to 2026-11-30"))
    }

    func testCommentsThatGuessACauseAreDropped() async throws {
        let model = ScriptedModel([#"{"done":true}"#, #"{"observation":"Groceries rose by $80.00, probably because of the holidays."}"#])
        let session = await makeSession(model)
        let turn = try await ask(session, why)
        XCTAssertFalse(turn.answer.contains("holidays"), turn.answer)
    }

    func testMalformedArgumentsAndRepeatedCallsAreRefusedWithoutReading() async throws {
        let model = ScriptedModel([
            "not json",
            #"{"tool":"spending","period":"2026-13"}"#,
            #"{"tool":"delete_everything"}"#
        ])
        let session = await makeSession(model)
        let turn = try await ask(session, why)
        XCTAssertEqual(turn.investigation?.steps.count, 3)
        XCTAssertEqual(turn.investigation?.stop, .finished)
        let prompts = await model.prompts
        XCTAssertTrue(prompts[1].contains("not valid JSON"))
        // Two misses in a row end the model's turn. The third reply is never requested.
        XCTAssertEqual(prompts.filter { $0.contains("Findings so far") }.count, 2)

        // The same comparison in other words, and a lead already read, are both repeats.
        for reply in [#"{"tool":"compare_spending","period":"2026-11","compare_to":"2026-10"}"#, #"{"tool":"compare_spending","category":"Home"}"#] {
            let repeated = ScriptedModel([reply, reply])
            let other = await makeSession(repeated)
            let result = try await ask(other, why)
            XCTAssertEqual(result.investigation?.steps.count, 3, reply)
            let asked = await repeated.prompts
            XCTAssertTrue(asked[1].contains("already read"), reply)
        }
    }

    func testRequestsOutsideTheQuestionNeverWidenWhatIsRead() async throws {
        let queries = Box<[String]>([])
        // Older dates, every transaction, and SQL on a category question are refused.
        let model = ScriptedModel([#"{"tool":"spending","period":"2025-01"}"#, #"{"tool":"transactions","period":"2026-11"}"#])
        let session = await makeSession(model, queries: queries)
        let turn = try await ask(session, why)
        XCTAssertEqual(turn.investigation?.steps.count, 3)
        let prompts = await model.prompts
        XCTAssertTrue(prompts[1].contains("Stay within 2026-07-01 to 2026-11-30"))

        let grocery = ScriptedModel([#"{"sql":"SELECT COUNT(*) AS n FROM transactions"}"#, #"{"tool":"spending","category":"Rent","period":"2026-11"}"#])
        let narrow = await makeSession(grocery, queries: queries)
        let groceries = try await ask(narrow, "Why did my groceries go up in November?")
        XCTAssertEqual(groceries.investigation?.base.category, "Groceries")
        // The question's category always applies, so the model's "Rent" becomes Groceries, already compared.
        XCTAssertTrue(groceries.investigation?.steps.allSatisfy { $0.request?.category == "Groceries" } == true)
        XCTAssertTrue(queries.value.isEmpty)
    }

    func testDatabaseHoldsCustomReadsToTheQuestionsDatesAndAccounts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = DatabaseManager(directory: directory)
        try await database.open(key: Data(repeating: 4, count: 32))
        let spike = Spike()
        try await database.save(accounts: spike.accounts)
        try await database.save(transactions: spike.transactions + [
            LedgerRow(accountID: spike.checking.id, postedAt: Spike.day(2025, 3, 1), merchant: "Old Shop", amount: -5, category: "Shopping")
        ])
        try await database.save(holdings: spike.holdings)
        let window = LedgerWindow(start: LedgerDay(year: 2026, month: 7, day: 1)!, end: LedgerDay(year: 2026, month: 11, day: 30)!)
        func read(_ sql: String, _ window: LedgerWindow) async throws -> LedgerResult {
            try await database.executeReadOnly(sql: sql, access: .investigation(window))
        }
        let all = try await read("SELECT COUNT(*) AS n FROM transactions", window)
        XCTAssertEqual(all.rows.first?["n"], "26") // July to November only. 2025 and December are hidden.
        var card = window
        card.accountIDs = [spike.card.id]
        let cardRows = try await read("SELECT COUNT(*) AS n, (SELECT COUNT(*) FROM accounts) AS a FROM transactions", card)
        XCTAssertEqual(cardRows.rows.first?["n"], "16")
        XCTAssertEqual(cardRows.rows.first?["a"], "1")
        let nested = try await read("SELECT COUNT(*) AS n FROM (SELECT * FROM transactions WHERE postedAt < 1700000000)", window)
        XCTAssertEqual(nested.rows.first?["n"], "0")

        for (sql, expected) in [("SELECT balance FROM accounts", LedgerReadError.invalid),
                                ("SELECT COUNT(*) AS n FROM main.transactions", .forbidden),
                                ("SELECT COUNT(*) AS n FROM \"MAIN\".transactions", .forbidden),
                                ("SELECT symbol FROM holdings", .needsReview),
                                ("SELECT question FROM analyst_turns", .forbidden)] {
            do { _ = try await read(sql, window); XCTFail("Allowed \(sql)") }
            catch let error as LedgerReadError { XCTAssertEqual(error, expected, sql) }
        }
        // Rows are capped lower than ordinary reads.
        let many = try await read("SELECT id FROM transactions", window)
        XCTAssertEqual(many.rows.count, 26)
        XCTAssertLessThanOrEqual(LedgerReader.Limits().rows, 500)
    }

    // MARK: Approval for another area

    func testAStepOutsideSpendingPausesAndADenialKeepsTheFindings() async throws {
        let model = ScriptedModel([#"{"tool":"balances"}"#])
        let session = await makeSession(model)
        let turn = try await ask(session, why)
        XCTAssertEqual(turn.status, .completed)
        XCTAssertEqual(turn.investigation?.stop, .needsApproval)
        XCTAssertEqual(turn.evidence.map(\.tool), [.compareSpending, .compareSpending, .oneOffs])
        let pending = try XCTUnwrap(session.pendingReview)
        XCTAssertEqual(pending.turnID, turn.id)
        XCTAssertEqual(pending.request.trigger, .step)
        XCTAssertEqual(pending.request.scope.area, .balances)
        XCTAssertEqual(pending.request.step?.tool, .balances)
        XCTAssertFalse(session.canContinue(turn))

        await session.cancelReview()
        let declined = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(declined.investigation?.stop, .declined)
        XCTAssertEqual(declined.evidence.count, 3)
        XCTAssertEqual(declined.answer, turn.answer)
        XCTAssertNil(session.pendingReview)
        XCTAssertFalse(session.canContinue(declined))
        await session.continueInvestigation(declined.id)
        XCTAssertEqual(session.turns.last?.evidence.count, 3)
    }

    func testApprovingAStepReadsOnlyThatAreaOnce() async throws {
        let model = ScriptedModel([#"{"tool":"balances"}"#, #"{"tool":"portfolio"}"#])
        let session = await makeSession(model)
        let turn = try await ask(session, why)
        XCTAssertNotNil(session.pendingReview)
        await session.approveReview()
        let approved = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(approved.id, turn.id)
        XCTAssertEqual(approved.evidence.map(\.tool), [.compareSpending, .compareSpending, .oneOffs, .balances])
        // Investments are a different area and need their own approval.
        XCTAssertEqual(approved.investigation?.stop, .needsApproval)
        XCTAssertEqual(session.pendingReview?.request.scope.area, .investments)
        XCTAssertTrue(approved.answer.contains("Your 3 accounts hold"), approved.answer)
        // The earlier approval can't be used again.
        session.newThread()
        XCTAssertNil(session.pendingReview)
    }

    // MARK: Budget, continue and stale inputs

    func testBudgetStopsWithFindingsAndContinueAddsOnlyTheRest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = DatabaseManager(directory: directory)
        try await database.open(key: Data(repeating: 5, count: 32))
        let session = await makeSession(ScriptedModel(), mode: .fast, store: database, readLimit: 2)
        let first = try await ask(session, why)
        XCTAssertEqual(tools(first), [.compareSpending, .compareSpending])
        XCTAssertEqual(first.investigation?.stop, .budget)
        XCTAssertEqual(first.investigation?.remaining, ["Looking for one-off purchases"])
        XCTAssertTrue(first.truncated)
        XCTAssertTrue(first.investigation?.stopNotice?.contains("Not checked: Looking for one-off purchases") == true)
        XCTAssertTrue(session.canContinue(first))

        await session.continueInvestigation(first.id)
        let continued = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(continued.id, first.id)
        XCTAssertEqual(tools(continued), [.compareSpending, .compareSpending, .oneOffs])
        XCTAssertEqual(continued.investigation?.stop, .finished)
        XCTAssertTrue(continued.answer.contains("looks like a one-off"))
        XCTAssertFalse(session.canContinue(continued))

        // One saved turn, with the steps, after a relaunch.
        let saved = try await database.fetchConversationTurns(threadID: continued.threadID)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.investigation, continued.investigation)
        XCTAssertEqual(saved.first?.evidence, continued.evidence)
    }

    func testChangedLedgerBlocksContinueAndARestartRunsEveryStepAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = DatabaseManager(directory: directory)
        try await database.open(key: Data(repeating: 3, count: 32))
        let spike = Spike()
        try await database.save(accounts: spike.accounts)
        try await database.save(transactions: spike.transactions)
        let session = AnalystSession(
            provider: ScriptedModel(), defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { _ in [] }, store: database, clock: { Spike.today },
            toolbox: FinancialToolbox(load: { try await database.readLedgerSnapshot() }, policy: Spike.policy, clock: { Spike.today },
                                      revision: { try await database.fetchLedgerRevision() }))
        await session.loadConversations(); await session.refreshModels(); session.briefAnswers = true; session.selectModel("fake:9b")
        session.mode = .fast
        var settings = session.settings; settings.readLimit = 2; session.settings = settings
        let first = try await ask(session, why)
        XCTAssertEqual(first.investigation?.stop, .budget)
        try await database.saveBalanceObservation(BalanceObservation(accountID: spike.checking.id, effectiveDate: Spike.day(2026, 12, 20), rawAmount: 1,
                                                                     accountKind: .checking, sourceKind: .manual, provenance: "Test"))
        await session.refreshLedgerRevision()
        XCTAssertTrue(session.isTurnStale(first))
        XCTAssertFalse(session.canContinue(first))
        await session.continueInvestigation(first.id)
        XCTAssertEqual(session.turns.last?.investigation?.steps.count, 2)

        // Resuming saved findings from another revision starts over instead of mixing them.
        let snapshot = Spike().snapshot
        let service = SQLAnalystService(generate: { _ in #"{"done":true}"# }, toolbox: FinancialToolbox(
            load: { LedgerSnapshotRead(snapshot: snapshot, revision: 2) }, policy: Spike.policy, clock: { Spike.today }), toolBudget: 8, addsObservation: false)
        let old = InvestigationDraft(record: try XCTUnwrap(first.investigation), evidence: first.evidence, revision: 1)
        let restarted = try await service.answerTurn(question: why, context: context(why), resuming: old)
        XCTAssertEqual(restarted.investigation?.steps.count, 3)
        XCTAssertEqual(restarted.ledgerRevision, 2)
        XCTAssertTrue(restarted.investigation?.assumptions.contains { $0.contains("every step was run again") } == true)
    }

    func testALedgerChangeDuringTheRunStopsIt() async throws {
        let revision = Box<Int64>(1)
        let snapshot = Spike().snapshot
        let service = SQLAnalystService(
            generate: { _ in revision.value = 2; return #"{"tool":"transactions","merchant":"Green Market","period":"2026-11"}"# },
            toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: Spike.policy, clock: { Spike.today },
                                      revision: { revision.value }))
        let output = try await service.answerTurn(question: why, context: context(why))
        XCTAssertEqual(output.investigation?.stop, .ledgerChanged)
        XCTAssertEqual(output.investigation?.steps.count, 3)
        XCTAssertEqual(output.ledgerRevision, 1)
        XCTAssertEqual(output.investigation?.canContinue, false)
    }

    func testTimeLimitKeepsFindingsAndOffersContinue() async throws {
        let snapshot = Spike().snapshot
        let service = SQLAnalystService(
            generate: { _ in try await Task.sleep(for: .seconds(5)); return #"{"done":true}"# },
            toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: Spike.policy, clock: { Spike.today }),
            timeLimit: 0.2)
        let started = ContinuousClock.now
        let output = try await service.answerTurn(question: why, context: context(why))
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        XCTAssertEqual(output.investigation?.stop, .timedOut)
        XCTAssertEqual(output.evidence.count, 3)
        XCTAssertEqual(output.investigation?.canContinue, true)
        XCTAssertTrue(output.answer.contains("looks like a one-off"))
    }

    func testAnUnreachableModelStillGivesTheAppsFindings() async throws {
        let snapshot = Spike().snapshot
        let service = SQLAnalystService(generate: { _ in throw ModelError.offline },
                                        toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: Spike.policy, clock: { Spike.today }))
        let output = try await service.answerTurn(question: why, context: context(why))
        XCTAssertEqual(output.investigation?.stop, .modelUnavailable)
        XCTAssertEqual(output.evidence.count, 3)
    }

    func testStoppingKeepsVerifiedStepsAndALateReplyChangesNothing() async throws {
        let model = ScriptedModel([#"{"tool":"transactions","merchant":"Green Market","period":"2026-11"}"#], delay: .milliseconds(300))
        let session = await makeSession(model)
        session.question = why
        session.beginAsk(clearDraftOnSuccess: true)
        for _ in 0..<300 where await model.prompts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(session.working)
        session.stop()
        XCTAssertFalse(session.working)
        let stopped = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(stopped.investigation?.stop, .stopped)
        XCTAssertEqual(stopped.evidence.count, 3)
        XCTAssertTrue(stopped.answer.contains("looks like a one-off"))
        XCTAssertTrue(session.question.isEmpty) // The answer was kept, so the question isn't put back.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(session.turns.last?.investigation?.steps.count, 3)

        // Continue picks up with a fresh limit and doesn't repeat the finished reads.
        XCTAssertTrue(session.canContinue(stopped))
        await session.continueInvestigation(stopped.id)
        XCTAssertEqual(tools(try XCTUnwrap(session.turns.last)), [.compareSpending, .compareSpending, .oneOffs])
        XCTAssertEqual(session.turns.last?.investigation?.stop, .finished)
        XCTAssertEqual(session.turns.count, 1)
    }

    func testStoppingBeforeAnyStepFinishesPutsTheQuestionBack() async throws {
        let snapshot = Box(Spike().snapshot)
        let slow = AnalystSession(
            provider: ScriptedModel(), defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { _ in [] }, store: nil, clock: { Spike.today },
            toolbox: FinancialToolbox(load: { try await Task.sleep(for: .milliseconds(300)); return LedgerSnapshotRead(snapshot: snapshot.value, revision: 1) },
                                      policy: Spike.policy, clock: { Spike.today }, revision: { 1 }))
        await slow.refreshModels(); slow.briefAnswers = true; slow.selectModel("fake:9b")
        slow.question = why
        slow.beginAsk(clearDraftOnSuccess: true)
        try await Task.sleep(for: .milliseconds(50))
        slow.stop()
        XCTAssertEqual(slow.question, why)
        XCTAssertTrue(slow.turns.isEmpty)
    }

    // MARK: Questions

    func testWhyQuestionsBecomeComparisons() throws {
        let spike = Spike()
        let router = QuestionRouter(snapshot: spike.snapshot, policy: Spike.policy, now: Spike.today)
        func parse(_ question: String, prior: ConversationScope? = nil) -> InvestigationIntent.Parsed? {
            let scope = ConversationScopeResolver.resolve(question: question, priorScope: prior, hasPriorTurns: prior != nil, now: Spike.day(2026, 12, 21)).scope
            return InvestigationIntent.parse(question, scope: scope, router: router)
        }
        func base(_ question: String) -> FinancialToolRequest? {
            if case .investigate(let request, _)? = parse(question) { return request }
            return nil
        }
        XCTAssertEqual(base(why)?.period, .previousMonth)
        XCTAssertEqual(base("Why was my spending so high last month?")?.period, .previousMonth)
        XCTAssertNil(base("Why was my spending so high last month?")?.baseline)
        let fromLast = try XCTUnwrap(base("Why did my spending go up from last month?"))
        XCTAssertNil(fromLast.period)
        XCTAssertEqual(fromLast.baseline, .previousMonth)
        let named = try XCTUnwrap(base("Why did I spend more in November than October?"))
        XCTAssertEqual(named.period, .previousMonth)
        XCTAssertEqual(named.baseline, .month(year: 2026, month: 10))
        XCTAssertEqual(base("What drove the jump in groceries in November?")?.category, "Groceries")
        XCTAssertEqual(base("Explain my Demo Card spending last month")?.accountIDs, [spike.card.id])
        if case .investigate(_, let direction)? = parse("Why did my spending drop in November?") { XCTAssertEqual(direction, .down) } else { XCTFail() }
        for question in ["Why is my net worth down?", "Why did my income drop?", "How much did I spend in November?", "Why is the sky blue?",
                         "What is my balance?", "Why did my portfolio fall?"] {
            XCTAssertNil(base(question), question)
        }
        guard case .unclear? = parse("Why did it go up?") else { return XCTFail("A fresh thread needs to say what went up.") }
    }

    func testFollowUpsAndWrongPremisesAreHandled() async throws {
        let session = await makeSession(ScriptedModel(), mode: .fast)
        try await ask(session, "How much did I spend in November?")
        let followUp = try await ask(session, "Why did it go up?")
        XCTAssertEqual(followUp.investigation?.base.period, .previousMonth)
        XCTAssertEqual(followUp.evidence.count, 3)

        session.newThread()
        let wrong = try await ask(session, "Why did my spending drop in November?")
        XCTAssertTrue(wrong.answer.contains("So it went up, not down."), wrong.answer)

        session.newThread()
        let fresh = try await ask(session, "Why did it go up?")
        XCTAssertEqual(fresh.status, .clarification)
        XCTAssertNil(fresh.investigation)
    }

    func testTheModelCanAskOneQuestionAndAMissingMonthStopsEarly() async throws {
        let model = ScriptedModel([#"{"clarification":"Was the Sofa World purchase shared with someone?"}"#])
        let session = await makeSession(model)
        let asked = try await ask(session, why)
        XCTAssertEqual(asked.investigation?.stop, .question)
        XCTAssertTrue(asked.answer.hasSuffix("To go further, tell me: Was the Sofa World purchase shared with someone?"))

        // Nothing posted in June, so the "change" may be a missing statement. Nothing more is read.
        let quiet = await makeSession(ScriptedModel())
        let empty = try await ask(quiet, "Why did my spending go up in July 2026?")
        XCTAssertEqual(empty.evidence.count, 1)
        XCTAssertEqual(empty.evidence.first?.hasEmptyPeriod, true)
        XCTAssertTrue(empty.answer.contains("a statement may be missing"), empty.answer)
        let prompts = await model.prompts
        XCTAssertEqual(prompts.count, 1)
    }

    func testFullReviewQuestionsStillAskFirst() async throws {
        let session = await makeSession(ScriptedModel())
        let turn = try await ask(session, "Why did my spending go up, and can I afford a second home?")
        XCTAssertEqual(turn.status, .reviewRequired)
        XCTAssertNil(turn.investigation)
    }

    // MARK: Months

    func testWhichMonthQuestionsRankEachMonth() async throws {
        let router = QuestionRouter(snapshot: Spike().snapshot, policy: Spike.policy, now: Spike.today)
        func route(_ question: String) -> FinancialToolRequest? {
            let scope = ConversationScopeResolver.resolve(question: question, priorScope: nil, hasPriorTurns: false, now: Spike.day(2026, 12, 21)).scope
            return router.route(question, scope: scope)
        }
        XCTAssertEqual(route("What month had the highest spending this year")?.grouping, .month)
        XCTAssertEqual(route("What month had the highest spending this year")?.period, .yearToDate)
        XCTAssertEqual(route("Which month did I spend the most on groceries?")?.category, "Groceries")
        XCTAssertEqual(route("Which month had the most income?")?.measure, .income)
        XCTAssertEqual(route("How much did I spend this month?")?.grouping, .category)
        XCTAssertEqual(route("How much did I spend last month?")?.grouping, .category)

        let session = await makeSession(ScriptedModel(), mode: .fast)
        let turn = try await ask(session, "What month had the highest spending this year")
        XCTAssertEqual(turn.answer, "Nov 2026 had the highest spending in 2026 YTD through 2026-12-21 (partial), at $2,580.00. The lowest was Dec 2026 (part), at $1,200.00.")
        let months = turn.evidence[0].figures.filter(\.isDetail)
        XCTAssertEqual(months.map(\.label), ["Jul 2026", "Aug 2026", "Sep 2026", "Oct 2026", "Nov 2026", "Dec 2026 (part)"])
        XCTAssertEqual(months.map(\.value), [1_560, 1_560, 1_560, 1_560, 2_580, 1_200])
        XCTAssertTrue(turn.evidence[0].notes.contains { $0.contains("Jan 2026") }) // Empty months aren't ranked as cheap ones.
        XCTAssertTrue(turn.rows.contains { $0["Merchant"] == "Sofa World" })
        let chart = try XCTUnwrap(AnswerChart(turn: turn))
        XCTAssertEqual(chart.bars.map(\.label), months.map(\.label)) // In calendar order.

        // Pay filed under a spending category makes a month look cheap, so the answer says the ranking may be wrong.
        let spike = Spike()
        var snapshot = spike.snapshot
        snapshot.transactions.append(LedgerRow(accountID: spike.checking.id, postedAt: Spike.day(2026, 10, 15), merchant: "Example Employer Payroll",
                                               amount: 5_000, category: "Groceries"))
        let misfiled = await makeSession(ScriptedModel(), mode: .fast, snapshot: Box(snapshot))
        let warned = try await ask(misfiled, "What month had the highest spending this year")
        XCTAssertTrue(warned.answer.contains("This ranking may be wrong. In Oct 2026, $5,000.00 from Example Employer Payroll is filed under “Groceries”"), warned.answer)
        XCTAssertEqual(warned.evidence[0].completeness, .partial)
        XCTAssertNil(AnswerChart(turn: warned)) // October is negative, so bars would mislead.
    }

    // MARK: Live model

    /// Opt-in. Fictional data only. The model may add steps, and the executor checks each one.
    func testLocalModelInvestigatesTheSpike() async throws {
        guard ProcessInfo.processInfo.environment["TEST_LOCAL_QWEN"] == "1" else { throw XCTSkip("Set TEST_LOCAL_QWEN=1 to use an installed model.") }
        let snapshot = Spike().snapshot, queries = Box<[String]>([])
        let session = AnalystSession(
            provider: QwenClient(), defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { queries.value.append($0); return [] }, store: nil,
            clock: { Spike.today }, toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: Spike.policy, clock: { Spike.today }),
            executeReview: { queries.value.append($0); return [] }, executeInvestigation: { sql, _ in queries.value.append(sql); return [["n": "1"]] })
        await session.refreshModels(); session.briefAnswers = true
        session.selectModel(ProcessInfo.processInfo.environment["TEST_QWEN_MODEL"] ?? QwenClient.defaultModel)
        for question in [why, "What made my groceries jump in November?"] {
            session.newThread()
            let started = ContinuousClock.now
            let turn = try await ask(session, question)
            print("LIVE", question, "|", started.duration(to: .now), "|", turn.investigation?.stop ?? "none")
            for step in turn.investigation?.steps ?? [] { print("LIVE step", step.title, step.chosenByModel ? "(model)" : "", step.request.map { "\($0)" } ?? step.sql ?? "") }
            print("LIVE answer", turn.answer)
            XCTAssertEqual(turn.evidence.first?.tool, .compareSpending)
            XCTAssertTrue(turn.answer.contains("looks like a one-off") || question.contains("groceries"), turn.answer)
        }
        XCTAssertTrue(queries.value.allSatisfy { !$0.lowercased().contains("holdings") })
    }

    // MARK: Storage

    func testUpgradeFromVersion11KeepsChats() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 6, count: 32)
        let database = DatabaseManager(directory: directory)
        try await database.open(key: key)
        let thread = ConversationThread(id: UUID(), title: "Old", createdAt: Spike.today, updatedAt: Spike.today)
        try await database.saveConversationThread(thread)
        let turn = ConversationTurn(id: UUID(), threadID: thread.id, sequence: 0, question: "Q", answer: "A", status: .completed, model: "m", mode: .fast,
                                    sql: "", rows: [], truncated: false, scope: nil, ledgerRevision: 1, createdAt: Spike.today, updatedAt: Spike.today)
        try await database.saveConversationTurn(turn)
        let writer = await database.writer
        try await writer?.write { db in
            try db.execute(sql: "ALTER TABLE analyst_turns DROP COLUMN investigation_json; DELETE FROM grdb_migrations WHERE identifier = 'v12_investigations'")
        }
        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        let turns = try await upgraded.fetchConversationTurns(threadID: thread.id)
        XCTAssertEqual(turns.map(\.answer), ["A"])
        XCTAssertNil(turns[0].investigation)
    }

    // MARK: Screens

    private func render(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).background(ShepherdPalette.canvas))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0, name)
            guard let directory = ProcessInfo.processInfo.environment["SHEPHERD_RENDER_DIR"],
                  let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(scheme).png"))
        }
    }

    func testScreensLayOut() async throws {
        let session = await makeSession(ScriptedModel([#"{"tool":"balances"}"#]), readLimit: 4)
        let turn = try await ask(session, why)
        try render("investigation-chat", AnalystChatView(session: session), width: 960, height: 900)
        try render("investigation-narrow", AnalystChatView(session: session), width: 620, height: 900)
        let investigation = try XCTUnwrap(turn.investigation)
        try render("investigation-steps", InvestigationEvidenceView(investigation: investigation, evidence: turn.evidence, elapsed: 2_400).padding(),
                   width: 640, height: 420)
        var stopped = turn
        stopped.investigation?.stop = .budget
        stopped.investigation?.remaining = ["Comparing Dining by merchant"]
        try render("investigation-continue", AnswerView(turn: stopped, isStale: false, canRetry: true, retry: {}, continueReading: {}) { EmptyView() }.padding(),
                   width: 700, height: 620)
    }
}
