import SwiftUI

/// A small bar list built only from figures Shepherd calculated. Nil when bars would mislead.
struct AnswerChart: Equatable {
    struct Bar: Equatable {
        var label: String
        var value: Decimal
        var display: String
        /// Drawn in gray: the earlier period, or money owed.
        var isMuted = false
    }

    static let limit = 6

    var title: String
    var bars: [Bar]
    var hidden = 0

    init?(turn: ConversationTurn) {
        // An investigation leads with its comparison.
        guard turn.status == .completed, turn.evidence.count == 1 || turn.investigation != nil, let evidence = turn.evidence.first else { return nil }
        // An income or savings question carries spending categories too, but they don't answer it.
        if evidence.tool == .spending, let request = turn.scope?.lastTool, request.measure != .spending { return nil }
        self.init(evidence: evidence, byMonth: turn.scope?.lastTool?.grouping == .month)
    }

    /// Months as a line, when the question asked for one and the figures allow it.
    static func line(for turn: ConversationTurn) -> ChartData? {
        guard ChartPhrase.parse(turn.question)?.kind == .line, turn.status == .completed, turn.evidence.count == 1, let evidence = turn.evidence.first,
              evidence.dataProblem == nil, let table = ReportBuilder.months(evidence) else { return nil }
        return try? ChartData(ChartSpec(kind: .line, table: table.id, x: "month", y: ["net"]), tables: [table])
    }

    init?(evidence: ToolEvidence, byMonth: Bool = false) {
        var figures = evidence.figures.filter(\.isDetail)
        switch evidence.tool {
        case .spending where byMonth, .typical:
            // Months read in order, and there can be twelve of them.
            title = "By month"
            guard figures.count <= 13 else { return nil }
        case .spending:
            title = "Where it went"
            figures.sort { $0.value > $1.value }
        case .balances:
            title = "Recorded balances"
            figures.sort { $0.value > $1.value }
        case .portfolio:
            title = "Largest holdings, at saved prices"
        case .runway:
            title = "Essential spending by month"
        case .compareSpending:
            title = "Compared"
            figures = Array(evidence.figures.filter { !$0.isDetail && !$0.isChange }.prefix(2))
        case .goals:
            title = "Saved so far"
            figures = figures.filter { $0.label.hasSuffix(", so far") }.map { var copy = $0; copy.label = String($0.label.dropLast(8)); return copy }
        case .overview, .transactions, .oneOffs, .scenario, .growth, .afford:
            return nil
        }
        // Bars need one shared currency and a zero baseline.
        guard figures.count > 1, let unit = figures.first?.unit, case .money = unit,
              figures.allSatisfy({ $0.unit == unit && $0.value >= 0 }),
              figures.contains(where: { $0.value > 0 }) else { return nil }
        let isComparison = evidence.tool == .compareSpending
        let shown = byMonth || evidence.tool == .typical ? figures.count : Self.limit
        bars = figures.prefix(shown).enumerated().map { index, figure in
            Bar(label: figure.label, value: figure.value, display: figure.display,
                isMuted: isComparison ? index == 1 : figure.label.hasSuffix("(owed)"))
        }
        hidden = figures.count - bars.count
    }
}

struct AnswerChartView: View {
    let chart: AnswerChart

    var body: some View {
        let largest = chart.bars.map(\.value).max() ?? 1
        VStack(alignment: .leading, spacing: 11) {
            Text(chart.title).font(.subheadline.weight(.semibold))
            ForEach(chart.bars.indices, id: \.self) { index in
                let bar = chart.bars[index]
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: bar.label).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(verbatim: bar.display).monospacedDigit()
                    }
                    .font(.callout)
                    GeometryReader { proxy in
                        let share = NSDecimalNumber(decimal: bar.value / largest).doubleValue
                        UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                            .fill(bar.isMuted ? ShepherdPalette.secondary : ShepherdPalette.accent)
                            .frame(width: bar.value > 0 ? max(2, proxy.size.width * share) : 0)
                    }
                    .frame(height: 8)
                }
                .accessibilityElement(children: .combine)
            }
            if chart.hidden > 0 {
                Text("\(chart.hidden) more under Calculated by Shepherd.")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
        }
        .shepherdPanel(padding: 16)
    }
}
