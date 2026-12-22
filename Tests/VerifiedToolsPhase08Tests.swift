import XCTest
import GRDB
@testable import LocalFinanceApp

/// Fictional ledger. November is the SPEC §2 reference month. "Today" is 21 December 2026.
private struct Fixture {
    static let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    static let today = day(2026, 12, 21).addingTimeInterval(43_200)
    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        LedgerDay(year: year, month: month, day: day)!.startOfDay(in: LedgerCalendar.gmt)
    }

    let checking = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 5_000)
    let savings = Account(name: "Savings", institution: "Demo", kind: .savings, balance: 4_000)
    let card = Account(name: "Demo Card", institution: "Demo", kind: .creditCard, balance: -1_000)
    let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 3_000)
    var accounts: [Account] { [checking, savings, card, brokerage] }
    var transactions: [LedgerRow] {
        var rows: [LedgerRow] = []
        for month in [9, 10] {
            rows.append(Transaction(accountID: checking.id, postedAt: Self.day(2026, month, 1), merchant: "Oak Rent", amount: -1_200, category: "Rent"))
            rows.append(Transaction(accountID: card.id, postedAt: Self.day(2026, month, 10), merchant: "Green Market", amount: -200, category: "Groceries"))
        }
        rows += [
            LedgerRow(accountID: checking.id, postedAt: Self.day(2026, 11, 1), merchant: "Employer", amount: 4_000, category: "Income"),
            LedgerRow(accountID: checking.id, postedAt: Self.day(2026, 11, 2), merchant: "Oak Rent", amount: -1_200, category: "Rent"),
            LedgerRow(accountID: card.id, postedAt: Self.day(2026, 11, 5), merchant: "Green Market", amount: -300, category: "Groceries"),
            LedgerRow(accountID: card.id, postedAt: Self.day(2026, 11, 8), merchant: "Green Market", amount: 50, category: "Groceries"),
            LedgerRow(accountID: checking.id, postedAt: Self.day(2026, 11, 12), merchant: "To savings", amount: -500, isTransfer: true),
            LedgerRow(accountID: savings.id, postedAt: Self.day(2026, 11, 12), merchant: "From checking", amount: 500, isTransfer: true),
            LedgerRow(accountID: checking.id, postedAt: Self.day(2026, 12, 3), merchant: "Corner Hardware", amount: -80),
            LedgerRow(accountID: card.id, postedAt: Self.day(2026, 12, 9), merchant: "Green Market", amount: Decimal(string: "-120.55")!, category: "Groceries")
        ]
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
        FinancialLedgerSnapshot(accounts: accounts, transactions: transactions,
                                pendingTransactions: [PendingTransaction(accountID: card.id, day: Self.day(2026, 11, 29), merchant: "Cafe", amount: -40, sourceID: "p")],
                                balanceObservations: observations, holdings: holdings)
    }
}

private actor ToolModel: LocalModelProvider {
    var replies: [String]
    private(set) var prompts: [String] = []
    private let delay: Duration
    init(_ replies: [String] = [], delay: Duration = .zero) { self.replies = replies; self.delay = delay }
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) async -> String {
        prompts.append(prompt)
        if delay > .zero { try? await Task.sleep(for: delay) }
        return replies.isEmpty ? #"{"observation":""}"# : replies.removeFirst()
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

final class VerifiedToolsPhase08Tests: XCTestCase {
    private let property = "Should I buy a second property?"

    @MainActor
    private func makeSession(
        _ model: ToolModel, snapshot: Box<FinancialLedgerSnapshot> = Box(Fixture().snapshot), clock: Box<Date> = Box(Fixture.today),
        queries: Box<[String]> = Box([]), reviewQueries: Box<[String]> = Box([]), store: (any ConversationStore)? = nil,
        execute: SQLAnalystService.Execute? = nil
    ) async -> AnalystSession {
        let session = AnalystSession(
            provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!,
            execute: execute ?? { queries.value.append($0); return [["total": "10"]] },
            store: store, clock: { clock.value },
            toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot.value, revision: 1) }, policy: Fixture.policy, clock: { clock.value }),
            executeReview: { reviewQueries.value.append($0); return [["total": "10"]] }
        )
        await session.refreshModels(); session.briefAnswers = true
        session.selectModel("fake:9b")
        return session
    }

    @MainActor
    private func ask(_ session: AnalystSession, _ question: String) async -> ConversationTurn {
        session.question = question
        await session.ask(clearDraftOnSuccess: true)
        return session.turns.last!
    }

    private func figure(_ turn: ConversationTurn, _ label: String) -> Decimal? {
        turn.evidence.flatMap(\.figures).first { $0.label == label }?.value
    }

    // MARK: Chat matches the dashboard

    @MainActor
    func testChatAndDashboardAgreeForTheSameScope() async throws {
        let fixture = Fixture()
        let session = await makeSession(ToolModel(), snapshot: Box(fixture.snapshot))
        let periods: [(String, DashboardDateOption)] = [
            ("this month", .currentMonthToDate), ("last month", .previousMonth), ("in the past 30 days", .trailing30Days),
            ("this year", .yearToDate), ("in the last 12 months", .trailing12Months), ("all time", .allTime)
        ]
        for (words, option) in periods {
            let report = DashboardReport.build(snapshot: fixture.snapshot, dateOption: option, asOf: Fixture.today, policy: Fixture.policy)
            let flow = try XCTUnwrap(report.overview.cashFlow.singleCurrencyResult)
            session.newThread()
            let spending = await ask(session, "How much did I spend \(words)?")
            XCTAssertEqual(spending.evidence.first?.tool, .spending, words)
            XCTAssertEqual(spending.evidence.first?.period, report.scope.label)
            XCTAssertEqual(figure(spending, "Spending, net of refunds"), flow.netExpenses, words)
            XCTAssertEqual(figure(spending, "Income"), flow.income, words)
            XCTAssertEqual(figure(spending, "Left after spending"), flow.operatingSurplus, words)
            XCTAssertEqual(figure(spending, "Savings rate"), flow.savingsRate.percentage, words)
            XCTAssertTrue(spending.answer.contains(ToolFormat.money(flow.netExpenses, "USD")), spending.answer)
            XCTAssertTrue(spending.sql.isEmpty)
        }

        let report = DashboardReport.build(snapshot: fixture.snapshot, asOf: Fixture.today, policy: Fixture.policy)
        let worth = await ask(session, "What is my net worth?")
        XCTAssertEqual(figure(worth, "Net worth"), report.overview.recordedNetWorth.combinedNetWorth)
        XCTAssertEqual(figure(worth, "Net worth"), 11_000)
        XCTAssertTrue(worth.rows.isEmpty) // The short overview never lists purchases, accounts or holdings.
        XCTAssertFalse(worth.evidence[0].figures.contains { $0.isDetail })

        let runway = await ask(session, "How long would my cash last?")
        XCTAssertEqual(figure(runway, "Runway"), report.overview.emergencyRunway.runwayMonths)
        let portfolio = await ask(session, "How is my portfolio doing?")
        XCTAssertEqual(figure(portfolio, "Recorded value"), report.overview.portfolio.recordedAccountBalancesTotal)
        XCTAssertEqual(figure(portfolio, "Holdings at latest saved prices"), report.overview.portfolio.currentEstimatedHoldingsTotal)

        // One account, matching the dashboard's account filter.
        let cardReport = DashboardReport.build(snapshot: fixture.snapshot, dateOption: .previousMonth, accountOption: .account(fixture.card.id),
                                               asOf: Fixture.today, policy: Fixture.policy)
        session.newThread()
        let card = await ask(session, "What did I spend on my Demo Card last month?")
        XCTAssertEqual(figure(card, "Spending, net of refunds"), cardReport.overview.cashFlow.singleCurrencyResult?.netExpenses)
        XCTAssertEqual(figure(card, "Spending, net of refunds"), 250)
        let owed = await ask(session, "How much do I owe on my Demo Card?")
        XCTAssertEqual(owed.answer, "You owe $1,000.00 on Demo Card, as of 2026-12-15.")
    }

    @MainActor
    func testTargetedFollowUpsAndComparisonKeepScope() async throws {
        let model = ToolModel()
        let session = await makeSession(model)
        let november = await ask(session, "What did I spend on groceries in November 2026?")
        XCTAssertEqual(figure(november, "Spending, net of refunds"), 250)
        XCTAssertEqual(november.rows.count, 2) // Only the evidence this question needs.
        XCTAssertTrue(november.rows.allSatisfy { $0["Category"] == "Groceries" })
        let october = await ask(session, "And October?")
        XCTAssertEqual(figure(october, "Spending, net of refunds"), 200)
        let compared = await ask(session, "Compare those")
        XCTAssertEqual(compared.evidence.first?.tool, .compareSpending)
        XCTAssertEqual(figure(compared, "Change"), 50) // The later month is always compared with the earlier one.
        XCTAssertTrue(compared.answer.contains("up $50.00 (25%)"), compared.answer)
        XCTAssertEqual(compared.rows.count, 3)
        // Changing the subject must not carry the category along.
        let total = await ask(session, "How much did I spend last month?")
        XCTAssertEqual(figure(total, "Spending, net of refunds"), 1_450)

        session.newThread()
        let rise = await ask(session, "Why did my spending go up from last month?")
        XCTAssertEqual(rise.evidence.first?.tool, .compareSpending)
        // 1–21 December against 1–21 November, not the whole month.
        XCTAssertEqual(figure(rise, "Change"), Decimal(string: "120.55")! - 1_450)
        XCTAssertTrue(rise.answer.contains("down"))
        XCTAssertTrue(rise.evidence[0].notes.contains { $0.contains("no category") })
    }

    func testRouterOnlyAnswersQuestionsItFullyUnderstands() {
        let router = QuestionRouter(snapshot: Fixture().snapshot, policy: Fixture.policy, now: Fixture.today)
        func tool(_ question: String) -> FinancialToolRequest? {
            let scope = ConversationScopeResolver.resolve(question: question, priorScope: nil, hasPriorTurns: false, now: Fixture.day(2026, 12, 21)).scope
            return router.route(question, scope: scope)
        }
        XCTAssertEqual(tool("What is the balance of each account?")?.tool, .balances)
        XCTAssertEqual(tool("What’s my savings rate this year?")?.measure, .savingsRate)
        XCTAssertNil(tool("What’s my savings rate this year?")?.accountIDs)
        XCTAssertEqual(tool("Which merchants did I spend the most with in the past 30 days?")?.grouping, .merchant)
        XCTAssertEqual(tool("How much did I spend at Corner Hardware this month?")?.merchant, "Corner Hardware")
        XCTAssertEqual(tool("What were my largest purchases last month?")?.order, .largest)
        XCTAssertEqual(tool("What is my net worth?")?.tool, .overview)
        XCTAssertEqual(tool("How much did I spend on rent in September?")?.period, .month(year: 2026, month: 9))
        XCTAssertNotEqual(tool("Compare my savings rate in October 2026 versus November 2026")?.tool, .compareSpending)
        for question in ["How much did I spend on dog food last month?", "What is my average weekly spending?", "Which weekday do I spend the most?",
                         "What was my checking balance last month?", "What was my net worth compared with last year?", "How much did I spend over $50?", "Tell me a joke"] {
            XCTAssertNil(tool(question), question)
        }
    }

    @MainActor
    func testMissingDataIsNotReportedAsZeroOrAsAnotherTotal() async {
        let session = await makeSession(ToolModel([#"{"tool":"spending","category":"Pets","period":"last_month"}"#]))
        let pets = await ask(session, "How much did I spend on dog food last month?")
        XCTAssertEqual(pets.answer, "I found no posted spending for Pets in Nov 2026.")
        XCTAssertEqual(pets.evidence[0].completeness, .missing)
        XCTAssertTrue(pets.evidence[0].figures.isEmpty)
        let empty = await ask(session, "How much did I spend in March 2025?")
        XCTAssertEqual(empty.answer, "Nothing is posted in Mar 2025.")
        // Hardware has no category. The dashboard total leaves it out, and the answer says so.
        let month = await ask(session, "How much did I spend this month?")
        XCTAssertTrue(month.answer.contains("$80.00 going out has no category"))
    }

    @MainActor
    func testChatUsesTheDashboardMonthLateInTheEvening() async throws {
        let policy = FinancialCalculationPolicy(timeZoneIdentifier: "America/Los_Angeles")
        let evening = Fixture.day(2026, 12, 1).addingTimeInterval(4 * 3_600) // Still 30 November in Los Angeles.
        let snapshot = Fixture().snapshot
        let session = AnalystSession(provider: ToolModel(), defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { _ in [] }, store: nil,
                                     clock: { evening }, toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: policy, clock: { evening }))
        await session.refreshModels(); session.briefAnswers = true; session.selectModel("fake:9b")
        let turn = await ask(session, "How much did I spend this month?")
        let report = DashboardReport.build(snapshot: snapshot, asOf: evening, policy: policy)
        XCTAssertEqual(figure(turn, "Spending, net of refunds"), report.overview.cashFlow.singleCurrencyResult?.netExpenses)
        XCTAssertEqual(figure(turn, "Spending, net of refunds"), 1_450)
    }

    // MARK: Live chat

    @MainActor
    private func waitForResult(_ session: AnalystSession) async {
        for _ in 0..<200 where session.liveResult == nil { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @MainActor
    func testQuestionAndCalculatedResultShowBeforeTheCommentIsChecked() async {
        let session = await makeSession(ToolModel([#"{"observation":"You spent $9,999.00."}"#], delay: .milliseconds(400)))
        session.question = "How much did I spend last month?"
        session.beginAsk(clearDraftOnSuccess: true)
        await waitForResult(session)
        XCTAssertTrue(session.working)
        XCTAssertEqual(session.liveQuestion, "How much did I spend last month?")
        XCTAssertEqual(session.liveResult?.hasPrefix("You spent $1,450.00"), true)
        XCTAssertFalse(session.liveSteps.isEmpty)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(session.question.isEmpty)

        session.question = "A draft typed while waiting"
        for _ in 0..<300 where session.working { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns.first?.answer.contains("9,999"), false)
        XCTAssertEqual(session.question, "A draft typed while waiting")
        XCTAssertNil(session.liveQuestion)
        XCTAssertNil(session.liveResult)
    }

    @MainActor
    func testStoppingReturnsTheSentQuestionWithoutReplacingANewDraft() async {
        for draft in ["", "Something else"] {
            let session = await makeSession(ToolModel(delay: .milliseconds(400)))
            session.question = "How much did I spend last month?"
            session.beginAsk(clearDraftOnSuccess: true)
            await waitForResult(session)
            session.question = draft
            session.stop()
            XCTAssertEqual(session.question, draft.isEmpty ? "How much did I spend last month?" : draft)
            XCTAssertNil(session.liveQuestion)
            XCTAssertNil(session.liveResult)
            XCTAssertTrue(session.turns.isEmpty)
        }
    }

    @MainActor
    func testReturningToTheScreenKeepsAFirstAnswerRunning() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 71, count: 32))
        let session = await makeSession(ToolModel(delay: .milliseconds(400)), store: db)
        session.question = "How much did I spend last month?"
        session.beginAsk(clearDraftOnSuccess: true)
        await waitForResult(session)
        await session.loadConversations()
        XCTAssertTrue(session.working)
        for _ in 0..<300 where session.working { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.threads.count, 1)
    }

    @MainActor
    func testARefusedRequestDoesNotBlockTheNextOne() async {
        let session = await makeSession(ToolModel())
        session.beginAsk(clearDraftOnSuccess: true) // Nothing to send.
        try? await Task.sleep(for: .milliseconds(50))
        session.question = "How much did I spend last month?"
        session.beginAsk(clearDraftOnSuccess: true)
        for _ in 0..<200 where session.turns.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.turns.count, 1)
    }

    @MainActor
    func testAnswerChartsUseOnlyFiguresThatFitTheQuestion() async throws {
        let session = await makeSession(ToolModel())
        let spent = await ask(session, "How much did I spend last month?")
        let spending = try XCTUnwrap(AnswerChart(turn: spent))
        XCTAssertEqual(spending.bars.map(\.label), ["Rent", "Groceries"])
        XCTAssertEqual(spending.bars.map(\.value), [1_200, 250])
        let income = await ask(session, "What was my income last month?")
        XCTAssertEqual(income.evidence.first?.tool, .spending)
        XCTAssertNil(AnswerChart(turn: income))

        let runner = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: Fixture().snapshot, revision: 1), policy: Fixture.policy, now: Fixture.today)
        let comparison = runner.run(FinancialToolRequest(tool: .compareSpending, period: .previousMonth, baseline: .month(year: 2026, month: 10))).evidence
        XCTAssertEqual(AnswerChart(evidence: comparison)?.bars.map(\.value), [1_450, 1_400])
        XCTAssertEqual(AnswerChart(evidence: comparison)?.bars.map(\.isMuted), [false, true])
        let balances = runner.run(FinancialToolRequest(tool: .balances)).evidence
        XCTAssertEqual(AnswerChart(evidence: balances)?.bars.first { $0.isMuted }?.label, "Demo Card (owed)")

        let row = try XCTUnwrap(balances.figures.firstIndex(where: \.isDetail))
        var negative = balances
        negative.figures[row].value = -1
        XCTAssertNil(AnswerChart(evidence: negative))
        var mixed = balances
        mixed.figures[row].unit = .money("EUR")
        XCTAssertNil(AnswerChart(evidence: mixed))
    }

    func testAnswerShowsOneCombinedWarning() {
        let runner = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: Fixture().snapshot, revision: 1), policy: Fixture.policy, now: Fixture.today)
        var balances = runner.run(FinancialToolRequest(tool: .balances)).evidence
        var runway = runner.run(FinancialToolRequest(tool: .runway)).evidence
        var spending = runner.run(FinancialToolRequest(tool: .spending, period: .previousMonth)).evidence
        (balances.hasStaleInputs, runway.hasStaleInputs, spending.hasStaleInputs) = (true, true, false)
        spending.completeness = .complete
        XCTAssertNil(ToolEvidenceView.warning([spending]))
        XCTAssertEqual(ToolEvidenceView.warning([balances]), "Some of these values may be out of date.")
        XCTAssertEqual(ToolEvidenceView.warning([balances, spending, runway]),
                       "Recorded balances and Emergency runway: Some of these values may be out of date.")
        spending.completeness = .partial
        XCTAssertEqual(ToolEvidenceView.warning([balances, spending])?.split(separator: "\n").count, 2)
    }

    // MARK: Numbers are checked before display

    @MainActor
    func testFalseModelNumbersNeverReachTheUser() async {
        for (reply, kept) in [("Groceries were $250.00 of that.", true), ("You spent $1,450.00.", false), ("Rent was $1,900.00 of that.", false),
                              ("Rent was $250.00 of that.", false), ("You also saved about $3k.", false), ("Spending doubled.", false), ("", false)] {
            let session = await makeSession(ToolModel([#"{"observation":"\#(reply)"}"#]))
            let turn = await ask(session, "How much did I spend last month?")
            XCTAssertTrue(turn.answer.hasPrefix("You spent $1,450.00 in Nov 2026, after $50.00 in refunds."), turn.answer)
            XCTAssertEqual(!reply.isEmpty && turn.answer.contains(reply), kept, reply)
        }
        // Custom reads fall back to the recorded values.
        let session = await makeSession(ToolModel([#"{"sql":"SELECT COUNT(*) AS n FROM transactions"}"#, #"{"answer":"You made 47 purchases."}"#]))
        let custom = await ask(session, "What is my average weekly spending?")
        XCTAssertFalse(custom.answer.contains("47"))
        XCTAssertTrue(custom.answer.contains("total: 10"))
        XCTAssertTrue(custom.evidence.isEmpty)
        XCTAssertFalse(custom.sql.isEmpty)
    }

    func testVerifierChecksUnitsSubjectsDirectionsAndDates() {
        let runner = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: Fixture().snapshot, revision: 1), policy: Fixture.policy, now: Fixture.today)
        let spending = runner.run(FinancialToolRequest(tool: .spending, period: .previousMonth)).evidence
        let comparison = runner.run(FinancialToolRequest(tool: .compareSpending, period: .previousMonth, baseline: .month(year: 2026, month: 10))).evidence
        let runway = runner.run(FinancialToolRequest(tool: .runway)).evidence
        func check(_ text: String, _ evidence: ToolEvidence, _ expected: Bool, line: UInt = #line) {
            XCTAssertEqual(AnswerVerifier.confirms(text, evidence: [evidence]), expected, text, line: line)
        }
        check("Income was $4,000 and rent took $1,200.", spending, true)
        check("Your savings rate was 63.75% in November 2026.", spending, true)
        check("Income was $1,450.", spending, false)            // A real number attached to the wrong measure.
        check("Your savings rate was $63.75.", spending, false)  // Wrong unit.
        check("Income was $4,000 in November 2025.", spending, false)
        check("Groceries were -$250.", spending, false)
        check("You spent one thousand dollars.", spending, false)
        check("There is nothing unusual here.", spending, true)
        check("Groceries rose by $50.", comparison, true)
        check("Groceries fell by $50.", comparison, false)
        check("Overall spending fell.", comparison, false)
        check("That is about 6 months.", runway, false)

        let rows: [LedgerResult.Row] = [["name": "Checking", "balance": "500"], ["name": "Savings", "balance": "900.5"]]
        XCTAssertTrue(AnswerVerifier.confirms("Checking has $500 and Savings has $900.50.", rows: rows, context: ""))
        XCTAssertFalse(AnswerVerifier.confirms("Checking has $900.50.", rows: rows, context: ""))
        XCTAssertFalse(AnswerVerifier.confirms("Together they hold $1,400.50.", rows: rows, context: ""))
        XCTAssertFalse(AnswerVerifier.confirms("You can afford the $700 bike.", rows: rows, context: "a $700 bike"))
    }

    // MARK: Model-chosen tools

    @MainActor
    func testModelToolChoicesAreValidatedAndStatedDatesWin() async {
        // The model picks October. The question said November.
        let session = await makeSession(ToolModel([#"{"tool":"spending","category":"groceries","period":"2026-10"}"#]))
        let turn = await ask(session, "Roughly what went to the supermarket in November 2026?")
        XCTAssertEqual(turn.evidence.first?.period, "Nov 2026")
        XCTAssertEqual(figure(turn, "Spending, net of refunds"), 250)

        // A category in the grouping field is used only when the ledger has that category.
        let grouped = await makeSession(ToolModel([#"{"tool":"spending","group":"Groceries"}"#]))
        let market = await ask(grouped, "Roughly what went to the supermarket in November 2026?")
        XCTAssertEqual(figure(market, "Spending, net of refunds"), 250)

        // The question named two months, so a single-month choice still answers both.
        let single = await makeSession(ToolModel([#"{"tool":"spending","period":"2026-10","category":"Groceries"}"#]))
        let both = await ask(single, "What did food cost me in October 2026 versus November 2026?")
        XCTAssertEqual(both.evidence.first?.tool, .compareSpending)
        XCTAssertEqual(figure(both, "Change"), 50)

        let queries = Box<[String]>([])
        let repaired = await makeSession(ToolModel([#"{"tool":"delete_everything"}"#, #"{"tool":"balances","account":"Savings"}"#]), queries: queries)
        let balance = await ask(repaired, "Anything tucked away?")
        XCTAssertEqual(balance.evidence.first?.tool, .balances)
        XCTAssertEqual(balance.rows.count, 1)

        let failing = await makeSession(ToolModel([#"{"tool":"balances","account":"Secret Vault"}"#, #"{"tool":"spending","period":"2026-13"}"#]), queries: queries)
        let failed = await ask(failing, "Anything tucked away?")
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(failed.evidence.isEmpty)
        XCTAssertTrue(queries.value.isEmpty)
    }

    // MARK: Stale and partial evidence

    @MainActor
    func testStaleEvidenceIsMarkedForOldBalancesAndLaterLedgerChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 8, count: 32)
        let database = DatabaseManager(directory: directory)
        try await database.open(key: key)
        let account = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 900)
        try await database.save(accounts: [account])
        try await database.saveBalanceObservation(BalanceObservation(accountID: account.id, effectiveDate: Fixture.day(2026, 9, 1), rawAmount: 900,
                                                    accountKind: .checking, sourceKind: .manual, provenance: "Test"))
        func session(_ database: DatabaseManager) async -> AnalystSession {
            let session = AnalystSession(provider: ToolModel(), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                         execute: { try await database.executeReadOnly(sql: $0) }, store: database, clock: { Fixture.today },
                                         toolbox: FinancialToolbox(load: { try await database.readLedgerSnapshot() }, policy: Fixture.policy, clock: { Fixture.today }))
            await session.loadConversations(); await session.refreshModels(); session.briefAnswers = true; session.selectModel("fake:9b")
            return session
        }
        let first = await session(database)
        let turn = await ask(first, "What is my Checking balance?")
        XCTAssertTrue(turn.evidence[0].hasStaleInputs)
        XCTAssertTrue(turn.evidence[0].notes.contains("Checking’s balance is from 2026-09-01."))
        XCTAssertFalse(first.isTurnStale(turn))

        // A newer balance changes no transaction, but it must still flag the saved answer.
        try await database.saveBalanceObservation(BalanceObservation(accountID: account.id, effectiveDate: Fixture.day(2026, 12, 20), rawAmount: 700,
                                                    accountKind: .checking, sourceKind: .manual, provenance: "Test"))
        await first.refreshLedgerRevision()
        XCTAssertTrue(first.isTurnStale(turn))

        // Evidence survives a relaunch in the encrypted database, still marked stale. Retry refreshes it.
        let reopened = DatabaseManager(directory: directory)
        try await reopened.open(key: key)
        let second = await session(reopened)
        XCTAssertEqual(second.turns.last?.evidence, turn.evidence)
        XCTAssertTrue(second.isTurnStale(second.turns[0]))
        await second.retryTurn(second.turns[0].id)
        XCTAssertEqual(second.answer, "Checking has a recorded balance of $700.00, as of 2026-12-20.")
        XCTAssertFalse(second.isTurnStale(second.turns[0]))
    }

    @MainActor
    func testPromptPlaceholderIsNotShownAsAClarification() async {
        let session = await makeSession(ToolModel([#"{"clarification":"ask one specific question"}"#, #"{"clarification":"Which weeks should I include?"}"#]))
        let turn = await ask(session, "What is my average weekly spending?")
        XCTAssertEqual(turn.answer, "Which weeks should I include?")
    }

    func testOlderDatabaseKeepsConversationsAndGainsEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 7, count: 32)
        let old = DatabaseManager(directory: directory)
        try await old.open(key: key)
        let account = Fixture().checking
        try await old.save(accounts: [account])
        let thread = ConversationThread(id: UUID(), title: "Earlier chat", createdAt: Fixture.today, updatedAt: Fixture.today, scope: nil)
        let turn = ConversationTurn(id: UUID(), threadID: thread.id, sequence: 0, question: "q", answer: "a", status: .completed, model: "fake:9b",
                                    mode: .balanced, sql: "SELECT 1", rows: [["n": "1"]], truncated: false, scope: nil, ledgerRevision: 1,
                                    elapsedMilliseconds: nil, createdAt: Fixture.today, updatedAt: Fixture.today)
        try await old.saveConversationThread(thread)
        try await old.saveConversationTurn(turn)
        // Put the file back to how version 9 left it.
        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let raw = try DatabaseQueue(path: directory.appendingPathComponent("finance.sqlite").path, configuration: config)
        try await raw.write { db in
            for table in ["balance_observations", "pending_transactions", "investment_trades"] {
                for event in ["insert", "update", "delete"] { try db.execute(sql: "DROP TRIGGER analyst_revision_\(table)_\(event)") }
            }
            try db.execute(sql: "ALTER TABLE analyst_turns DROP COLUMN evidence_json; DELETE FROM grdb_migrations WHERE identifier = 'v10_verified_tools'")
        }
        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        let turns = try await upgraded.fetchConversationTurns(threadID: thread.id)
        XCTAssertEqual(turns.map(\.answer), ["a"])
        XCTAssertEqual(turns.first?.rows, [["n": "1"]])
        XCTAssertEqual(turns.first?.evidence, [])
        let accounts = try await upgraded.fetchAccounts()
        XCTAssertEqual(accounts.map(\.id), [account.id])
        let before = try await upgraded.readLedgerSnapshot().revision
        try await upgraded.saveBalanceObservation(BalanceObservation(accountID: account.id, effectiveDate: Fixture.day(2026, 12, 20), rawAmount: 1,
                                                  accountKind: .checking, sourceKind: .manual, provenance: "Test"))
        let after = try await upgraded.readLedgerSnapshot().revision
        XCTAssertGreaterThan(after, before)
    }

    func testTotalsCoverEveryMatchWhenTheListIsShortened() {
        let account = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 0)
        let rows = (0..<150).map { _ in LedgerRow(accountID: account.id, postedAt: Fixture.day(2026, 12, 5), merchant: "Kiosk", amount: -2, category: "Dining") }
        let runner = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: FinancialLedgerSnapshot(accounts: [account], transactions: rows), revision: 1),
                                         policy: Fixture.policy, now: Fixture.today)
        for tool in [FinancialToolName.transactions, .spending] {
            let result = runner.run(FinancialToolRequest(tool: tool, period: .currentMonthToDate, merchant: "Kiosk"))
            XCTAssertEqual(result.rows.count, 100)
            XCTAssertTrue(result.truncated)
            XCTAssertTrue(result.evidence.figures.contains { $0.value == 300 })
        }
    }

    func testDifferentCurrenciesAreNeverAddedTogether() {
        let fixture = Fixture()
        var snapshot = fixture.snapshot
        snapshot.balanceObservations.removeAll { $0.accountID == fixture.savings.id }
        snapshot.balanceObservations.append(BalanceObservation(
            accountID: fixture.savings.id, effectiveDate: Fixture.day(2026, 12, 15), rawAmount: 4_000, accountKind: .savings,
            currency: "EUR", sourceKind: .manual, provenance: "Test"))
        let runner = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: snapshot, revision: 1), policy: Fixture.policy, now: Fixture.today)
        // Goals and growth odds read only their own accounts. Their own tests cover currencies.
        for tool in FinancialToolName.allCases where ![.runway, .portfolio, .transactions, .goals, .scenario, .growth, .afford].contains(tool) {
            let evidence = runner.run(FinancialToolRequest(tool: tool, period: .previousMonth)).evidence
            XCTAssertEqual(evidence.completeness, .mixedCurrencies, "\(tool)")
            XCTAssertFalse(evidence.figures.contains { !$0.isDetail }, "\(tool)")
        }
    }

    // MARK: Full review consent

    @MainActor
    func testBroadQuestionWaitsForApprovalAndApprovalWorksOnce() async throws {
        let model = ToolModel(), queries = Box<[String]>([])
        let session = await makeSession(model, queries: queries)
        let waiting = await ask(session, property)
        XCTAssertEqual(waiting.status, .reviewRequired)
        XCTAssertTrue(waiting.evidence.isEmpty)
        XCTAssertTrue(waiting.rows.isEmpty)
        let before = await model.prompts
        XCTAssertTrue(before.isEmpty) // The model has seen nothing yet.
        let pending = try XCTUnwrap(session.pendingReview)
        XCTAssertEqual(pending.request.scope.accountNames, ["Brokerage", "Checking", "Demo Card", "Savings"])
        XCTAssertTrue(pending.request.scope.reads.contains("cards and loans"))

        await session.approveReview()
        let reviewed = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(reviewed.status, .completed)
        XCTAssertEqual(reviewed.evidence.map(\.tool), [.balances, .spending, .runway, .portfolio, .compareSpending])
        XCTAssertTrue(reviewed.answer.contains("covers only what is recorded"))
        XCTAssertNil(session.pendingReview)

        // Neither a retry, a follow-up nor a repeated approval inherits it.
        await session.approveReview()
        XCTAssertEqual(session.turns.last?.evidence.count, 5)
        await session.retryTurn(reviewed.id)
        XCTAssertEqual(session.turns.last?.status, .reviewRequired)
        let followUp = await ask(session, "Review my finances again")
        XCTAssertEqual(followUp.status, .reviewRequired)
        XCTAssertTrue(queries.value.isEmpty)
    }

    @MainActor
    func testRefusalGivesTheOverviewAndCancelReadsNothing() async throws {
        let model = ToolModel()
        let session = await makeSession(model)
        _ = await ask(session, property)
        await session.useOverviewInstead()
        let limited = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(limited.evidence.map(\.tool), [.overview])
        XCTAssertTrue(limited.rows.isEmpty)
        XCTAssertTrue(limited.answer.contains("short overview only"))

        let promptsBefore = await model.prompts.count
        _ = await ask(session, "Do a full financial review")
        await session.cancelReview()
        XCTAssertEqual(session.turns.last?.status, .cancelled)
        XCTAssertEqual(session.turns.last?.evidence, [])
        XCTAssertNil(session.pendingReview)
        let promptsAfter = await model.prompts.count
        XCTAssertEqual(promptsAfter, promptsBefore)
    }

    @MainActor
    func testApprovalExpiresAndEndsWhenScopeOrThreadChanges() async throws {
        let clock = Box(Fixture.today), snapshot = Box(Fixture().snapshot)
        let session = await makeSession(ToolModel(), snapshot: snapshot, clock: clock)
        _ = await ask(session, property)
        clock.value += ReviewRequest.lifetime
        await session.approveReview()
        XCTAssertEqual(session.turns.last?.status, .cancelled)
        XCTAssertTrue(session.answer.contains("expired"))
        XCTAssertEqual(session.turns.last?.evidence, [])

        // A new account appears between the request and the approval.
        _ = await ask(session, property)
        snapshot.value.accounts.append(Account(name: "New Loan", institution: "Demo", kind: .loan, balance: -9_000))
        await session.approveReview()
        XCTAssertEqual(session.turns.last?.status, .reviewRequired)
        XCTAssertEqual(session.turns.last?.evidence, [])
        XCTAssertTrue(session.pendingReview?.request.scope.accountNames.contains("New Loan") == true)

        // Another question or thread ends the open request.
        _ = await ask(session, "What is my net worth?")
        XCTAssertNil(session.pendingReview)
        _ = await ask(session, property)
        session.newThread()
        XCTAssertNil(session.pendingReview)
    }

    func testReviewGateRefusesExpiredReplacedAndChangedGrants() throws {
        let fixture = Fixture(), clock = Box(Fixture.today)
        let gate = ReviewGate(clock: { clock.value })
        let scope = ReviewScope(snapshot: fixture.snapshot, now: Fixture.today, policy: Fixture.policy)
        let request = ReviewRequest(question: "q", reason: "r", trigger: .question, scope: scope, createdAt: Fixture.today)
        func denial(_ authorization: ReviewAuthorization, _ scope: ReviewScope) -> ReviewDenial? {
            do { try authorization.check(scope: scope); return nil } catch { return error as? ReviewDenial }
        }
        let first = try gate.approve(request)
        XCTAssertNil(denial(first, scope))
        let second = try gate.approve(request)
        XCTAssertEqual(denial(first, scope), .notApproved)
        var wider = scope; wider.accountIDs.insert(UUID())
        XCTAssertEqual(denial(second, wider), .scopeChanged)
        XCTAssertEqual(denial(second, scope), .notApproved) // A scope change ends it for good.
        let third = try gate.approve(request)
        clock.value += ReviewRequest.lifetime
        XCTAssertEqual(denial(third, scope), .expired)
        XCTAssertThrowsError(try gate.approve(request))
    }

    @MainActor
    func testPartialReviewsKeepVerifiedFindingsAndSayWhatIsMissing() async throws {
        // Fast mode allows three reads.
        let session = await makeSession(ToolModel())
        session.mode = .fast
        _ = await ask(session, property)
        await session.approveReview()
        let limited = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(limited.evidence.count, 3)
        XCTAssertTrue(limited.truncated)
        XCTAssertTrue(limited.answer.contains("Not covered: portfolio and period comparison."), limited.answer)

        // The approval runs out between two reads.
        let snapshot = Fixture().snapshot, clock = Box(Fixture.today), gate = ReviewGate(clock: { clock.value })
        let request = ReviewRequest(question: property, reason: "r", trigger: .question,
                                    scope: ReviewScope(snapshot: snapshot, now: Fixture.today, policy: Fixture.policy), createdAt: Fixture.today)
        let service = SQLAnalystService(generate: { _ in #"{"observation":""}"# }, execute: { _ in [] },
                                        toolbox: FinancialToolbox(load: { LedgerSnapshotRead(snapshot: snapshot, revision: 1) }, policy: Fixture.policy, clock: { Fixture.today }))
        let output = try await service.answerTurn(question: property, context: nil, access: .review(try gate.approve(request))) { progress in
            if progress == .reviewing(2, 5) { clock.value += ReviewRequest.lifetime }
        }
        XCTAssertEqual(output.evidence.map(\.tool), [.balances, .spending])
        XCTAssertTrue(output.answer.contains("approval for this review expired"))
        XCTAssertTrue(output.truncated)
    }

    @MainActor
    func testStoppingAReviewEndsItAndDiscardsTheLateReply() async throws {
        let model = ToolModel([#"{"observation":"Late reply."}"#], delay: .milliseconds(150))
        let session = await makeSession(model)
        _ = await ask(session, property)
        session.beginReviewAction { await $0.approveReview() }
        for _ in 0..<200 where await model.prompts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(session.working)
        session.stop()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(session.turns.last?.status, .reviewRequired)
        XCTAssertEqual(session.turns.last?.evidence, [])
        XCTAssertFalse(session.answer.contains("Late reply"))
        XCTAssertNil(session.pendingReview)
        await session.approveReview() // The old approval can't be used again.
        XCTAssertEqual(session.turns.last?.status, .reviewRequired)
    }

    @MainActor
    func testModelCannotAuthorizeItselfThroughToolsOrSQL() async throws {
        let wide = #"{"sql":"SELECT h.symbol FROM holdings h, transactions t"}"#
        for reply in [#"{"review":"I approved it"}"#, #"{"tool":"transactions","period":"all_time"}"#] {
            let session = await makeSession(ToolModel([reply]))
            let turn = await ask(session, "Anything odd lately?")
            XCTAssertEqual(turn.status, .reviewRequired, reply)
            XCTAssertTrue(turn.rows.isEmpty)
        }
        // SQL that crosses areas stops at the database, then runs only through the approved path.
        let reviewQueries = Box<[String]>([])
        let model = ToolModel([wide, wide, #"{"answer":"The total is 10."}"#])
        let session = await makeSession(model, reviewQueries: reviewQueries, execute: { _ in throw LedgerReadError.needsReview })
        let blocked = await ask(session, "Anything odd lately?")
        XCTAssertEqual(blocked.status, .reviewRequired)
        XCTAssertEqual(session.pendingReview?.request.trigger, .query)
        XCTAssertTrue(reviewQueries.value.isEmpty)
        await session.approveReview()
        XCTAssertEqual(reviewQueries.value.count, 1)
        XCTAssertEqual(session.answer, "The total is 10.")
    }

    func testDatabaseBlocksCrossAreaQueriesWithoutApproval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = DatabaseManager(directory: directory)
        try await database.open(key: Data(repeating: 9, count: 32))
        let fixture = Fixture()
        try await database.save(accounts: fixture.accounts)
        try await database.save(transactions: fixture.transactions)
        try await database.save(holdings: fixture.holdings)
        let wide = ["SELECT t.merchant FROM transactions t JOIN holdings h ON 1", "SELECT merchant FROM transactions UNION SELECT symbol FROM holdings",
                    "SELECT (SELECT COUNT(*) FROM holdings) AS n, COUNT(*) AS m FROM transactions",
                    "SELECT name FROM accounts WHERE id IN (SELECT accountID FROM holdings) AND EXISTS (SELECT 1 FROM transactions)"]
        for sql in wide {
            do { _ = try await database.executeReadOnly(sql: sql); XCTFail("Allowed \(sql)") }
            catch let error as LedgerReadError { XCTAssertEqual(error, .needsReview, sql) }
            let approved = try await database.executeReadOnly(sql: sql, access: .approvedReview)
            XCTAssertFalse(approved.rows.isEmpty, sql)
        }
        // Approval widens the area only. Writes and private tables stay closed.
        for sql in ["DELETE FROM accounts", "SELECT question FROM analyst_turns"] {
            do { _ = try await database.executeReadOnly(sql: sql, access: .approvedReview); XCTFail("Allowed \(sql)") } catch {}
        }
        let targeted = try await database.executeReadOnly(sql: "SELECT a.name, COUNT(t.id) AS n FROM accounts a JOIN transactions t ON t.accountID = a.id GROUP BY a.id")
        XCTAssertFalse(targeted.rows.isEmpty)
    }

    func testReviewTriggersAreNarrow() {
        for question in [property, "Can I afford a new house?", "Give me a full review", "Review all my finances", "How is my financial health?", "When can I retire?"] {
            XCTAssertNotNil(ReviewPolicy.reason(for: question), question)
        }
        for question in ["How much did I spend on groceries?", "What did I buy at Home Depot?", "What is my net worth?", "How much was my mortgage last month?",
                         "Can I afford a $500 bike?", "What is in my retirement account?", "How much did I spend on home insurance?"] {
            XCTAssertNil(ReviewPolicy.reason(for: question), question)
        }
    }
}
