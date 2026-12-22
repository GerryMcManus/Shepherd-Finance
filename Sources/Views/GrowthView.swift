import Charts
import SwiftUI
import UniformTypeIdentifiers

/// How often past markets would have grown these holdings by an amount the user picks.
struct GrowthView: View {
    @Bindable var session: GrowthSession
    let accountIDs: Set<UUID>?
    @State private var picksFile = false
    @State private var confirmsRemoval = false

    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 16, alignment: .topLeading)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                form
                if session.isLoaded { historyPanel }
                outcome
            }
        }
        .task { session.use(accountIDs: accountIDs); await session.load() }
        .onChange(of: accountIDs) { _, next in session.use(accountIDs: next) }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { if case .success(let url) = $0 { session.open(url) } }
        .confirmationDialog("Remove the stock history?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { Task { await session.removeHistory() } }
        } message: { Text("Your holdings and goals stay as they are. You can import the file again.") }
    }

    // MARK: Inputs

    private var form: some View {
        let problems = session.request.problems(today: session.today.yearMonth)
        return VStack(alignment: .leading, spacing: 14) {
            title("What do you want to check?")
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                picker("Check") {
                    Picker("Check", selection: $session.request.kind) {
                        Text("Growing by an amount").tag(GrowthRequest.Kind.growth)
                        Text("Reaching a total").tag(GrowthRequest.Kind.balance)
                    }
                }
                DecimalField(session.request.kind == .growth ? "Grow by" : "Target value", value: $session.request.amount, unit: "USD")
                MonthField("By the end of", value: $session.request.date, firstYear: session.today.year)
                DecimalField("Monthly contribution", value: $session.request.monthly, unit: "USD", prompt: "0 for none")
                DecimalField("Odds you want", value: $session.request.chosenOdds, unit: "%")
                picker("Amounts in") {
                    Picker("Amounts in", selection: $session.request.todaysMoney) {
                        Text("Future money").tag(false)
                        Text("Today’s money").tag(true)
                    }
                }
            }
            note("Contributions are shown separately and never count as growth.")
            DisclosureGroup("Use my own estimates") {
                VStack(alignment: .leading, spacing: 12) {
                    note("Leave a box empty to use the estimate from market history. Averages here are simple averages. For stocks, that is usually 1 to 2 points above the compounded return often quoted.")
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        DecimalField("Average stock return", value: $session.request.overrides.stockReturn, unit: "%", prompt: average(.stocks))
                        DecimalField("Stock volatility", value: $session.request.overrides.stockVolatility, unit: "%", prompt: volatility(.stocks))
                        DecimalField("Average bond return", value: $session.request.overrides.bondReturn, unit: "%", prompt: average(.bonds))
                        DecimalField("Bond volatility", value: $session.request.overrides.bondVolatility, unit: "%", prompt: volatility(.bonds))
                        DecimalField("Average cash return", value: $session.request.overrides.cashReturn, unit: "%", prompt: average(.cash))
                        DecimalField("Inflation", value: $session.request.overrides.inflation, unit: "%", prompt: session.result.map { GrowthEstimate.percent($0.estimate.inflationAverage) } ?? "")
                    }
                }
                .padding(.top, 10)
            }
            if !problems.isEmpty, session.request.amount != nil || session.request.date != nil { note(problems.joined(separator: " ")) }
            HStack(spacing: 12) {
                Button("Calculate") { session.run() }.buttonStyle(ShepherdActionStyle()).disabled(session.isRunning || !problems.isEmpty)
                if session.isRunning {
                    ProgressView().controlSize(.small)
                    Text("Running \(session.request.trials.formatted()) trials for each mix…")
                    Button("Stop") { session.stop() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }

    private func estimate(_ kind: LongClass) -> GrowthEstimate.Class? { session.result?.estimate.classes.first { $0.kind == kind } }
    private func average(_ kind: LongClass) -> String { estimate(kind).map { GrowthEstimate.percent($0.average) } ?? "" }
    private func volatility(_ kind: LongClass) -> String { estimate(kind).map { GrowthEstimate.percent($0.volatility) } ?? "" }

    // MARK: Stock history

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                title("Long-run stock history")
                Spacer(minLength: 8)
                if session.history != nil { Button("Remove", role: .destructive) { confirmsRemoval = true } }
                Button(session.history == nil ? "Import file…" : "Replace…") { picksFile = true }
            }
            if let preview = session.preview {
                Text(verbatim: "Read \(preview.name). Check these before saving.").font(.callout.weight(.semibold))
                note(facts(preview))
                HStack(spacing: 10) {
                    Button("Save history") { Task { await session.savePreview() } }.buttonStyle(ShepherdActionStyle())
                    Button("Cancel", role: .cancel) { session.cancelPreview() }
                }
            } else if let history = session.history {
                Text(verbatim: history.name).font(.callout.weight(.semibold))
                note(facts(history))
                backtest
            } else {
                note("Missing: stock returns going back decades. Bond, cash and inflation history ship with Shepherd, but no suitable stock source allows it to be included.")
                note("Import the monthly “Fama/French 3 Factors” CSV from the Kenneth French Data Library, unzipped, or any CSV with the columns month,return_percent or month,total_return_index. Dividends must be included. Shepherd doesn’t download anything. Without a file, you can type an average stock return instead.")
            }
            if let error = session.fileError { warning(error) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }

    private func facts(_ history: StockHistory) -> String {
        let worst = history.worstMonth.map { ", worst month \(GrowthEstimate.percent($0.value)) in \($0.month.label())" } ?? ""
        return "\(history.returns.count.formatted()) months, \(history.first.label()) to \(history.last.label()). Average \(GrowthEstimate.percent(history.averageYear)) a year, or \(GrowthEstimate.percent(history.compoundYear)) compounded\(worst)."
    }

    private var backtest: some View {
        DisclosureGroup("Check the method against the past") {
            VStack(alignment: .leading, spacing: 8) {
                note("Pretends to stand at each past year, uses only earlier months, then checks what happened next. About 80% of results should land inside the range.")
                if session.isChecking {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking…"); Button("Stop") { session.stopChecking() } }
                } else if let checks = session.checks {
                    if checks.isEmpty { note("This history is too short to check.") }
                    ForEach(checks, id: \.years) { check in
                        Text(verbatim: "\(check.years) years: \(check.inside) of \(check.tests) inside (\(GrowthRun.percent(check.insideShare))%), \(check.below) below, \(check.above) above.").monospacedDigit()
                        if !check.misses.isEmpty { note("Did worse than the range from \(ToolFormat.list(check.misses.map { $0.label() }, limit: 5)).") }
                    }
                    note("Starts are a year apart, so most periods overlap and the count overstates how much this proves.")
                } else { Button("Run check") { Task { await session.check() } } }
            }
            .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    // MARK: Result

    @ViewBuilder private var outcome: some View {
        if let error = session.error {
            VStack(alignment: .leading, spacing: 10) { warning(error.errorDescription ?? "") }.frame(maxWidth: .infinity, alignment: .leading).shepherdPanel()
        } else if session.wasStopped {
            Text("You stopped this calculation.").frame(maxWidth: .infinity, alignment: .leading).shepherdPanel()
        } else if let result = session.result {
            GrowthResultView(result: result, isOutdated: session.isOutdated)
        }
    }

    // MARK: Pieces

    private func title(_ text: String) -> some View { Text(text).font(.headline).accessibilityAddTraits(.isHeader) }
    private func note(_ text: String) -> some View { Text(verbatim: text).font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true) }
    private func warning(_ text: String) -> some View { Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true) }
    private func picker(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(name).font(.callout); content().labelsHidden() }
    }
}

struct GrowthResultView: View {
    let result: GrowthComparison
    var isOutdated = false

    private func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), result.estimate.currency) }

    var body: some View {
        let run = result.current
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                if isOutdated { Label("You changed the inputs. Calculate again to update this.", systemImage: "arrow.clockwise").font(.callout).foregroundStyle(ShepherdPalette.accent) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "\(run.lowPercent)% to \(run.highPercent)% odds").font(.system(size: 26, weight: .semibold, design: .serif))
                    Text(verbatim: "\(run.oddsPercent)% of trials \(result.event). The range shows how much a short record could move that.")
                    Text(verbatim: result.contributionNote)
                    Text(verbatim: result.coverage)
                    Text(verbatim: GrowthComparison.notice).foregroundStyle(ShepherdPalette.secondary)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let second = result.secondMethod, second.disagrees {
                    Label(result.methodNote, systemImage: "arrow.triangle.branch").font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
                } else { Text(verbatim: result.methodNote).font(.callout).foregroundStyle(ShepherdPalette.secondary) }
                GrowthChart(points: result.current.points, asOf: result.estimate.asOf, code: result.estimate.currency)
            }
            .panel()
            mixes.panel()
            stresses.panel()
            sources.panel()
        }
    }

    private var mixes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Other mixes in the same markets").font(.headline).accessibilityAddTraits(.isHeader)
            table(["Mix", "Odds", "Range", "Poor outcome", "Typical worst fall", "Below put in"], result.mixes.compactMap { mix in
                mix.run.map { run in [mix.name, "\(run.oddsPercent)%", "\(run.lowPercent)%–\(run.highPercent)%", money(run.end.bands[0]), "\(GrowthRun.percent(run.typicalFall))%", "\(run.lossPercent)%"] }
            }, details: result.mixes.filter { $0.run != nil }.map(\.summary))
            ForEach(result.mixes.filter { $0.run == nil }) { note("\($0.name): \($0.problem ?? "Unavailable.")") }
            Text(verbatim: result.choice).font(.callout).fixedSize(horizontal: false, vertical: true)
            note("A poor outcome is the 10th percentile. One in ten trials with your current mix falls by \(GrowthRun.percent(result.current.badFall))% or more along the way.")
        }
    }

    private var stresses: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stress tests").font(.headline).accessibilityAddTraits(.isHeader)
            note("Damage estimates for today’s holdings, without contributions. They say nothing about how likely such a period is.")
            table(["Period", "Deepest fall", "Lost at the low", "Change by the end", "After inflation"], result.stresses.map {
                [$0.name, "\(GrowthRun.percent($0.fall))%", money($0.lost), "\(GrowthRun.percent($0.change))%", "\(GrowthRun.percent($0.realChange))%"]
            }, details: result.stresses.map { "\($0.months), \($0.stockSource)" })
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where the estimates come from").font(.headline).accessibilityAddTraits(.isHeader)
            table(["Market", "Average return", "Volatility"], result.estimate.classes.map { [$0.kind.label, GrowthEstimate.percent($0.average), GrowthEstimate.percent($0.volatility)] },
                  details: result.estimate.classes.map { ($0.isOverridden ? "Your figure. " : "") + $0.source })
            DisclosureGroup("Each holding") {
                VStack(alignment: .leading, spacing: 8) {
                    table(["Holding", "Own average", "Class, same months", "Average used", "Weight on its own"], result.estimate.positions.filter { $0.status == .used }.map { row in
                        [row.symbol, row.ownAverage.map(GrowthEstimate.percent) ?? "—", row.classAverage.map(GrowthEstimate.percent) ?? "—", GrowthEstimate.percent(row.usedAverage), row.ownAverage == nil ? "—" : "\(GrowthRun.percent(row.trust))%"]
                    }, details: result.estimate.positions.filter { $0.status == .used }.map { row in
                        row.asset == .cash ? "Cash, Treasury bill rates" : "\(row.asset.rawValue), \(row.months) months to \(row.last?.label() ?? "")"
                    })
                    ForEach(result.estimate.positions.filter { $0.status != .used }) { row in
                        if case .leftOut(let why) = row.status { note("\(row.symbol) is left out. \(why)") }
                    }
                }
                .padding(.top, 8)
            }
            DisclosureGroup("Assumptions and what is left out") {
                VStack(alignment: .leading, spacing: 7) { ForEach(result.notes, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) } }
                    .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }

    private func table(_ headings: [String], _ rows: [[String]], details: [String]) -> some View { ResultTable(headings: headings, rows: rows, details: details) }

    private func note(_ text: String) -> some View { Text(verbatim: text).font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true) }
}

private extension View {
    func panel() -> some View { frame(maxWidth: .infinity, alignment: .leading).shepherdPanel() }
}

/// Results in rows. Narrow windows get two-line headings and details, so no column is cut off.
struct ResultTable: View {
    let headings: [String]
    let rows: [[String]]
    /// A smaller line under each row’s name.
    let details: [String]?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(isNarrow: false)
            grid(isNarrow: true)
            ScrollView(.horizontal) { grid(isNarrow: true) }
        }
    }

    private func grid(isNarrow: Bool) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: isNarrow ? 12 : 22, verticalSpacing: 9) {
            GridRow(alignment: .bottom) {
                ForEach(headings.indices, id: \.self) {
                    Text(verbatim: isNarrow ? Self.twoLines(headings[$0]) : headings[$0]).multilineTextAlignment($0 == 0 ? .leading : .trailing).gridColumnAlignment($0 == 0 ? .leading : .trailing)
                        .accessibilityLabel(headings[$0])
                }
            }
            .font(.callout).foregroundStyle(ShepherdPalette.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: rows[index][0])
                        if let details {
                            Text(verbatim: isNarrow ? details[index].replacingOccurrences(of: ", ", with: ",\n") : details[index]).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                                .accessibilityLabel(details[index])
                        }
                    }
                    ForEach(1..<rows[index].count, id: \.self) { Text(verbatim: rows[index][$0]) }
                }
                .monospacedDigit()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.bottom, 6)
    }

    private static func twoLines(_ heading: String) -> String {
        guard let space = heading.firstIndex(of: " ") else { return heading }
        return heading[..<space] + "\n" + heading[heading.index(after: space)...]
    }
}

/// The range of trials beside the money put in, so contributions never look like growth.
struct GrowthChart: View {
    let points: [GrowthRun.Point]
    let asOf: LedgerYearMonth
    let code: String
    /// A cost to compare with, in the same money as the points.
    var target: Double?
    /// When withdrawals start. Nothing is put in after that.
    var retires: LedgerYearMonth?
    @State private var hovered: GrowthRun.Point?
    private func isAdding(_ point: GrowthRun.Point) -> Bool { retires.map { asOf.addingMonths(point.step) < $0 } ?? true }

    private func date(_ point: GrowthRun.Point) -> Date { asOf.addingMonths(point.step).lastDay.startOfDay(in: LedgerCalendar.gmt) }
    private func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), code) }
    private func describe(_ point: GrowthRun.Point) -> String {
        "\(asOf.addingMonths(point.step).label()): middle \(money(point.bands[2])) · 10th to 90th \(money(point.bands[0])) to \(money(point.bands[4]))\(isAdding(point) ? " · put in \(money(point.putIn))" : "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                key("Middle result") { Capsule().fill(ShepherdPalette.accent).frame(width: 14, height: 2) }
                key("8 in 10 trials") { RoundedRectangle(cornerRadius: 2).fill(ShepherdPalette.accent.opacity(0.2)).frame(width: 14, height: 10) }
                if target != nil { key("Cost") { Rectangle().fill(ShepherdPalette.secondary).frame(width: 14, height: 1.5) } }
                if points.count(where: isAdding) > 1 { key("Put in") { HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(ShepherdPalette.ink).frame(width: 3, height: 1.5) } }.frame(width: 14) } }
            }
            .font(.caption).accessibilityHidden(true)
            Text(verbatim: hovered.map(describe) ?? "Point at the chart to read a month.").font(.caption).monospacedDigit()
                .foregroundStyle(hovered == nil ? ShepherdPalette.secondary : ShepherdPalette.ink).accessibilityHidden(true)
            Chart {
                ForEach(points) { point in
                    AreaMark(x: .value("Month", date(point)), yStart: .value("10th", point.bands[0]), yEnd: .value("90th", point.bands[4])).foregroundStyle(ShepherdPalette.accent.opacity(0.2))
                    if isAdding(point) { LineMark(x: .value("Month", date(point)), y: .value("Put in", point.putIn), series: .value("Line", "in")).foregroundStyle(ShepherdPalette.ink).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 4])) }
                    LineMark(x: .value("Month", date(point)), y: .value("Middle", point.bands[2]), series: .value("Line", "middle")).foregroundStyle(ShepherdPalette.accent).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                if let target { RuleMark(y: .value("Cost", target)).foregroundStyle(ShepherdPalette.secondary).lineStyle(StrokeStyle(lineWidth: 1.5)) }
                if let retires, retires > asOf {
                    RuleMark(x: .value("Retire", retires.firstDay.startOfDay(in: LedgerCalendar.gmt))).foregroundStyle(ShepherdPalette.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, alignment: .leading, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { Text("Retire").font(.caption).foregroundStyle(ShepherdPalette.secondary) }
                }
                if let hovered { RuleMark(x: .value("Month", date(hovered))).foregroundStyle(ShepherdPalette.secondary.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1)) }
            }
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel(format: points.last!.step <= 36 ? .dateTime.month(.abbreviated).year() : .dateTime.year()).foregroundStyle(ShepherdPalette.secondary) } }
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
                        hovered = points.min { abs(date($0).timeIntervalSince(day)) < abs(date($1).timeIntervalSince(day)) }
                    }
                }
            }
            .frame(height: 240)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Projected value. \(describe(points[points.count - 1]))")
        }
    }

    private func key(_ text: String, @ViewBuilder swatch: () -> some View) -> some View { HStack(spacing: 6) { swatch(); Text(text) } }
}
