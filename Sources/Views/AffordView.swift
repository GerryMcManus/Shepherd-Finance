import SwiftUI

/// Runs “can I afford this?” or “will it last?” for the selected goal, away from the main thread. Nothing here is saved.
@MainActor @Observable
final class AffordSession {
    private let toolbox: FinancialToolbox

    private(set) var goal: FinancialGoal?
    var request = AffordRequest()
    private(set) var result: Affordability?
    private(set) var error: GrowthError?
    private(set) var isRunning = false
    private(set) var wasStopped = false
    private var work: Task<Affordability, Error>?
    private var runID = UUID()

    init(toolbox: FinancialToolbox) { self.toolbox = toolbox }

    var today: LedgerDay { LedgerDay(from: toolbox.clock(), in: toolbox.policy.calendar) }
    var isOutdated: Bool { result.map { $0.request != request } ?? false }
    /// True when the boxes differ from the saved goal, so the change can be offered to it.
    var differsFromGoal: Bool { goal.map { AffordRequest($0) != request } ?? false }
    /// The goal with the tried amounts, for its form. Only Save there keeps them.
    var changedGoal: FinancialGoal? {
        guard var next = goal else { return nil }
        (next.monthlyContribution, next.newMoney) = (request.monthly, request.newMoney)
        if let retirement = request.retirement { (next.date, next.yearlySpending) = (request.date, retirement.spending) }
        return next
    }

    func show(_ next: FinancialGoal?) {
        guard let next else { stop(); (goal, result, error, wasStopped) = (nil, nil, nil, false); return }
        if next != goal { (goal, request, result) = (next, AffordRequest(next), nil) }
        run()
    }

    func run() {
        stop()
        (error, wasStopped) = (nil, false)
        let id = UUID(), request = request, toolbox = toolbox
        runID = id
        isRunning = true
        let task = Task.detached(priority: .userInitiated) {
            let read = try await toolbox.load()
            try Task.checkCancellation()
            return try Affordability.run(request, snapshot: read.snapshot, now: toolbox.clock(), policy: toolbox.policy)
        }
        work = task
        Task { [weak self] in
            let outcome = await task.result
            // A newer run, or Stop, has already replaced this one.
            guard let self, self.runID == id else { return }
            self.isRunning = false
            self.work = nil
            switch outcome {
            case .success(let value): self.result = value
            case .failure(is CancellationError): self.wasStopped = true
            case .failure(let problem): (self.result, self.error) = (nil, problem as? GrowthError ?? GrowthError(problem.localizedDescription))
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
}

/// How often current investments plus new money reach a goal, and what would change that.
struct AffordView: View {
    @Bindable var session: AffordSession
    let symbols: [String]
    let edit: (FinancialGoal) -> Void

    var body: some View {
        let problems = session.request.problems(today: session.today.yearMonth)
        VStack(alignment: .leading, spacing: 16) {
            Text(session.request.retirement == nil ? "Can you afford it?" : "Will your money last?").font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 14) {
                DecimalField("Put in each month", value: $session.request.monthly, unit: "USD")
                NewMoneyPicker(choice: $session.request.newMoney, symbols: symbols)
                if session.request.retirement != nil {
                    MonthField("Retire at the start of", value: $session.request.date, firstYear: session.today.year)
                    DecimalField("Yearly spending, today’s money", value: Binding(get: { session.request.retirement?.spending }, set: { session.request.retirement?.spending = $0 }), unit: "USD")
                }
            }
            .id("\(session.goal?.id.uuidString ?? "")-\(session.goal?.revision ?? 0)")
            HStack(spacing: 12) {
                Button("Update") { session.run() }.buttonStyle(ShepherdActionStyle()).disabled(session.isRunning || !problems.isEmpty || session.result != nil && !session.isOutdated)
                if session.isRunning {
                    ProgressView().controlSize(.small)
                    Text("Running \(session.request.trials.formatted()) trials…")
                    Button("Stop") { session.stop() }.keyboardShortcut(.cancelAction)
                } else if session.differsFromGoal, problems.isEmpty, let changed = session.changedGoal {
                    Button("Change the goal…") { edit(changed) }.help("Opens the goal with these amounts. Nothing is saved until you choose Save.")
                }
            }
            if !problems.isEmpty { note(problems.joined(separator: " ")) }
            if let error = session.error {
                Label(error.errorDescription ?? "", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            } else if session.wasStopped { note("You stopped this calculation.") }
            if let result = session.result { AffordResultView(result: result, isOutdated: session.isOutdated) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View { Text(verbatim: text).font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true) }
}

struct AffordResultView: View {
    let result: Affordability
    var isOutdated = false

    private var code: String { result.estimate.currency }
    private func odds(_ count: Int, _ low: Double, _ high: Double) -> (String, String) {
        let trials = result.chosen.trials, range = GrowthRun.range(count, of: trials, low: low, high: high)
        return ("\(GrowthRun.percent(count, of: trials))%", "\(range.low)%–\(range.high)%")
    }

    var body: some View {
        let run = result.chosen
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                if isOutdated { Label("You changed the amounts. Choose Update to see the new result.", systemImage: "arrow.clockwise").foregroundStyle(ShepherdPalette.accent) }
                Text(verbatim: "\(run.lowPercent)% to \(run.highPercent)% odds").font(.system(size: 26, weight: .semibold, design: .serif))
                Text(verbatim: "\(run.oddsPercent)% of trials \(result.event). The range shows how much a short record could move that.")
                Text(verbatim: "Starts from \(result.plan)")
                Text(verbatim: result.coverage)
                Text(verbatim: GrowthComparison.notice).foregroundStyle(ShepherdPalette.secondary)
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            GrowthChart(points: run.points, asOf: result.estimate.asOf, code: code, target: run.retirement == nil ? result.target : nil, retires: run.retirement == nil ? nil : result.request.date)
            section("How it could turn out") {
                if let retirement = run.retirement {
                    ResultTable(headings: ["Through \(result.request.retirement?.planThrough?.label() ?? "")", result.isRetired ? "Now" : "At retirement", "Money lasts", "Left at the end"],
                                rows: Affordability.outcomes.indices.map { [Affordability.outcomes[$0], result.money(retirement.atStart[$0]), result.lasts($0), result.money(run.end.bands[$0])] }, details: Affordability.outcomeNotes)
                    note(Affordability.rankNote)
                } else {
                ResultTable(headings: ["By \(result.request.date?.label() ?? "")", "You would have", "Against the cost"],
                            rows: Affordability.outcomes.indices.map { [Affordability.outcomes[$0], result.money(run.end.bands[$0]), result.gap(run.end.bands[$0])] }, details: Affordability.outcomeNotes)
                note("\(run.lossPercent)% of trials end with less than was put in.")
                }
            }
            if !run.needed.isEmpty { section("What would it take?") {
                ResultTable(headings: [run.retirement == nil ? "To reach it in" : "To last in", run.retirement == nil ? "Put in each month" : "Put in each month until then"],
                            rows: run.needed.map { ["\($0.percent)% of trials", ToolFormat.modeled(FinancialToolRunner.roundedUp($0.monthly), code)] }, details: nil)
                note("With no new money, \(GrowthRun.percent(result.withoutNewMoney, of: run.trials))% of trials \(run.retirement == nil ? "reach it" : "last").")
            } }
            if let retirement = run.retirement {
                section("What could you spend?") {
                    ResultTable(headings: ["To last in", "Spend each year"], rows: retirement.spending.map { ["\($0.percent)% of trials", ToolFormat.modeled(result.spendable($0.yearly), code)] }, details: nil)
                    note("In today’s money\((result.request.retirement?.income ?? 0) > 0 ? ", including your other income" : ""), with \(result.isRetired ? "what you have now" : "the monthly amount above").")
                }
            }
            if !run.waits.isEmpty {
                section(run.retirement == nil ? "If you wait" : "If you retire later") {
                    ResultTable(headings: run.retirement == nil ? ["By the end of", "Odds", "Range", "Middle"] : ["Retire in", "Odds", "Range", "Left at the end"], rows: run.waits.map { wait in
                        let found = odds(wait.successes, wait.low, wait.high)
                        return [wait.month.label(), found.0, found.1, result.money(wait.middle)]
                    }, details: run.waits.map { "\(ToolFormat.count(Decimal($0.years), "year")) later" })
                }
            }
            if !result.isRetired { section("Where the new money goes") {
                ResultTable(headings: ["Invested in", "Odds", "Range"] + (run.retirement == nil ? ["Poor outcome", "Middle"] : ["At retirement", "Left at the end"]), rows: result.options.compactMap { option in
                    option.result.map { found in
                        let shown = odds(found.successes, found.low, found.high)
                        return [option.choice.name, shown.0, shown.1, result.money(found.retirement?.atStart[2] ?? found.end.bands[0]), result.money(found.end.bands[2])]
                    }
                }, details: nil)
                ForEach(result.options.filter { $0.result == nil }) { note("\($0.choice.name): \($0.problem ?? "Unavailable.")") }
                note((run.retirement == nil ? "" : "Amounts are the middle result. ") + Affordability.comparisonNote)
            } }
            DisclosureGroup("Assumptions and what is left out") {
                VStack(alignment: .leading, spacing: 7) { ForEach(result.notes, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) } }
                    .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { Text(title).font(.headline).accessibilityAddTraits(.isHeader); content() }
    }
    private func note(_ text: String) -> some View { Text(verbatim: text).font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true) }
}
