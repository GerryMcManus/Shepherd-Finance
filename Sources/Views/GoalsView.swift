import Charts
import SwiftUI

struct GoalsView: View {
    @Bindable var session: GoalsSession
    @State private var showsTodaysMoney = false
    @State private var deleting: FinancialGoal?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Goals") {
                if !session.goals.isEmpty { Button("New goal", systemImage: "plus") { session.startNew() }.buttonStyle(ShepherdActionStyle()) }
            }
            if let error = session.loadError {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(ShepherdPalette.accent)
                    Button("Try again") { Task { await session.load() } }
                }
            }
            if !session.isLoaded {
                ProgressView("Reading your goals…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.goals.isEmpty, session.loadError == nil {
                LedgerPlaceholder(artwork: ShepherdArtwork.analyst, title: "Plan for something", detail: "Set a savings target or a retirement date, then see your odds of affording it.") {
                    Button("New goal", systemImage: "plus") { session.startNew() }.buttonStyle(ShepherdActionStyle())
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                            ForEach(session.goals) { card($0) }
                        }
                        if let goal = session.selected { detail(goal) }
                    }
                }
            }
        }
        .padding(26)
        .task { await session.load() }
        .sheet(item: $session.editing) { goal in
            GoalEditor(goal: goal, session: session).frame(minWidth: 520, idealWidth: 720, minHeight: 480, idealHeight: 680)
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { goal in
            Button("Delete goal", role: .destructive) { Task { await session.delete(goal.id) } }
        } message: { _ in Text("This removes the goal and its assumptions. Your accounts and transactions stay as they are.") }
    }

    // MARK: Cards

    private func card(_ goal: FinancialGoal) -> some View {
        let isSelected = goal.id == session.selectedID, standing = session.standings[goal.id]
        return Button { session.select(goal.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: goal.name).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(goal.dateLabel).font(.callout).foregroundStyle(ShepherdPalette.secondary)
                }
                if let standing {
                    Text(verbatim: ToolFormat.money(standing.amount, standing.currency)).font(.title2.weight(.semibold)).monospacedDigit()
                    if goal.kind == .savings, let target = goal.target {
                        let share = min(1, (standing.amount / target).number)
                        ProgressView(value: share).tint(ShepherdPalette.accent).accessibilityLabel("Progress").accessibilityValue("\(Int(share * 100)) percent")
                        Text(verbatim: "\(Int(share * 100))% of \(ToolFormat.modeled(target, standing.currency))\(goal.targetBasis == .todaysMoney ? " in today’s money" : "")")
                            .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                    } else { Text("Saved for retirement so far").font(.callout).foregroundStyle(ShepherdPalette.secondary) }
                    if let started = goal.startedWith, let day = goal.startedOn, !goal.accountIDs.isEmpty {
                        let change = standing.amount - started
                        Text(verbatim: change == 0 ? "No change since \(day.isoString)" : "\(change > 0 ? "Up" : "Down") \(ToolFormat.money(abs(change), standing.currency)) since \(day.isoString)")
                            .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                    }
                    if standing.isStale { Label("Balance may be out of date", systemImage: "clock").font(.callout).foregroundStyle(ShepherdPalette.accent) }
                } else {
                    Label("Needs attention", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(ShepherdPalette.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .shepherdPanel(padding: 16)
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(ShepherdPalette.accent, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Selected goal

    private func detail(_ goal: FinancialGoal) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(verbatim: goal.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button("Edit", systemImage: "pencil") { session.edit(goal) }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = goal }.labelStyle(.iconOnly).help("Delete this goal")
                }
                AffordView(session: session.afford, symbols: session.symbols(for: goal.accountIDs), edit: session.edit)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shepherdPanel()
            if goal.hasOwnAssumptions {
                VStack(alignment: .leading, spacing: 16) {
                    Text("With your own estimates").font(.headline).accessibilityAddTraits(.isHeader)
                    projection(goal)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .shepherdPanel()
            }
            if session.standings[goal.id] != nil, goal.hasOwnAssumptions {
                WhatIfView(goal: goal, today: session.today, current: session.changes, apply: session.tryChanges)
                    .id("\(goal.id)-\(goal.revision)-\(session.changes.isEmpty)")
            }
        }
    }

    /// The result from typed return, volatility and inflation.
    @ViewBuilder private func projection(_ goal: FinancialGoal) -> some View {
        if session.isRunning {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Running \(goal.trials.formatted()) trials for each scenario…")
                Button("Stop") { session.stop() }.keyboardShortcut(.cancelAction)
            }
            .frame(minHeight: 120)
        } else if session.wasStopped {
            HStack(spacing: 12) {
                Text("You stopped this projection.")
                Button("Run again") { session.run() }
            }
            .frame(minHeight: 120)
        } else if let error = session.runError {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
        } else if let result = session.comparison {
            GoalResultView(goal: goal, result: result, showsTodaysMoney: $showsTodaysMoney)
        }
    }
}

/// The outcome, the range over time and every scenario side by side.
struct GoalResultView: View {
    let goal: FinancialGoal
    let result: GoalComparison
    @Binding var showsTodaysMoney: Bool

    private var code: String { result.standing.currency }
    private var main: GoalComparison.Item { result[.changed] ?? result.items[0] }
    private func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), code) }

    var body: some View {
        let run = main.projection
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                if main.role == .changed { Text("With your change").font(.callout.weight(.semibold)).foregroundStyle(ShepherdPalette.accent) }
                Text(verbatim: "\(run.successPercent)% of trials succeed").font(.system(size: 26, weight: .semibold, design: .serif))
                Text(GoalComparison.definition(main.goal, run)).fixedSize(horizontal: false, vertical: true)
                Text("This is an estimate from your assumptions, not a promise.").foregroundStyle(ShepherdPalette.secondary)
            }
            .font(.callout)
            Picker("Show amounts in", selection: $showsTodaysMoney) {
                Text("Future money").tag(false)
                Text("Today’s money").tag(true)
            }
            .pickerStyle(.segmented).fixedSize()
            GoalBandChart(goal: main.goal, projection: run, code: code, real: showsTodaysMoney)
            scenarios
            details
        }
    }

    private var scenarios: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scenarios at \(result.saved.end.month.label())").font(.headline)
            ScrollView(.horizontal) {
                Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 9) {
                    GridRow {
                        Text("Scenario").gridColumnAlignment(.leading)
                        Text("Succeed"); Text("10th percentile"); Text("Middle"); Text("90th percentile"); Text("Steady return")
                    }
                    .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(result.items) { item in
                        let end = item.projection.end
                        GridRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).fontWeight(item.role == main.role ? .semibold : .regular)
                                Text(verbatim: "\(item.goal.annualReturn ?? 0)% return, \(item.goal.inflation ?? 0)% inflation").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                            }
                            Text(verbatim: "\(item.projection.successPercent)%")
                            Text(money(end.value(end.bands[0], real: showsTodaysMoney)))
                            Text(money(end.value(end.bands[2], real: showsTodaysMoney)))
                            Text(money(end.value(end.bands[4], real: showsTodaysMoney)))
                            Text(money(end.value(end.steady, real: showsTodaysMoney)))
                        }
                        .monospacedDigit()
                    }
                }
                .padding(.bottom, 6)
            }
            if let changed = result[.changed], changed.projection.end.month != result.saved.end.month {
                Text("Your change ends in \(changed.projection.end.month.label()), so its amounts are for that month.").font(.callout).foregroundStyle(ShepherdPalette.secondary)
            }
        }
    }

    private var details: some View {
        DisclosureGroup("Assumptions and what is left out") {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(notes, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    private var notes: [String] {
        var lines = FinancialToolRunner.notes(goal, result)
        if let changed = result[.changed] { lines.insert("Your change: \(FinancialToolRunner.assumptions(changed.goal, code))", at: 1) }
        let run = main.projection
        if run.samplingMargin >= 0.5 { lines.append("Another seed could move the success rate by about \(Int(run.samplingMargin.rounded(.up))) points.") }
        return lines
    }
}

/// The range of trials over time. One hue gets lighter toward the less likely ends.
struct GoalBandChart: View {
    let goal: FinancialGoal
    let projection: GoalProjection
    let code: String
    let real: Bool
    @State private var hovered: GoalProjection.Point?

    private func date(_ point: GoalProjection.Point) -> Date { point.month.lastDay.startOfDay(in: LedgerCalendar.gmt) }
    private func value(_ point: GoalProjection.Point, _ index: Int) -> Double { point.value(point.bands[index], real: real) }
    private func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), code) }
    private func target(_ point: GoalProjection.Point) -> Double? {
        goal.kind != .savings ? nil : goal.target.map { target in
            let amount = target.number
            return goal.targetBasis == .todaysMoney ? (real ? amount : amount * point.inflation) : (real ? amount / point.inflation : amount)
        }
    }
    private var hasRange: Bool { projection.plan.volatility > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            legend
            Text(verbatim: readout).font(.caption).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(hovered == nil ? ShepherdPalette.secondary : ShepherdPalette.ink).accessibilityHidden(true)
            Chart {
                ForEach(projection.points) { point in
                    if hasRange {
                        AreaMark(x: .value("Month", date(point)), yStart: .value("10th", value(point, 0)), yEnd: .value("90th", value(point, 4)), series: .value("Range", "wide"))
                            .foregroundStyle(ShepherdPalette.accent.opacity(0.14))
                        AreaMark(x: .value("Month", date(point)), yStart: .value("25th", value(point, 1)), yEnd: .value("75th", value(point, 3)), series: .value("Range", "narrow"))
                            .foregroundStyle(ShepherdPalette.accent.opacity(0.24))
                    }
                    if let target = target(point) {
                        LineMark(x: .value("Month", date(point)), y: .value("Target", target), series: .value("Line", "target"))
                            .foregroundStyle(ShepherdPalette.ink).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 4]))
                    }
                    LineMark(x: .value("Month", date(point)), y: .value("Middle", value(point, 2)), series: .value("Line", "middle"))
                        .foregroundStyle(ShepherdPalette.accent).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if goal.kind == .retirement, let start = projection.atRetirement, start.step > 0 {
                    RuleMark(x: .value("Retire", date(start))).foregroundStyle(ShepherdPalette.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, alignment: .leading, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { Text("Retire").font(.caption).foregroundStyle(ShepherdPalette.secondary) }
                }
                if let hovered {
                    RuleMark(x: .value("Month", date(hovered))).foregroundStyle(ShepherdPalette.secondary.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Month", date(hovered)), y: .value("Middle", value(hovered, 2))).foregroundStyle(ShepherdPalette.accent).symbolSize(70)
                }
            }
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel(format: projection.plan.months <= 36 ? .dateTime.month(.abbreviated).year() : .dateTime.year()).foregroundStyle(ShepherdPalette.secondary) } }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { mark in
                    AxisGridLine().foregroundStyle(ShepherdPalette.rule)
                    AxisValueLabel { if let amount = mark.as(Double.self) { Text(verbatim: ToolFormat.compact(amount, code)).foregroundStyle(ShepherdPalette.secondary) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let place) = phase, let frame = proxy.plotFrame, let day: Date = proxy.value(atX: place.x - geometry[frame].minX) else { hovered = nil; return }
                        hovered = projection.points.min { abs(date($0).timeIntervalSince(day)) < abs(date($1).timeIntervalSince(day)) }
                    }
                }
            }
            .frame(height: 260)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Projected balance. \(describe(projection.end))")
        }
    }

    private var readout: String { hovered.map(describe) ?? "Point at the chart to read a month." }

    private func describe(_ point: GoalProjection.Point) -> String {
        var parts = ["\(point.month.label()): middle \(money(value(point, 2)))"]
        if hasRange { parts += ["25th to 75th \(money(value(point, 1))) to \(money(value(point, 3)))", "10th to 90th \(money(value(point, 0))) to \(money(value(point, 4)))"] }
        if let target = target(point) { parts.append("target \(money(target))") }
        return parts.joined(separator: " · ")
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
            key("Middle result") { Capsule().fill(ShepherdPalette.accent).frame(width: 14, height: 2) }
            if hasRange {
                key("Half of trials") { RoundedRectangle(cornerRadius: 2).fill(ShepherdPalette.accent.opacity(0.38)).frame(width: 14, height: 10) }
                key("8 in 10 trials") { RoundedRectangle(cornerRadius: 2).fill(ShepherdPalette.accent.opacity(0.14)).frame(width: 14, height: 10) }
            }
            if goal.kind == .savings {
                key("Target") { HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(ShepherdPalette.ink).frame(width: 3, height: 1.5) } }.frame(width: 14) }
            }
        }
        .font(.caption).accessibilityHidden(true)
    }

    private func key(_ text: String, @ViewBuilder swatch: () -> some View) -> some View { HStack(spacing: 6) { swatch(); Text(text) } }
}

/// Tries different values beside the saved plan. Nothing here is saved.
struct WhatIfView: View {
    let goal: FinancialGoal
    let today: LedgerDay
    let current: GoalChanges
    let apply: (GoalChanges) -> Void
    @State private var draft: GoalChanges

    init(goal: FinancialGoal, today: LedgerDay, current: GoalChanges, apply: @escaping (GoalChanges) -> Void) {
        self.goal = goal; self.today = today; self.current = current; self.apply = apply
        _draft = State(initialValue: current)
    }

    var body: some View {
        let problems = goal.applying(draft).problems(today: today)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Try a change").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Leave a box empty to keep the saved value. Trying a change doesn’t save it.").font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 14) {
                DecimalField("Monthly contribution", value: $draft.monthlyContribution, unit: goal.currency, prompt: saved(goal.monthlyContribution))
                MonthField(goal.kind == .retirement ? "Retirement month" : "Target month", value: $draft.date, firstYear: today.year)
                if goal.kind == .retirement { DecimalField("Yearly spending", value: $draft.yearlySpending, unit: goal.currency, prompt: saved(goal.yearlySpending)) }
                else { DecimalField("Target amount", value: $draft.target, unit: goal.currency, prompt: saved(goal.target)) }
                DecimalField("Average return", value: $draft.annualReturn, unit: "%", prompt: saved(goal.annualReturn))
                DecimalField("Volatility", value: $draft.volatility, unit: "%", prompt: saved(goal.volatility))
                DecimalField("Inflation", value: $draft.inflation, unit: "%", prompt: saved(goal.inflation))
            }
            if !draft.isEmpty, !problems.isEmpty {
                Text(problems.joined(separator: " ")).font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("Compare") { apply(draft) }.buttonStyle(ShepherdActionStyle()).disabled(draft.isEmpty || draft == current || !problems.isEmpty)
                if !current.isEmpty { Button("Clear") { apply(GoalChanges()) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }

    private func saved(_ value: Decimal?) -> String { value.map { "\($0)" } ?? "" }
}
