import AppKit
import GRDB
import SwiftUI
import XCTest
@testable import LocalFinanceApp

private actor ScriptedModel: LocalModelProvider {
    var replies: [String]
    private(set) var prompts: [String] = []
    init(_ replies: [String] = []) { self.replies = replies }
    func queue(_ texts: String...) { replies += texts }
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) async throws -> String {
        prompts.append(prompt)
        guard !replies.isEmpty else { throw ModelError.offline }
        return replies.removeFirst()
    }
}

/// Fictional goals and accounts. "Today" is 21 December 2026.
@MainActor
final class GoalsPhase12Tests: XCTestCase {
    nonisolated private static let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    nonisolated private static let today = LedgerDay(year: 2026, month: 12, day: 21)!
    nonisolated private static let now = today.startOfDay(in: LedgerCalendar.gmt).addingTimeInterval(43_200)
    nonisolated private static let key = Data(repeating: 7, count: 32)
    nonisolated private static func month(_ year: Int, _ month: Int) -> LedgerYearMonth { LedgerYearMonth(year: year, month: month)! }

    private let savings = Account(name: "Savings", institution: "Demo", kind: .savings, balance: 5_000)
    private let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 200_000)
    private let card = Account(name: "Demo Card", institution: "Demo", kind: .creditCard, balance: -400)
    private var directory: URL!

    override func setUp() async throws { directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func house() -> FinancialGoal {
        var goal = FinancialGoal(name: "House", target: 20_000, date: Self.month(2029, 12), enteredStart: 5_000, monthlyContribution: 350, contributionGrowth: 0,
                                 annualReturn: 5, volatility: 10, inflation: 3, fee: Decimal(string: "0.5"), trials: 400, seed: 42)
        goal.status = .approved
        return goal
    }
    private func retirement() -> FinancialGoal {
        var goal = FinancialGoal(name: "Retirement", kind: .retirement, date: Self.month(2047, 1), planThrough: Self.month(2077, 12), yearlySpending: 60_000, yearlyIncome: 24_000, enteredStart: 200_000,
                                 monthlyContribution: 1_000, contributionGrowth: 2, annualReturn: 6, volatility: 12, inflation: 3, fee: 0, trials: 400, seed: 42)
        goal.status = .approved
        return goal
    }
    private func project(_ goal: FinancialGoal, start: Decimal? = nil) throws -> GoalProjection {
        try GoalProjection.run(GoalPlan(goal, start: start ?? goal.enteredStart ?? 0, today: Self.today), trials: goal.trials, seed: goal.seed)
    }
    private func expect<E: Error & Equatable>(_ expected: E, line: UInt = #line, _ action: () async throws -> Void) async {
        do { try await action(); XCTFail("Expected \(expected)", line: line) } catch { XCTAssertEqual(error as? E, expected, line: line) }
    }

    // MARK: Engine

    func testZeroVolatilityMatchesTheClosedForm() throws {
        var goal = house()
        goal.volatility = 0
        let run = try project(goal), n = 36.0
        XCTAssertEqual(run.plan.months, 36)
        // Worked out separately: growth on the start, plus an annuity paid at each month end.
        let g = pow(1.05 * 0.995, 1.0 / 12), expected = 5_000 * pow(g, n) + 350 * (pow(g, n) - 1) / (g - 1)
        XCTAssertEqual(run.end.steady, expected, accuracy: 0.001)
        for band in run.end.bands { XCTAssertEqual(band, run.end.steady) }
        for point in run.points { XCTAssertEqual(Set(point.bands), [point.steady]) }
        XCTAssertEqual(run.steadySucceeds, expected >= 20_000)
        XCTAssertEqual(run.successes, expected >= 20_000 ? 400 : 0)
        // The amount needed really is the edge between failing and succeeding.
        let needed = try XCTUnwrap(run.steadyContributionNeeded)
        XCTAssertEqual(needed, (20_000 - 5_000 * pow(g, n)) * (g - 1) / (pow(g, n) - 1), accuracy: 0.001)
        goal.monthlyContribution = FinancialToolRunner.roundedUp(needed)
        XCTAssertEqual(try project(goal).successes, 400)
        goal.monthlyContribution! -= 1
        XCTAssertEqual(try project(goal).successes, 0)
        // Without growth, contributions simply add up.
        goal = house()
        (goal.annualReturn, goal.volatility, goal.inflation, goal.fee) = (0, 0, 0, 0)
        XCTAssertEqual(try project(goal).end.steady, 5_000 + 350 * 36, accuracy: 1e-6)
        goal.contributionGrowth = 10
        XCTAssertEqual(try project(goal).end.steady, 5_000 + 12 * 350 * (1 + 1.1 + 1.21), accuracy: 1e-6)
    }

    func testRetirementWithdrawalsMatchHandCalculation() throws {
        var goal = retirement()
        (goal.annualReturn, goal.volatility, goal.inflation, goal.contributionGrowth) = (0, 0, 0, 0)
        (goal.date, goal.planThrough) = (Self.month(2027, 4), Self.month(2027, 8))
        // January to March add 1,000 each. April to August each pay out 36,000 / 12.
        let run = try project(goal, start: 10_000)
        XCTAssertEqual(run.points.map(\.steady), [10_000, 11_000, 12_000, 13_000, 10_000, 7_000, 4_000, 1_000, 0])
        XCTAssertEqual(run.atRetirement?.steady, 13_000)
        XCTAssertFalse(run.steadySucceeds)
        XCTAssertEqual(run.steadyRunsOut, Self.month(2027, 8))
        XCTAssertEqual(try project(goal, start: 12_000).successes, 400)
        XCTAssertEqual(try XCTUnwrap(run.steadyContributionNeeded), 5_000 / 3, accuracy: 0.001)
        // Spending in today’s money rises with inflation.
        goal.inflation = 12
        XCTAssertEqual(try project(goal, start: 100_000).withdrawn, (3...7).reduce(0) { $0 + 3_000 * pow(1.12, Double($1) / 12) }, accuracy: 0.001)
        // Retiring now is allowed. There is nothing left to contribute.
        goal.date = Self.month(2020, 1)
        XCTAssertEqual(try project(goal, start: 1_000).contributed, 0)
        XCTAssertNil(try project(goal, start: 1_000).steadyContributionNeeded)
    }

    func testSeedsRepeatAndTrialsFollowTheAssumptions() throws {
        let goal = house(), first = try project(goal)
        XCTAssertEqual(first, try project(goal))
        var other = goal
        other.seed = 43
        XCTAssertNotEqual(first.end.bands, try project(other).end.bands)
        for point in first.points { XCTAssertEqual(point.bands, point.bands.sorted()) }
        // One year from a lump sum: the average grows by the return, and the spread is the volatility.
        var lump = goal
        (lump.date, lump.monthlyContribution, lump.fee, lump.annualReturn, lump.volatility) = (Self.month(2027, 12), 0, 0, 7, 15)
        let plan = try GoalPlan(lump, start: 100, today: Self.today)
        let ends = try (0..<4_000).map { try GoalProjection.run(plan, trials: 1, seed: $0).end.bands[2] }
        let mean = ends.reduce(0, +) / 4_000, spread = (ends.reduce(0) { $0 + pow($1 - mean, 2) } / 4_000).squareRoot()
        XCTAssertEqual(mean, 107, accuracy: 1)
        XCTAssertEqual(spread, 15, accuracy: 0.75)
    }

    func testLaterRetirementAndLargerContributionsHelp() throws {
        let goal = retirement(), standing = GoalStanding(amount: 200_000, currency: "USD", accounts: "")
        let later = try GoalComparison.run(goal, standing: standing, today: Self.today, changes: GoalChanges(date: Self.month(2052, 1)))
        let saved = later.saved, changed = try XCTUnwrap(later[.changed]?.projection)
        XCTAssertGreaterThan(changed.successes, saved.successes)
        XCTAssertEqual(changed.plan.withdrawalStep, saved.plan.withdrawalStep! + 60)
        XCTAssertEqual(changed.seed, saved.seed)
        XCTAssertEqual(saved.atRetirement?.month, Self.month(2046, 12))
        XCTAssertGreaterThan(try XCTUnwrap(later[.better]).projection.successes, saved.successes)
        XCTAssertLessThan(try XCTUnwrap(later[.worse]).projection.successes, saved.successes)
        let more = try GoalComparison.run(goal, standing: standing, today: Self.today, changes: GoalChanges(monthlyContribution: 2_000), cases: false)
        XCTAssertGreaterThan(more.items[1].projection.successes, more.saved.successes)
        XCTAssertEqual(more.saved, saved)
    }

    func testRealAndNominalAmounts() throws {
        var goal = house()
        let run = try project(goal), end = run.end
        XCTAssertEqual(end.inflation, pow(1.03, 3), accuracy: 1e-12)
        XCTAssertEqual(end.value(end.steady, real: true) * end.inflation, end.value(end.steady, real: false), accuracy: 1e-6)
        XCTAssertLessThan(run.median(end, real: true), run.median(end, real: false))
        XCTAssertEqual(run.points[0].value(5_000, real: true), 5_000)
        // A target in today’s money is a harder one, by exactly inflation.
        goal.targetBasis = .todaysMoney
        let real = try project(goal)
        XCTAssertEqual(try XCTUnwrap(real.plan.targetAtEnd), 20_000 * pow(1.03, 3), accuracy: 1e-6)
        XCTAssertLessThan(real.successes, run.successes)
        XCTAssertEqual(real.end.bands, end.bands)
    }

    func testInvalidInputsAreRefusedInWords() throws {
        let blank = FinancialGoal().problems(today: Self.today)
        for word in ["name", "target amount", "target month", "starting amount", "monthly contribution"] { XCTAssertTrue(blank.contains { $0.contains(word) }, word) }
        // Goals get these from market history. With one of them typed, the others are needed too.
        let retiring = FinancialGoal(kind: .retirement).problems(today: Self.today)
        for word in ["yearly spending", "other yearly income", "retirement month", "last month"] { XCTAssertTrue(retiring.contains { $0.contains(word) }, word) }
        for word in ["average yearly return", "volatility", "inflation", "fee"] {
            XCTAssertFalse(blank.contains { $0.contains(word) }, word)
            XCTAssertFalse(retiring.contains { $0.contains(word) }, word)
        }
        for kind in FinancialGoal.Kind.allCases {
            let partly = FinancialGoal(kind: kind, annualReturn: 5).problems(today: Self.today)
            for word in ["volatility", "inflation"] { XCTAssertTrue(partly.contains { $0.contains(word) }, word) }
        }
        XCTAssertEqual(house().problems(today: Self.today), [])
        XCTAssertEqual(retirement().problems(today: Self.today), [])
        let bad: [(String, (inout FinancialGoal) -> Void)] = [
            ("past date", { $0.date = Self.month(2026, 12) }), ("too far", { $0.date = Self.month(2110, 1) }), ("zero target", { $0.target = 0 }), ("negative", { $0.monthlyContribution = -1 }),
            ("not a number", { $0.monthlyContribution = .nan }), ("return", { $0.annualReturn = -60 }), ("volatility", { $0.volatility = 101 }), ("fee", { $0.fee = 11 }), ("inflation", { $0.inflation = nil }),
            ("trials", { $0.trials = 0 }), ("many trials", { $0.trials = 1_000_000 }), ("seed", { $0.seed = -1 }), ("shift", { $0.worse.annualReturn = .nan }), ("shifted", { $0.annualReturn = -49 }), ("start", { $0.enteredStart = nil })
        ]
        for (name, change) in bad {
            var goal = house()
            change(&goal)
            XCTAssertFalse(goal.problems(today: Self.today).isEmpty, name)
            XCTAssertThrowsError(try GoalPlan(goal, start: 0, today: Self.today), name)
        }
        var plan = retirement()
        plan.planThrough = plan.date
        XCTAssertFalse(plan.problems(today: Self.today).isEmpty)
        for text in ["12abc", "", "1.2.3", "--4", "1e9", "$"] { XCTAssertNil(DecimalField.parse(text), text) }
        XCTAssertEqual(DecimalField.parse(" $1,250.50 "), Decimal(string: "1250.50"))
        XCTAssertEqual(DecimalField.parse("-2%"), -2)
    }

    func testLongProjectionStopsQuickly() async throws {
        var goal = retirement()
        (goal.trials, goal.planThrough) = (20_000, Self.month(2106, 12))
        let plan = try GoalPlan(goal, start: 1_000, today: Self.today)
        let task = Task.detached { try GoalProjection.run(plan, trials: 20_000, seed: 1) }
        try await Task.sleep(for: .milliseconds(20))
        let clock = ContinuousClock(), started = clock.now
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(2))
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    // MARK: Storage

    private func open(_ directory: URL? = nil) async throws -> DatabaseManager {
        let database = DatabaseManager(directory: directory ?? self.directory)
        try await database.open(key: Self.key)
        return database
    }
    private func seeded() async throws -> DatabaseManager {
        let database = try await open()
        try await database.save(accounts: [savings, brokerage, card])
        try await database.save(transactions: [LedgerRow(accountID: savings.id, postedAt: Self.now.addingTimeInterval(-86_400 * 5), merchant: "Green Market", amount: -40, category: "Groceries")])
        return database
    }
    private func toolbox(_ database: DatabaseManager) -> FinancialToolbox {
        FinancialToolbox(load: { try await database.readLedgerSnapshot() }, policy: Self.policy, clock: { Self.now }, revision: { try await database.fetchLedgerRevision() }, goalsRevision: { try await database.goalsRevision() })
    }
    private func add(_ goal: FinancialGoal, to database: DatabaseManager) async throws -> FinancialGoal {
        var goal = goal
        goal.status = .suggested
        let read = try await database.readLedgerSnapshot()
        return try await database.saveGoal(goal, standing: GoalStanding.read(goal, snapshot: read.snapshot, now: Self.now, policy: Self.policy), today: Self.today)
    }

    func testGoalsAreSavedEditedAndDeletedWithoutTouchingTheLedger() async throws {
        let database = try await seeded()
        let before = (try await database.fetchAccounts(), try await database.fetchTransactions(), try await database.fetchLedgerRevision())
        var linked = house()
        (linked.accountIDs, linked.enteredStart) = ([savings.id], nil)
        let saved = try await add(linked, to: database)
        XCTAssertEqual(saved.startedWith, 5_000)
        XCTAssertEqual(saved.startedOn, Self.today)
        var edited = saved
        edited.target = 25_000
        let next = try await database.saveGoal(edited, standing: nil, today: Self.today)
        XCTAssertEqual(next.revision, 2)
        XCTAssertEqual(next.startedWith, 5_000)
        // An older copy of the form can’t overwrite a newer edit.
        await expect(GoalError.stale) { _ = try await database.saveGoal(edited, standing: nil, today: Self.today) }
        await expect(GoalError.invalid(["Another goal is already called “house”."])) { var copy = self.house(); copy.name = "house"; _ = try await self.add(copy, to: database) }
        var broken = next
        broken.volatility = nil
        do { _ = try await database.saveGoal(broken, standing: nil, today: Self.today); XCTFail() } catch {}
        _ = try GoalComparison.run(next, standing: GoalStanding(amount: 5_000, currency: "USD", accounts: ""), today: Self.today)

        let reopened = try await open()
        let found = try await reopened.readGoals()
        XCTAssertEqual(found.approved.map(\.target), [25_000])
        XCTAssertEqual(found.approved.first?.date, Self.month(2029, 12))
        let raw = try Data(contentsOf: directory.appendingPathComponent("finance.sqlite"))
        XCTAssertNil(raw.range(of: Data("House".utf8)))
        do { _ = try await reopened.executeReadOnly(sql: "SELECT id FROM goals"); XCTFail("The model could read goals.") } catch {}

        try await database.deleteGoal(saved.id)
        await expect(GoalError.gone) { _ = try await database.saveGoal(next, standing: nil, today: Self.today) }
        let after = (try await database.fetchAccounts(), try await database.fetchTransactions(), try await database.fetchLedgerRevision())
        XCTAssertEqual(before.0.map(\.balance), after.0.map(\.balance))
        XCTAssertEqual(before.1.map(\.amount), after.1.map(\.amount))
        XCTAssertEqual(before.2, after.2)
        _ = try await add(house(), to: database)
        try await database.resetLedgerData()
        let left = try await database.readGoals().approved
        XCTAssertTrue(left.isEmpty)
    }

    func testOlderDatabaseGainsGoals() async throws {
        let database = try await seeded()
        let writer = await database.writer
        try await writer?.write { db in
            try db.execute(sql: "DROP TABLE goals; DROP TABLE goal_state; ALTER TABLE analyst_turns DROP COLUMN goal_id; DELETE FROM grdb_migrations WHERE identifier = 'v15_goals'")
        }
        let upgraded = try await open()
        let accounts = try await upgraded.fetchAccounts()
        XCTAssertEqual(accounts.count, 3)
        _ = try await add(house(), to: upgraded)
        let names = try await upgraded.readLedgerSnapshot().snapshot.goals.map(\.name)
        XCTAssertEqual(names, ["House"])
    }

    func testStartingAmountNeedsUsableAccounts() throws {
        var goal = house()
        goal.enteredStart = nil
        func read(_ ids: Set<UUID>, _ accounts: [Account], goals: [FinancialGoal] = []) throws -> GoalStanding {
            goal.accountIDs = ids
            return try GoalStanding.read(goal, snapshot: FinancialLedgerSnapshot(accounts: accounts, goals: goals), now: Self.now, policy: Self.policy)
        }
        XCTAssertEqual(try read([savings.id, brokerage.id], [savings, brokerage, card]).amount, 205_000)
        XCTAssertTrue(try read([savings.id], [savings]).isStale)
        XCTAssertThrowsError(try read([savings.id], [brokerage]))
        XCTAssertThrowsError(try read([card.id], [card]))
        var other = house()
        (other.id, other.name, other.accountIDs) = (UUID(), "Car", [savings.id])
        XCTAssertTrue(try read([savings.id], [savings], goals: [other]).notes.contains { $0.contains("Car") })
        let mixed = FinancialLedgerSnapshot(accounts: [savings, brokerage], accountCurrencies: [savings.id: "EUR", brokerage.id: "USD"])
        goal.accountIDs = [savings.id, brokerage.id]
        XCTAssertThrowsError(try GoalStanding.read(goal, snapshot: mixed, now: Self.now, policy: Self.policy))
    }

    // MARK: Phrases

    func testQuestionsAboutGoalsAreReadFromTheUsersWords() throws {
        let goals = [house(), retirement()], house = goals[0].id, retire = goals[1].id
        func parse(_ text: String, _ list: [FinancialGoal]? = nil, last: FinancialToolRequest? = nil) -> GoalIntent? {
            GoalIntent.parse(text, goals: list ?? goals, scope: ConversationScope(lastTool: last), today: Self.today)
        }
        func scenario(_ id: UUID, _ changes: GoalChanges? = nil) -> GoalIntent { .read(FinancialToolRequest(tool: .scenario, goalID: id, goalChanges: changes)) }
        let last = FinancialToolRequest(tool: .scenario, goalID: house)
        XCTAssertEqual(parse("Am I on track for my house goal?"), scenario(house))
        XCTAssertEqual(parse("How are my goals doing?"), .read(FinancialToolRequest(tool: .goals)))
        XCTAssertEqual(parse("What if I save $700 a month for my house goal?"), scenario(house, GoalChanges(monthlyContribution: 700)))
        XCTAssertEqual(parse("What if I save $100 more a month?", last: last), scenario(house, GoalChanges(monthlyContribution: 450)))
        XCTAssertEqual(parse("What if the return is 4% and inflation is 5%?", last: last), scenario(house, GoalChanges(annualReturn: 4, inflation: 5)))
        XCTAssertEqual(parse("What if my house goal costs $30k by June 2031?"), scenario(house, GoalChanges(target: 30_000, date: Self.month(2031, 6))))
        XCTAssertEqual(parse("What if I retire 5 years later?"), scenario(retire, GoalChanges(date: Self.month(2052, 1))))
        XCTAssertEqual(parse("What if I retire in 2050 and spend $4,000 a month?"), scenario(retire, GoalChanges(date: Self.month(2050, 1), yearlySpending: 48_000)))
        for unclear in ["What if I retire at 62?", "What if I save $700 for my house goal?", "What if my house goal changes by 5%?", "What if I save more for a goal?"] {
            guard case .clarify? = parse(unclear) else { XCTFail("\(unclear): \(String(describing: parse(unclear)))"); continue }
        }
        guard case .clarify? = parse("Am I on track for my goals?", []) else { return XCTFail() }
        // These belong to other parts of Shepherd.
        for question in ["Can I retire at 60?", "What if I buy a house?", "How much did I spend on groceries?", "What if I spend $50 less on dining?", "Categorize Green Market as House", "Show my spending", "How much did I spend on house repairs?"] {
            XCTAssertNil(parse(question), question)
        }

        guard case .suggest(let new)? = parse("I want to save $20,000 for a car by June 2030", []) else { return XCTFail() }
        XCTAssertEqual([new.name, "\(new.target!)", new.date!.description, new.status.rawValue], ["Car", "20000", "2030-06", "suggested"])
        XCTAssertNil(new.annualReturn); XCTAssertNil(new.volatility); XCTAssertNil(new.inflation); XCTAssertNil(new.fee); XCTAssertNil(new.monthlyContribution); XCTAssertNil(new.enteredStart)
        guard case .suggest(let edit)? = parse("Change my house goal to $500 a month") else { return XCTFail() }
        XCTAssertEqual(edit.replaces, house)
        XCTAssertEqual(edit.monthlyContribution, 500)
        XCTAssertNotEqual(edit.id, house)
    }

    // MARK: Chat

    private func session(_ database: DatabaseManager, _ model: ScriptedModel = ScriptedModel(), brief: Bool = false) async -> AnalystSession {
        let session = AnalystSession(provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { try await database.executeReadOnly(sql: $0) }, store: database, clock: { Self.now },
                                     toolbox: toolbox(database), changes: database, goals: database)
        await session.refreshModels()
        session.selectModel("fake:9b"); session.briefAnswers = brief
        return session
    }
    @discardableResult private func ask(_ session: AnalystSession, _ question: String) async throws -> ConversationTurn {
        session.question = question
        await session.ask(clearDraftOnSuccess: true)
        return try XCTUnwrap(session.turns.last)
    }

    func testChatProjectsAGoalInFixedWords() async throws {
        for brief in [false, true] {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let database = try await seeded(), model = ScriptedModel(), session = await session(database, model, brief: brief)
            let goal = try await add(house(), to: database)
            let turn = try await ask(session, "What if I save $700 a month for my house goal?")
            XCTAssertEqual(turn.status, .completed, turn.answer)
            XCTAssertEqual(turn.evidence.map(\.tool), [.scenario])
            for part in ["With your saved plan for House", "With $700 a month instead", "of 400 trials", "today’s money", "not a promise"] { XCTAssertTrue(turn.answer.contains(part), "\(part): \(turn.answer)") }
            let evidence = turn.evidence[0], notes = evidence.notes.joined(separator: " ")
            for part in ["5% average yearly return", "10% volatility", "3% inflation", "0.5% yearly fee", "400 trials over 36 months, with seed 42", "A trial succeeds if", "Better case: +2", "Not modeled"] { XCTAssertTrue(notes.contains(part), part) }
            XCTAssertTrue(evidence.figures.contains { $0.label == "Your plan: 10th percentile" } && evidence.figures.contains { $0.label == "Your plan: 90th percentile" })
            // The model never words a projection.
            let prompts = await model.prompts
            XCTAssertTrue(prompts.isEmpty)
            let follow = try await ask(session, "And what if I save $800 a month?")
            XCTAssertTrue(follow.answer.contains("With $800 a month instead"), follow.answer)
            let unchanged = try await database.readGoals().approved
            XCTAssertEqual(unchanged.first?.monthlyContribution, 350)

            // Changing the goal makes the saved answers out of date, and leaves the ledger’s revision alone.
            XCTAssertFalse(session.isTurnStale(turn))
            var edited = goal
            edited.monthlyContribution = 400
            _ = try await database.saveGoal(edited, standing: nil, today: Self.today)
            await session.refreshLedgerRevision()
            XCTAssertTrue(session.isTurnStale(turn))
            let read = try await database.readLedgerSnapshot()
            XCTAssertThrowsError(try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now)) { XCTAssertEqual($0 as? ReportError, .goalChanged) }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testModelCanChooseGoalToolsButNotInventInputs() async throws {
        let database = try await seeded(), model = ScriptedModel(), session = await session(database, model)
        _ = try await add(house(), to: database)
        await model.queue(#"{"tool":"goal_scenario","goal":"House","annualReturn":40,"monthly":9000}"#)
        let turn = try await ask(session, "Could the place we talked about still work out?")
        XCTAssertEqual(turn.evidence.map(\.tool), [.scenario], turn.answer)
        XCTAssertNil(turn.evidence.first?.request?.goalChanges)
        XCTAssertTrue(turn.answer.contains("not a promise"))
        let prompt = await model.prompts.first ?? ""
        XCTAssertTrue(prompt.contains("goal_scenario") && prompt.contains("House"))
        let router = QuestionRouter(snapshot: try await database.fetchFinancialSnapshot(), policy: Self.policy, now: Self.now)
        XCTAssertThrowsError(try router.request(plan: ["tool": "goal_scenario", "goal": "Boat"], scope: ConversationScope()))
        for promise in ["You’ll reach your goal in 2029.", "This is guaranteed.", "You will have enough."] { XCTAssertNotNil(ReplyCheck().problem(promise), promise) }
    }

    func testSuggestedGoalNeedsSaveAndLeavesWithItsChat() async throws {
        let database = try await seeded(), session = await session(database)
        let turn = try await ask(session, "I want to save $20,000 for a car by June 2030")
        XCTAssertEqual(turn.status, .proposal, turn.answer)
        var draft = try XCTUnwrap(turn.goalID.flatMap { session.suggestedGoals[$0] })
        var approved = try await database.readGoals().approved
        XCTAssertTrue(approved.isEmpty)
        // Missing assumptions stop it, even if something calls Save.
        await session.saveGoal(draft)
        XCTAssertNotNil(session.changeErrors[draft.id])
        (draft.accountIDs, draft.monthlyContribution, draft.contributionGrowth, draft.annualReturn, draft.volatility, draft.inflation, draft.fee) = ([savings.id], 300, 0, 4, 8, 2, 0)
        await session.saveGoal(draft)
        XCTAssertNil(session.changeErrors[draft.id])
        approved = try await database.readGoals().approved
        XCTAssertEqual(approved.map(\.name), ["Car"])
        XCTAssertEqual(approved[0].startedWith, 5_000)
        XCTAssertEqual(session.suggestedGoals[draft.id]?.status, .approved)

        // Two suggested edits of one version: the second is out of date once the first is saved.
        let one = try await ask(session, "Change my car goal to $400 a month"), two = try await ask(session, "Set my car goal to $500 a month")
        let first = try XCTUnwrap(one.goalID.flatMap { session.suggestedGoals[$0] }), second = try XCTUnwrap(two.goalID.flatMap { session.suggestedGoals[$0] })
        await session.saveGoal(first)
        await session.saveGoal(second)
        XCTAssertEqual(session.changeErrors[second.id], GoalError.stale.errorDescription)
        approved = try await database.readGoals().approved
        XCTAssertEqual(approved.map(\.monthlyContribution), [400])
        XCTAssertEqual(approved.map(\.revision), [2])

        await session.deleteThread(turn.threadID)
        approved = try await database.readGoals().approved
        XCTAssertEqual(approved.map(\.source), ["Deleted chat"])
        XCTAssertNil(approved[0].threadID)
        let gone = try await database.fetchGoals(ids: [first.id, second.id])
        XCTAssertTrue(gone.isEmpty)
        await expect(GoalError.gone) { _ = try await database.saveGoal(second, standing: nil, today: Self.today) }
    }

    func testProgressAndReports() async throws {
        let database = try await seeded()
        var linked = house()
        (linked.accountIDs, linked.enteredStart) = ([savings.id], nil)
        let goal = try await add(linked, to: database)
        let read = try await database.readLedgerSnapshot(), runner = FinancialToolRunner(read: read, policy: Self.policy, now: Self.now)
        let progress = runner.run(FinancialToolRequest(tool: .goals)).evidence
        XCTAssertTrue(progress.headline.contains("$5,000.00 of $20,000.00, or 25%, with $15,000.00 to go"), progress.headline)
        let scenario = runner.run(FinancialToolRequest(tool: .scenario, goalID: goal.id, goalChanges: GoalChanges(monthlyContribution: 500))).evidence
        let decoded = try JSONDecoder().decode(ToolEvidence.self, from: JSONEncoder().encode(scenario))
        XCTAssertEqual(decoded.request, scenario.request)
        let turn = ConversationTurn(id: UUID(), threadID: UUID(), sequence: 0, question: "Q", answer: "A", status: .completed, model: "m", mode: .fast, sql: "", rows: [], truncated: false, scope: nil,
                                    ledgerRevision: read.revision, createdAt: Self.now, updatedAt: Self.now, evidence: [progress, decoded])
        let report = try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now)
        XCTAssertEqual(report.sections[1].chart?.kind, .line)
        XCTAssertEqual(report.sections[1].tables.map(\.id), ["figures", "projection", "scenarios"])
        XCTAssertNoThrow(try report.validated())
        for format in ReportFormat.allCases { XCTAssertFalse(try XCTUnwrap(ReportSession.data(report, format, ReportExportOptions())).isEmpty) }
        // Answers saved before goals existed still open.
        XCTAssertNil(try JSONDecoder().decode(FinancialToolRequest.self, from: Data(#"{"tool":"spending","measure":"spending","grouping":"category","order":"recent"}"#.utf8)).goalID)
    }

    // MARK: Screen

    func testScreenRunsStopsEditsAndNeverChangesBalances() async throws {
        let database = try await seeded()
        var linked = house()
        (linked.accountIDs, linked.enteredStart, linked.trials) = ([savings.id], nil, 20_000)
        linked.date = Self.month(2106, 1)
        _ = try await add(linked, to: database)
        let session = GoalsSession(store: database, toolbox: toolbox(database)), balances = try await database.fetchAccounts().map(\.balance), revision = try await database.fetchLedgerRevision()
        await session.load()
        XCTAssertTrue(session.isRunning)
        session.stop()
        XCTAssertFalse(session.isRunning); XCTAssertTrue(session.wasStopped); XCTAssertNil(session.comparison)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.comparison)
        var edited = try XCTUnwrap(session.selected)
        (edited.trials, edited.date) = (400, Self.month(2029, 12))
        await session.save(edited)
        XCTAssertNil(session.saveError)
        await session.settle()
        XCTAssertEqual(session.comparison?.items.map(\.role), [.saved, .better, .worse])
        // A quick second change replaces the first, and only the last one is shown.
        session.tryChanges(GoalChanges(monthlyContribution: 500))
        session.tryChanges(GoalChanges(monthlyContribution: 600))
        await session.settle()
        XCTAssertEqual(session.comparison?[.changed]?.goal.monthlyContribution, 600)
        XCTAssertEqual(session.selected?.monthlyContribution, 350)
        let result = session.comparison
        await session.load()
        XCTAssertEqual(session.comparison, result)
        let after = try await database.fetchAccounts().map(\.balance), later = try await database.fetchLedgerRevision()
        XCTAssertEqual(after, balances); XCTAssertEqual(later, revision)
        await session.delete(edited.id)
        XCTAssertTrue(session.goals.isEmpty); XCTAssertNil(session.comparison)
    }

    private func render(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).foregroundStyle(ShepherdPalette.ink).background(ShepherdPalette.canvas))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0, name)
            guard let directory = ProcessInfo.processInfo.environment["SHEPHERD_RENDER_DIR"], let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(scheme).png"))
        }
    }

    func testScreensLayOut() async throws {
        let database = try await seeded(), session = GoalsSession(store: database, toolbox: toolbox(database))
        try render("goals-loading", GoalsView(session: session), width: 960, height: 620)
        await session.load()
        try render("goals-empty", GoalsView(session: session), width: 960, height: 620)
        let first = try await add(house(), to: database), second = try await add(retirement(), to: database)
        await session.load(); await session.settle()
        try render("goals", GoalsView(session: session), width: 1_000, height: 1_350)
        try render("goals-narrow", GoalsView(session: session), width: 640, height: 1_500)
        session.select(second.id)
        try render("goals-running", GoalsView(session: session), width: 960, height: 620)
        await session.settle()
        session.tryChanges(GoalChanges(date: Self.month(2050, 1))); await session.settle()
        try render("goals-retirement", GoalsView(session: session), width: 1_000, height: 1_450)
        session.edit(first)
        let read = try await database.readLedgerSnapshot(), evidence = FinancialToolRunner(read: read, policy: Self.policy, now: Self.now).run(FinancialToolRequest(tool: .scenario, goalID: first.id)).evidence
        let turn = ConversationTurn(id: UUID(), threadID: UUID(), sequence: 0, question: "Am I on track?", answer: "A", status: .completed, model: "m", mode: .fast, sql: "", rows: [], truncated: false, scope: nil,
                                    ledgerRevision: read.revision, createdAt: Self.now, updatedAt: Self.now, evidence: [evidence])
        let section = try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now).sections[0]
        try render("goals-report-chart", ReportChartView(data: try ChartData(XCTUnwrap(section.chart), tables: section.tables)).padding(), width: 700, height: 420)
        try render("goals-form", GoalEditor(goal: first, session: session), width: 720, height: 1_050)
        var draft = FinancialGoal(name: "Car", target: 20_000, date: Self.month(2030, 6))
        draft.threadID = UUID()
        try render("goals-card", GoalSuggestionView(goal: draft, accounts: [savings, brokerage, card], error: "Something went wrong.", today: Self.today, save: { _ in }, decline: {}).padding(), width: 560, height: 1_150)
        try render("goals-stopped", GoalsView(session: { session.run(); session.stop(); return session }()), width: 960, height: 620)
    }
}
