import SwiftUI

/// The Goals screen’s state. Projections run away from the main thread and can be stopped. Nothing here changes a balance.
@MainActor @Observable
final class GoalsSession {
    private let store: any GoalStore
    private let toolbox: FinancialToolbox

    private(set) var goals: [FinancialGoal] = []
    private(set) var standings: [UUID: GoalStanding] = [:]
    /// Why a goal’s starting amount can’t be read, by goal.
    private(set) var standingErrors: [UUID: String] = [:]
    private(set) var accounts: [Account] = []
    private(set) var isLoaded = false
    private(set) var loadError: String?

    private(set) var selectedID: UUID?
    private(set) var comparison: GoalComparison?
    private(set) var changes = GoalChanges()
    private(set) var isRunning = false
    private(set) var wasStopped = false
    private(set) var runError: String?
    private var work: Task<GoalComparison, Error>?
    private var runID = UUID()

    /// The form that is open, for a new goal or an edit.
    var editing: FinancialGoal?
    private(set) var saveError: String?
    private(set) var saving = false

    /// The market-history result for the selected goal.
    let afford: AffordSession
    private var tickers: [UUID: Set<String>] = [:]

    init(store: any GoalStore = DatabaseManager.shared, toolbox: FinancialToolbox = .live) {
        self.store = store; self.toolbox = toolbox; afford = AffordSession(toolbox: toolbox)
    }

    var selected: FinancialGoal? { goals.first { $0.id == selectedID } }
    /// Tickers held in these accounts, except cash, for choosing where new money goes.
    func symbols(for accountIDs: Set<UUID>) -> [String] { accountIDs.reduce(into: Set<String>()) { $0.formUnion(tickers[$1] ?? []) }.sorted() }
    var today: LedgerDay { LedgerDay(from: toolbox.clock(), in: toolbox.policy.calendar) }

    // MARK: Reading

    /// Rereads goals and balances, and projects again only if something behind the projection moved.
    func load() async {
        do {
            let read = try await toolbox.load(), now = toolbox.clock()
            var found: [UUID: GoalStanding] = [:], problems: [UUID: String] = [:]
            for goal in read.snapshot.goals {
                do { found[goal.id] = try GoalStanding.read(goal, snapshot: read.snapshot, now: now, policy: toolbox.policy) }
                catch { problems[goal.id] = error.localizedDescription }
            }
            let before = selected, start = selectedID.flatMap { standings[$0] }
            (goals, standings, standingErrors, accounts, loadError, isLoaded) = (read.snapshot.goals, found, problems, read.snapshot.accounts, nil, true)
            tickers = Dictionary(grouping: PortfolioAnalysis(holdings: read.snapshot.holdings, data: read.snapshot.portfolio).positions.filter { $0.asset != .cash }, by: \.holding.accountID).mapValues { Set($0.compactMap(\.holding.ticker)) }
            if selected == nil { selectedID = goals.first?.id; changes = GoalChanges() }
            if before != selected || start != selectedID.flatMap({ standings[$0] }) || comparison == nil && !isRunning && !wasStopped || comparison.map({ $0.saved.plan.firstMonth != today.yearMonth }) ?? false { run() }
            afford.show(selected)
        } catch {
            (loadError, isLoaded) = (error.localizedDescription, true)
        }
    }

    func select(_ id: UUID) {
        guard id != selectedID else { return }
        selectedID = id
        changes = GoalChanges()
        run()
        afford.show(selected)
    }

    // MARK: Projecting

    func tryChanges(_ next: GoalChanges) {
        changes = next
        run()
    }

    func run() {
        stop()
        (comparison, runError, wasStopped) = (nil, nil, false)
        guard let goal = selected, goal.hasOwnAssumptions else { return }
        guard let standing = standings[goal.id] else { runError = standingErrors[goal.id]; return }
        let id = UUID(), today = today, changes = changes
        runID = id
        isRunning = true
        let task = Task.detached(priority: .userInitiated) { try GoalComparison.run(goal, standing: standing, today: today, changes: changes) }
        work = task
        Task { [weak self] in
            let result = await task.result
            // A newer run, or Stop, has already replaced this one.
            guard let self, self.runID == id else { return }
            self.isRunning = false
            self.work = nil
            switch result {
            case .success(let value): self.comparison = value
            case .failure(is CancellationError): self.wasStopped = true
            case .failure(let error): self.runError = error.localizedDescription
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        work?.cancel()
        work = nil
        runID = UUID()
        isRunning = false
        wasStopped = true
    }

    /// For tests: waits for the current run to settle.
    func settle() async {
        while isRunning || afford.isRunning { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: Saving

    func startNew() {
        saveError = nil
        var goal = FinancialGoal()
        goal.seed = Int.random(in: 1...999_999)
        editing = goal
    }

    func edit(_ goal: FinancialGoal) { saveError = nil; editing = goal }

    /// Called only from the form’s Save button.
    func save(_ goal: FinancialGoal) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        saveError = nil
        do {
            let problems = goal.problems(today: today)
            guard problems.isEmpty else { throw GoalError.invalid(problems) }
            let read = try await toolbox.load()
            let standing = try GoalStanding.read(goal, snapshot: read.snapshot, now: toolbox.clock(), policy: toolbox.policy)
            let saved = try await store.saveGoal(goal, standing: standing, today: today)
            editing = nil
            changes = GoalChanges()
            stop()
            (selectedID, comparison, wasStopped) = (saved.id, nil, false)
            await load()
        } catch { saveError = error.localizedDescription }
    }

    func delete(_ id: UUID) async {
        do {
            try await store.deleteGoal(id)
            if selectedID == id { stop(); (selectedID, comparison, wasStopped) = (nil, nil, false) }
            await load()
        } catch { loadError = error.localizedDescription }
    }
}
