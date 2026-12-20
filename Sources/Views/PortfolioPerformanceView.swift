import Charts
import SwiftUI

struct PortfolioPerformanceView: View {
    let analysis: PortfolioAnalysis
    let data: PortfolioData
    @State private var period: PerformancePeriod = .year

    var body: some View {
        let model = PortfolioPerformance(analysis: analysis, securities: data.securities, period: period)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                InvestmentReturnPanel(analysis: analysis, data: data)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Modeled total return").font(.title2.weight(.semibold))
                        Spacer()
                        PerformancePeriodPicker(period: $period)
                    }
                    if let reason = model.unavailable {
                        Label(reason, systemImage: "chart.xyaxis.line")
                            .foregroundStyle(ShepherdPalette.secondary).padding(.vertical, 12)
                    } else {
                        ReturnChart(points: model.points)
                        if model.shortened {
                            Text("Only the shared dates shown are available. Refresh prices for up to ten years of history. Newer holdings can shorten the period.")
                                .foregroundStyle(ShepherdPalette.secondary).font(.callout)
                        }
                    }
                    Divider()
                    Text("Portfolio risk").font(.headline)
                    metrics(model)
                    Text("The model starts with today’s weights, reinvests distributions and holds cash flat. It excludes your trades, deposits and withdrawals. The benchmark is the S&P 500 Total Return Index.")
                        .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .shepherdPanel()
                recorded
            }
        }
    }

    @ViewBuilder private func metrics(_ model: PortfolioPerformance) -> some View {
        HStack(spacing: 12) {
            PortfolioMetric(title: "Beta", value: model.beta?.formatted(.number.precision(.fractionLength(2))) ?? "—",
                            detail: "vs. S&P 500")
            PortfolioMetric(title: "Max drawdown", value: model.maxDrawdown?.percent ?? "—", detail: "Peak to trough")
            PortfolioMetric(title: "Volatility", value: model.volatility?.percent ?? "—", detail: "Annualized")
            PortfolioMetric(title: "Risk score", value: model.riskScore.map { "\($0) / 100" } ?? "—",
                            detail: "Higher is riskier")
        }
        if model.unavailable != nil {
            Text("Risk figures will appear when the portfolio has enough price history.")
                .foregroundStyle(ShepherdPalette.secondary)
        } else if model.points.last?.benchmark == nil {
            Text("Refresh to load the benchmark and daily risk statistics.")
                .foregroundStyle(ShepherdPalette.accent)
        } else if model.dailyCount < 20 {
            Text("Daily risk statistics need 20 matched returns. This range has \(model.dailyCount).")
                .foregroundStyle(ShepherdPalette.secondary)
        }
        DisclosureGroup("How the model measures risk") {
            Text("We compare daily changes on consecutive S&P 500 sessions (\(model.dailyCount) matched returns). Beta divides covariance by index variance and is unavailable for a flat index. Volatility uses sample deviation scaled by √252. Shepherd’s score adds up to 50 points each for volatility and maximum loss from a peak, scaling linearly to 40% volatility and 50% drawdown. It describes this period only and does not predict future losses.")
                .foregroundStyle(ShepherdPalette.secondary).padding(.top, 5)
        }
        .font(.callout)
    }

    private var recorded: some View {
        let records = analysis.recordedValues(data.records)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Recorded portfolio value").font(.title2.weight(.semibold))
            if let last = records.last {
                Text("\(last.value.usd)  ·  \(last.day.formatted(date: .abbreviated, time: .omitted))")
                    .monospacedDigit().font(.headline)
            }
            if records.count > 1 {
                Chart(records, id: \.day) { record in
                    LineMark(x: .value("Import date", record.day), y: .value("USD", record.value.number))
                        .foregroundStyle(ShepherdPalette.inflow)
                    PointMark(x: .value("Import date", record.day), y: .value("USD", record.value.number))
                        .foregroundStyle(ShepherdPalette.inflow)
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: FloatingPointFormatStyle<Double>.Currency(code: "USD").precision(.fractionLength(0)))
                    }
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 150)
            } else {
                Text("Import positions on different days to chart account values over time.")
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            Text("Uses the last import per account each day and carries balances forward once every selected account has a record. Values include cash flows.")
                .font(.callout).foregroundStyle(ShepherdPalette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }
}

struct PerformancePeriodPicker: View {
    @Binding var period: PerformancePeriod
    var body: some View {
        Picker("Period", selection: $period) {
            ForEach(PerformancePeriod.allCases) { Text($0.label).tag($0) }
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

private struct ReturnChart: View {
    let points: [PerformancePoint]
    @State private var selection: Date?

    private var selected: PerformancePoint? {
        guard let selection else { return points.last }
        return points.min { abs($0.day.timeIntervalSince(selection)) < abs($1.day.timeIntervalSince(selection)) }
    }

    var body: some View {
        if let first = points.first, let point = selected {
            HStack(spacing: 16) {
                Label("Portfolio  \(point.portfolio.signedPercent)", systemImage: "circle.fill")
                    .foregroundStyle(ShepherdPalette.inflow)
                if let index = point.benchmark {
                    Label("S&P 500  \(index.signedPercent)", systemImage: "square.fill")
                        .foregroundStyle(ShepherdPalette.accent)
                    Text((point.portfolio - index).points).help("Difference in percentage points")
                }
                Spacer(minLength: 4)
                Text("\(first.day.formatted(.dateTime.month().day().year())) – \(point.day.formatted(.dateTime.month().day().year()))")
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            .font(.callout.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Chart {
                RuleMark(y: .value("Start", 0)).foregroundStyle(ShepherdPalette.rule)
                ForEach(points) { item in
                    LineMark(x: .value("Date", item.day), y: .value("Return", item.portfolio),
                             series: .value("Series", "Portfolio"))
                        .foregroundStyle(ShepherdPalette.inflow).lineStyle(.init(lineWidth: 2.5))
                    if let benchmark = item.benchmark {
                        LineMark(x: .value("Date", item.day), y: .value("Return", benchmark),
                                 series: .value("Series", "S&P 500"))
                            .foregroundStyle(ShepherdPalette.accent).lineStyle(.init(lineWidth: 1.7, dash: [5, 3]))
                    }
                }
                if selection != nil {
                    RuleMark(x: .value("Selected", point.day)).foregroundStyle(ShepherdPalette.secondary.opacity(0.6))
                }
            }
            .chartXSelection(value: $selection)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(1)))
                }
            }
            .frame(height: 190)
        }
    }
}
