import Charts
import SwiftUI

/// Draws a chart that already passed its checks. Point at it to read values, click to see what is behind them.
struct ReportChartView: View {
    let data: ChartData
    /// The label being explored. Nil on paper.
    var selection: Binding<String?>?
    /// False when the values were recorded directly, such as balances.
    var hasTransactions = true
    @State private var hovered: String?

    /// A fixed order checked for color blindness. The gray is for “others”.
    private static let hues: [(Int, Int)] = [(0x257DE0, 0x338CED), (0xF47230, 0xE76624), (0x00B894, 0x00A888), (0xF2A600, 0xD28E05), (0xEE7FAC, 0xE24D8B), (0x008A17, 0x0AAC23)]

    private var colors: [Color] {
        if data.series.count == 1 { return [ShepherdPalette.accent] }
        // The earlier period of a comparison steps back.
        if data.kind == .bar, data.series.count == 2 { return [ShepherdPalette.accent, ShepherdPalette.secondary] }
        return data.series.enumerated().map { index, name in
            name.hasSuffix(" others") && index == data.series.count - 1 ? ShepherdPalette.secondary : ShepherdPalette.adaptive(Self.hues[index % 6].0, Self.hues[index % 6].1)
        }
    }

    private var isHorizontal: Bool { !data.isDated }
    private var isGrouped: Bool { data.kind == .bar && data.series.count > 1 }
    private var height: CGFloat { isHorizontal ? CGFloat(data.labels.count) * (isGrouped ? 44 : 28) + 34 : 220 }
    private var labelsValues: Bool { data.series.count == 1 && (isHorizontal || data.kind == .bar && data.axis.count <= 7) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(data.title).font(.subheadline.weight(.semibold))
            if data.series.count > 1 { legend }
            if selection != nil { readout }
            chart.frame(height: height)
            ForEach(data.footnotes, id: \.self) { Text($0).font(.caption).foregroundStyle(ShepherdPalette.secondary) }
        }
        .foregroundStyle(ShepherdPalette.ink)
    }

    private var legend: some View {
        // Wraps instead of cutting names off.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 220), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(data.series.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(colors[index]).frame(width: 10, height: 10)
                    Text(verbatim: data.series[index]).lineLimit(1)
                }
            }
        }
        .font(.caption)
        .accessibilityHidden(true)
    }

    /// Keeps its height, so the chart doesn't move while someone points at it.
    private var readout: some View {
        let label = hovered ?? selection?.wrappedValue
        let points = label.map { label in data.points.filter { $0.x == label } } ?? []
        return Text(verbatim: points.isEmpty ? "Point at the chart to read a value.\(hasTransactions ? " Click to see the transactions behind it." : "")"
             : "\(label ?? ""): " + points.map { data.series.count > 1 ? "\($0.series) \($0.display)" : $0.display }.joined(separator: " · "))
            .font(.caption).monospacedDigit().lineLimit(1).truncationMode(.tail)
            .foregroundStyle(points.isEmpty ? ShepherdPalette.secondary : ShepherdPalette.ink)
            .accessibilityHidden(true)
    }

    private func number(_ point: ChartData.Point) -> Double { NSDecimalNumber(decimal: point.value).doubleValue }

    private func opacity(_ point: ChartData.Point) -> Double {
        guard let active = hovered ?? selection?.wrappedValue else { return 1 }
        return active == point.x ? 1 : 0.45
    }

    private var chart: some View {
        Chart(data.points) { point in
            mark(point)
        }
        .chartForegroundStyleScale(domain: data.series, range: colors)
        .chartLegend(.hidden)
        .modifier(AxisStyle(data: data, isHorizontal: isHorizontal))
        .chartOverlay { proxy in
            if let selection {
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let place) = phase { hovered = label(at: place, proxy, geometry) } else { hovered = nil }
                        }
                        .onTapGesture { place in
                            guard hasTransactions else { return }
                            let label = label(at: place, proxy, geometry)
                            selection.wrappedValue = selection.wrappedValue == label ? nil : label
                        }
                }
            }
        }
        .chartOverlay { proxy in
            if isHorizontal { names(proxy) }
        }
        .padding(.leading, isHorizontal ? nameWidth + 8 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(data.summary)
        .accessibilityHint(selection == nil ? "" : "Every value is in the table below.")
    }

    /// Wide enough for the longest name, up to a limit where names are cut off.
    private var nameWidth: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        return min(170, (data.labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0).rounded(.up) + 2)
    }

    private func names(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            if let frame = proxy.plotFrame {
                let plot = geometry[frame]
                ForEach(data.labels, id: \.self) { name in
                    if let band = proxy.positionRange(forY: name) {
                        Text(verbatim: name).font(.caption).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(ShepherdPalette.ink)
                            .frame(width: nameWidth, alignment: .leading)
                            .position(x: plot.minX - 8 - nameWidth / 2, y: plot.minY + (band.lowerBound + band.upperBound) / 2)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ChartContentBuilder private func mark(_ point: ChartData.Point) -> some ChartContent {
        if data.kind == .line {
            LineMark(x: .value("When", point.x), y: .value("Amount", number(point)), series: .value("Line", "\(point.series) \(point.segment)"))
                .foregroundStyle(by: .value("Series", point.series))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            PointMark(x: .value("When", point.x), y: .value("Amount", number(point)))
                .foregroundStyle(by: .value("Series", point.series))
                .symbolSize(60)
                .opacity(opacity(point))
        } else if isHorizontal {
            if isGrouped { bar(BarMark(x: .value("Amount", number(point)), y: .value("Name", point.x), height: .fixed(13)), point).position(by: .value("Series", point.series), axis: .vertical, span: .fixed(32)) }
            else { bar(BarMark(x: .value("Amount", number(point)), y: .value("Name", point.x), height: .fixed(14)), point) }
        } else if isGrouped {
            bar(BarMark(x: .value("When", point.x), y: .value("Amount", number(point))), point).position(by: .value("Series", point.series))
        } else {
            bar(BarMark(x: .value("When", point.x), y: .value("Amount", number(point)), width: .ratio(0.6)), point)
        }
    }

    private func bar(_ mark: BarMark, _ point: ChartData.Point) -> some ChartContent {
        mark.foregroundStyle(by: .value("Series", point.series))
            .cornerRadius(data.kind == .stacked ? 0 : 3)
            .opacity(opacity(point))
            .annotation(position: isHorizontal ? .trailing : .top, spacing: 4) {
                if labelsValues { Text(verbatim: point.display).font(.caption).monospacedDigit().foregroundStyle(ShepherdPalette.ink) }
            }
    }

    private func label(at place: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> String? {
        guard let frame = proxy.plotFrame else { return nil }
        let origin = geometry[frame].origin
        let label: String? = isHorizontal ? proxy.value(atY: place.y - origin.y) : proxy.value(atX: place.x - origin.x)
        return label.flatMap { data.labels.contains($0) ? $0 : nil }
    }

    private struct AxisStyle: ViewModifier {
        let data: ChartData
        let isHorizontal: Bool

        private func short(_ value: Double) -> String {
            switch data.unit {
            case .money(let code):
                // Axis marks only. Exact amounts are in the labels, readout and table.
                abs(value) >= 1_000_000 ? (value / 1_000_000).formatted(.currency(code: code).precision(.fractionLength(0...1))) + "M"
                    : abs(value) >= 10_000 ? (value / 1_000).formatted(.currency(code: code).precision(.fractionLength(0...1))) + "K"
                    : value.formatted(.currency(code: code).precision(.fractionLength(0)))
            case .percent: "\(value.formatted(.number.precision(.fractionLength(0...1))))%"
            default: value.formatted(.number.notation(.compactName))
            }
        }

        /// Full dates are wider than months, so fewer of them fit.
        private var marked: Set<String> {
            let room = data.axis.contains { $0.count > 8 } ? 6 : 13
            return Set(data.axis.enumerated().filter { $0.offset % (data.axis.count / room + 1) == 0 }.map(\.element))
        }

        func body(content: Content) -> some View {
            if isHorizontal {
                content
                    .chartYScale(domain: data.axis)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { value in grid(value) } }
                    // The names have their own column, so they can't drift from their bars.
                    .chartYAxis(.hidden)
                    // Room for the amounts beside the longest bar.
                    .chartXScale(range: .plotDimension(startPadding: data.points.contains { $0.value < 0 } ? 12 : 0, endPadding: data.series.count == 1 ? 80 : 10))
            } else {
                content
                    .chartXScale(domain: data.axis)
                    .chartXAxis {
                        AxisMarks(values: data.axis) { value in
                            // Charts labels every category it is given a scale for, so the skipping happens here.
                            if let name = value.as(String.self), marked.contains(name) { AxisValueLabel { Text(verbatim: name.replacingOccurrences(of: " 20", with: " ’")).font(.caption).foregroundStyle(ShepherdPalette.secondary) } }
                        }
                    }
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in grid(value) } }
            }
        }

        @AxisMarkBuilder private func grid(_ value: AxisValue) -> some AxisMark {
            AxisGridLine().foregroundStyle(ShepherdPalette.rule)
            AxisValueLabel { if let number = value.as(Double.self) { Text(short(number)).font(.caption).foregroundStyle(ShepherdPalette.secondary) } }
        }
    }
}
