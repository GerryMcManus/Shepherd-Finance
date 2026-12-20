import SwiftUI

struct PortfolioAllocationView: View {
    @EnvironmentObject private var state: AppState
    let analysis: PortfolioAnalysis
    @State private var editing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if analysis.supportsWeights {
                    StockBreakdown(categories: analysis.stockCategories)
                        .id(Set(analysis.positions.map(\.holding.accountID)))
                    DisclosureGroup("Sector exposure including funds") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(analysis.sectors) { sector in
                                HStack {
                                    Text(sector.label).frame(width: 185, alignment: .leading)
                                    ProgressView(value: min(sector.weight, 1)).tint(ShepherdPalette.inflow)
                                    Text(sector.weight.percent).monospacedDigit().frame(width: 60, alignment: .trailing)
                                }
                            }
                            Text("Shares of total portfolio value include direct stocks and reported fund sectors. Missing coverage stays unclassified.")
                                .foregroundStyle(ShepherdPalette.secondary).font(.callout)
                        }.padding(.top, 12)
                    }.shepherdPanel()
                } else {
                    Text("Allocation requires a positive total and a value of zero or more for every position.")
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Allocation targets").font(.headline)
                        Spacer()
                        Button("Classes & targets…") { editing = true }
                    }
                    if analysis.supportsWeights {
                        allocation(analysis.allocation)
                        if !analysis.targets.isEmpty {
                            Text("Drift is current weight minus target, in percentage points.")
                                .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                        }
                    }
                }.shepherdPanel()
                ClassificationSources(analysis: analysis)
            }
        }
        .sheet(isPresented: $editing) {
            AllocationEditor(analysis: analysis, preferences: state.portfolio.preferences)
        }
    }

    private func allocation(_ slices: [Exposure]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 11) {
            GridRow {
                Text("Class").gridColumnAlignment(.leading)
                Text("Current")
                if !analysis.targets.isEmpty { Text("Target"); Text("Drift") }
            }
            .font(.caption).foregroundStyle(ShepherdPalette.secondary)
            ForEach(slices) { slice in
                GridRow {
                    HStack {
                        Circle().fill(color(slice)).frame(width: 9, height: 9)
                        Text(slice.label)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(slice.weight.percent)
                    if !analysis.targets.isEmpty, let asset = AssetClass(rawValue: slice.label) {
                        let target = Double(analysis.targets[asset] ?? 0) / 10_000
                        Text(target.percent)
                        Text(RiskCalculator.drift(current: slice.weight, target: target).points)
                            .fontWeight(.medium)
                    }
                }
            }
        }
        .monospacedDigit()
    }

    private func color(_ slice: Exposure) -> Color {
        switch AssetClass(rawValue: slice.label) {
        case .equity: ShepherdPalette.inflow
        case .bonds: .blue
        case .cash: ShepherdPalette.sunset
        case .mixed: .purple
        case .other: .yellow
        default: ShepherdPalette.secondary
        }
    }
}

private struct AllocationEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let analysis: PortfolioAnalysis
    @State private var preferences: AllocationPreferences
    @State private var inputs: [AssetClass: String]
    @State private var error: String?

    init(analysis: PortfolioAnalysis, preferences: AllocationPreferences) {
        self.analysis = analysis
        _preferences = State(initialValue: preferences)
        _inputs = State(initialValue: preferences.targets.mapValues { (Decimal($0) / 100).description })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Classes & targets").font(.title2.bold())
            Text("Enter percentages totaling 100, or clear all targets to hide drift. Settings apply across accounts.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let targets = AllocationPreferences.parseTargets(inputs)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(AssetClass.allCases) { asset in
                    HStack {
                        Text(asset.rawValue)
                        Spacer()
                        TextField("0", text: Binding(get: { inputs[asset] ?? "" }, set: { inputs[asset] = $0 }))
                            .multilineTextAlignment(.trailing).frame(width: 64)
                        Text("%")
                    }.padding(.trailing, 12)
                }
            }
            HStack {
                Text(targets.map { "Total  " + (Double($0.values.reduce(0, +)) / 10_000).formatted(.percent.precision(.fractionLength(0...2))) }
                     ?? "Use 0–100 with up to two decimal places.")
                Spacer()
                Button("Clear targets") { inputs = [:] }.buttonStyle(.link)
            }
            Divider()
            Text("Classify holdings").font(.headline)
            Text("Automatic uses the imported cash description and market data. Cash stays flat in the performance model.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let rows = Dictionary(grouping: analysis.positions, by: \.holding.key)
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(rows.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key).fontWeight(.medium)
                            Text(rows[key]?.first?.holding.name ?? "").lineLimit(1).foregroundStyle(.secondary)
                            Spacer()
                            Picker(key, selection: $preferences.classes[key]) {
                                Text("Automatic").tag(nil as AssetClass?)
                                ForEach(AssetClass.allCases) { Text($0.rawValue).tag(Optional($0)) }
                            }.labelsHidden().frame(width: 155)
                        }
                    }
                }
            }.frame(height: 145)
            if let error { Text(error).foregroundStyle(ShepherdPalette.accent) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    guard let targets else { return }
                    preferences.targets = targets
                    Task {
                        do { try await state.saveAllocation(preferences); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(targets == nil || (targets?.isEmpty == false && targets?.values.reduce(0, +) != 10_000))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 550)
    }
}

struct ClassificationSources: View {
    let analysis: PortfolioAnalysis

    var body: some View {
        let profiles = Dictionary(grouping: analysis.positions.filter { $0.profile?.source != nil }, by: \.holding.key)
        if !profiles.isEmpty {
            DisclosureGroup("Data from TickerInside · CC BY 4.0") {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Shepherd combines and weights these disclosures locally.")
                    ForEach(profiles.keys.sorted(), id: \.self) { key in
                        if let profile = profiles[key]?.first?.profile, let url = profile.source {
                            HStack {
                                Link("TickerInside · " + key, destination: url)
                                Spacer()
                                Text(profile.holdingsDate ?? profile.asset.rawValue)
                            }
                        }
                    }
                    Link("Stock sectors · TickerInside", destination: SecurityProfile.directoryURL)
                    Link("Creative Commons Attribution 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }.padding(.top, 6)
            }
            .font(.callout)
        }
    }
}
