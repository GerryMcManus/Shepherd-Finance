import Charts
import SwiftUI

struct HoldingHistoryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let position: ValuedPosition
    @State private var selection: Date?
    @State private var period = PerformancePeriod.year

    var body: some View {
        let holding = position.holding
        let security = holding.ticker.flatMap { state.portfolio.securities[$0] }
        let trades = state.portfolio.trades.filter { $0.key == holding.investmentKey }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(holding.symbol).font(.title.weight(.semibold))
                Text(holding.name).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 14) {
                PortfolioMetric(title: "Price", value: position.price?.usd ?? "—",
                                detail: position.quoteDate?.formatted() ?? "Brokerage import")
                PortfolioMetric(title: "Value", value: position.value?.usd ?? "—", detail: position.asset.rawValue)
                PortfolioMetric(title: "Unrealized gain / loss", value: position.gain?.usd ?? "—",
                                detail: "Basis " + (holding.costBasis?.usd ?? "unavailable"),
                                color: changeColor(position.gain?.number))
            }
            if !trades.isEmpty {
                let matching = state.holdings.filter { $0.investmentKey == holding.investmentKey }
                let rows = PortfolioAnalysis(holdings: matching, data: state.portfolio).positions
                InvestmentReturnSummary(performance: InvestmentPerformance(positions: rows, trades: trades,
                                                                         records: state.portfolio.records))
            }
            if let history = security?.history, let last = history.keys.max(), history.count > 1 {
                let start = period.start(ending: last)
                HStack {
                    Text("Price history").font(.headline)
                    Spacer()
                    PerformancePeriodPicker(period: $period)
                }
                adjustedPrices(history.filter { $0.key >= start }, trades: trades)
                    .onAppear {
                        if let buy = trades.filter({ $0.kind == .buy }).map(\.day).min() {
                            period = PerformancePeriod.allCases.first {
                                $0.rawValue >= 12 && $0.start(ending: last) <= buy
                            } ?? .tenYears
                        }
                    }
                    .onChange(of: period) { selection = nil }
            } else {
                Text(position.asset == .cash ? "Cash is held flat in the performance model." :
                     "No price history available. Refresh prices for supported US tickers.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24).frame(width: 600)
    }

    private func adjustedPrices(_ prices: [Date: Double], trades: [InvestmentTrade]) -> some View {
        let series = prices.sorted { $0.key < $1.key }
        let buys = Set(trades.filter { $0.kind == .buy }.map(\.day))
        let selected = selection.flatMap { x in
            series.min { abs($0.key.timeIntervalSince(x)) < abs($1.key.timeIntervalSince(x)) }
        } ?? series.last
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Adjusted close").font(.headline)
                Spacer()
                if let selected {
                    Text(selected.key, format: .dateTime.month().day().year())
                    Text(selected.value, format: .currency(code: "USD")).monospacedDigit().fontWeight(.medium)
                }
            }
            Chart {
                ForEach(series, id: \.key) { item in
                    LineMark(x: .value("Date", item.key), y: .value("Adjusted close", item.value))
                        .foregroundStyle(ShepherdPalette.inflow)
                    if buys.contains(item.key) {
                        PointMark(x: .value("Purchase day", item.key), y: .value("Adjusted close", item.value))
                            .foregroundStyle(ShepherdPalette.inflow).symbol(.diamond).symbolSize(55)
                    }
                }
                if let selected {
                    PointMark(x: .value("Selected", selected.key), y: .value("Price", selected.value))
                        .foregroundStyle(ShepherdPalette.accent)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: $selection)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
            .frame(height: 190)
            Text("Yahoo Finance  ·  \(series.count) trading days  ·  Adjusted for splits and distributions")
                .foregroundStyle(.secondary).font(.callout)
            if !buys.isDisjoint(with: prices.keys) {
                Text("Diamonds mark purchase days at the adjusted close.").font(.caption).foregroundStyle(.secondary)
            } else if !buys.isEmpty {
                Text("No recorded purchases fall on the trading days shown.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .shepherdPanel()
    }
}
