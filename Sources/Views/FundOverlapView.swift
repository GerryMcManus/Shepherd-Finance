import SwiftUI

struct FundOverlapView: View {
    let analysis: PortfolioAnalysis
    let data: PortfolioData

    var body: some View {
        let funds = analysis.funds
        let unavailable = Set(analysis.positions.compactMap(\.holding.ticker)).filter { ticker in
            guard let market = data.securities[ticker], ["ETF", "MUTUALFUND"].contains(market.instrument) else { return false }
            return funds[ticker] == nil
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Fund overlap").font(.title2.weight(.semibold))
                    Text("For each pair, we add the smaller weight of every shared holding. Each fund counts once across accounts. Partial disclosures may understate overlap.")
                        .foregroundStyle(ShepherdPalette.secondary)
                    if funds.count < 2 {
                        Label("Refresh prices for at least two ETFs or mutual funds with published holdings to compare them.", systemImage: "square.on.square")
                            .padding(.vertical, 10)
                    }
                    if !unavailable.isEmpty {
                        Text("No comparable breakdown for " + unavailable.sorted().joined(separator: ", ") + ".")
                            .foregroundStyle(ShepherdPalette.accent)
                    }
                    ForEach(funds.keys.sorted(), id: \.self) { ticker in
                        if let profile = funds[ticker] {
                            HStack {
                                Text(ticker).fontWeight(.medium)
                                Text(profile.holdingsDate ?? "Date unavailable").foregroundStyle(ShepherdPalette.secondary)
                                Spacer()
                                Text("\(profile.constituents.count) holdings  ·  \(profile.constituents.values.reduce(0, +).percent) covered")
                                    .monospacedDigit()
                            }
                        }
                    }
                    ClassificationSources(analysis: analysis)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .shepherdPanel()
                LazyVStack(spacing: 10) {
                    ForEach(analysis.overlaps) { pair in
                        DisclosureGroup {
                            VStack(spacing: 6) {
                                ForEach(pair.shared) { item in
                                    HStack {
                                        Text(item.label).lineLimit(1).help(item.label)
                                        Spacer()
                                        Text(item.weight.percent).monospacedDigit()
                                    }
                                }
                                if pair.sharedCount > 10 {
                                    Text("Showing the ten largest shared weights.").foregroundStyle(ShepherdPalette.secondary)
                                }
                            }
                            .padding(.top, 10).font(.callout)
                        } label: {
                            HStack {
                                Text("\(pair.left)  /  \(pair.right)").font(.headline).frame(width: 135, alignment: .leading)
                                Text("\(pair.sharedCount) shared").foregroundStyle(ShepherdPalette.secondary)
                                ProgressView(value: min(1, pair.weight)).tint(ShepherdPalette.inflow)
                                Text(pair.weight.percent).font(.headline).monospacedDigit().frame(width: 62, alignment: .trailing)
                            }
                        }
                        .disabled(pair.shared.isEmpty)
                        .shepherdPanel(padding: 16)
                    }
                }
            }
        }
    }
}
