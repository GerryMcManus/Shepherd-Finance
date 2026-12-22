import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PortfolioView: View {
    @EnvironmentObject var state: AppState
    let growth: GrowthSession
    @State private var snapshots: [BrokeragePositionsSnapshot] = []
    @State private var existingInstitution: String?
    @State private var selected = ""
    @State private var accountName = ""
    @State private var kind: AccountKind = .brokerage
    @State private var activityFile: ActivityFile?
    @State private var showingPreview = false
    @State private var confirmComplete = false
    @State private var scope: UUID?
    @State private var tab = PortfolioTab.holdings
    @State private var marketRequest: MarketRequest?
    @State private var liveSymbols: Set<String>?
    @Environment(\.scenePhase) private var scenePhase
    private var snapshot: BrokeragePositionsSnapshot? { snapshots.first { $0.id == selected } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Portfolio") {
                if !state.holdings.isEmpty {
                    if liveSymbols != nil {
                        Button("Stop live prices", systemImage: "stop.circle") { liveSymbols = nil }
                            .controlSize(.large)
                    } else if state.refreshingMarket {
                        ProgressView().controlSize(.small)
                        Text("Updating…").foregroundStyle(ShepherdPalette.secondary)
                    } else {
                        Button {
                            marketRequest = MarketRequest(symbols: Set(scopedHoldings.compactMap(\.ticker)))
                        } label: {
                            Label("Refresh prices…", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.large)
                        .keyboardShortcut("r", modifiers: .command)
                    }
                    importButton.disabled(state.refreshingMarket)
                }
            }
            if state.holdings.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.outlook, title: "Add your holdings",
                                  detail: "Choose a complete positions CSV from your brokerage. You’ll review the snapshot before importing it.") {
                    importButton
                }
            } else {
                overview(PortfolioAnalysis(holdings: scopedHoldings, data: state.portfolio))
            }
        }
        .padding(26)
        .sheet(item: $activityFile) { file in
            InvestmentHistoryView(accountIDs: Set(state.holdings.map(\.accountID)), initialFile: file)
        }
        .sheet(isPresented: $showingPreview) { reviewSheet }
        .sheet(item: $marketRequest) { request in
            MarketRequestView(request: request) { live in
                marketRequest = nil
                liveSymbols = live ? request.symbols : nil
                Task { await state.refreshMarket(symbols: request.symbols) }
            }
        }
        .onChange(of: scope) { liveSymbols = nil }
        .onChange(of: state.holdings) { liveSymbols = nil; growth.clear() }
        .task(id: scenePhase == .active ? liveSymbols : nil) {
            guard scenePhase == .active, let symbols = liveSymbols else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                await state.refreshMarket(symbols: symbols, quotesOnly: true)
            }
        }
    }

    private var importButton: some View {
        Button(action: chooseFile) {
            Label("Import positions or trades…", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ShepherdActionStyle())
    }

    private var scopedHoldings: [Holding] {
        state.holdings.filter { scope == nil || $0.accountID == scope }
    }

    @ViewBuilder private func overview(_ analysis: PortfolioAnalysis) -> some View {
        HStack(spacing: 12) {
            Picker("Account", selection: $scope) {
                Text("All accounts").tag(nil as UUID?)
                ForEach(state.accounts.filter { account in state.holdings.contains { $0.accountID == account.id } }) { account in
                    Text(account.name).tag(Optional(account.id))
                }
            }
            .labelsHidden().frame(maxWidth: 200, alignment: .leading)
            Spacer(minLength: 0)
            Picker("Analysis", selection: $tab) {
                ForEach(PortfolioTab.allCases, id: \.self) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
        PortfolioSummary(analysis: analysis)
        if let warning = state.marketStatus {
            HStack(alignment: .top) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .lineLimit(3).help(warning).font(.callout).foregroundStyle(ShepherdPalette.accent)
                Spacer()
                Button("Dismiss") { state.marketStatus = nil }.buttonStyle(.link)
            }
        }
        switch tab {
        case .holdings:
            PortfolioHoldings(analysis: analysis, accounts: state.accounts)
        case .performance:
            PortfolioPerformanceView(analysis: analysis, data: state.portfolio)
        case .allocation:
            PortfolioAllocationView(analysis: analysis)
        case .overlap:
            FundOverlapView(analysis: analysis, data: state.portfolio)
        case .growth:
            GrowthView(session: growth, accountIDs: scope.map { [$0] })
        }
    }

    private var reviewSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review brokerage positions").font(.title2.weight(.semibold))
            Picker("Brokerage account", selection: $selected) {
                ForEach(snapshots) { Text($0.label).tag($0.id) }
            }
            .onChange(of: selected) { _, newValue in
                accountName = snapshots.first { $0.id == newValue }?.name ?? ""
                confirmComplete = false
            }
            LegacyInstitutionPicker(selection: $existingInstitution, category: "Brokerage")
            TextField("Local account name", text: $accountName)
            Picker("Account type", selection: $kind) {
                Text("Brokerage").tag(AccountKind.brokerage)
                Text("Retirement").tag(AccountKind.retirement)
            }
            if let snapshot {
                Text("\(snapshot.positions.count) positions · exported value \(snapshot.total.usd)")
                    .font(.headline).monospacedDigit()
                List(snapshot.positions.indices, id: \.self) { i in
                    let position = snapshot.positions[i]
                    HStack {
                        Text(position.symbol).fontWeight(.medium)
                        Text(position.name).lineLimit(1)
                        Spacer()
                        Text(position.value.usd).monospacedDigit()
                    }
                }
                .frame(height: 170)
            }
            Text("This replaces the holdings for the selected local account and sets its balance to the sum shown above. A filtered or incomplete export can produce a balance that differs from your brokerage balance. Only USD positions are supported.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("I have checked this is the complete positions export for this account", isOn: $confirmComplete)
            HStack {
                Button("Cancel") { showingPreview = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Import snapshot") { applySnapshot() }
                    .disabled(!confirmComplete || accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || snapshot == nil)
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    private func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText]; panel.allowsMultipleSelection = false; panel.directoryURL = state.inbox.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let file = try ActivityFile(url) {
                guard !state.holdings.isEmpty else {
                    throw CSVError.invalid("This is activity history. Import a complete Positions CSV first, then select this file again to add trades.")
                }
                liveSymbols = nil
                scope = nil
                tab = .performance
                activityFile = file
                return
            }
            snapshots = try BrokeragePositionsParser.parse(url); selected = snapshots.first?.id ?? ""; accountName = snapshots.first?.name ?? ""; confirmComplete = false; showingPreview = true
        } catch { state.errorMessage = error.localizedDescription }
    }
    private func applySnapshot() {
        guard let snapshot else { return }
        Task { do { try await state.importPositions(snapshot, institution: existingInstitution ?? "Brokerage", accountName: accountName, kind: kind); scope = nil; showingPreview = false } catch { state.errorMessage = error.localizedDescription } }
    }
}

private enum PortfolioTab: String, CaseIterable {
    case holdings = "Holdings", performance = "Performance", allocation = "Allocation", overlap = "Overlap", growth = "Growth odds"
}

private struct MarketRequest: Identifiable {
    let id = UUID()
    let symbols: Set<String>
}

private struct MarketRequestView: View {
    @Environment(\.dismiss) private var dismiss
    let request: MarketRequest
    let refresh: (Bool) -> Void
    @State private var live = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Refresh market data").font(.title2.bold())
            Text("Send these tickers to Yahoo Finance for USD quotes and up to ten years of daily prices, and to TickerInside for sector and fund data. Yahoo also receives the S&P 500 total return symbol.")
            ScrollView {
                Text(request.symbols.isEmpty ? "Benchmark only" :
                     request.symbols.sorted().joined(separator: "  ·  "))
                    .font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 64).shepherdPanel(padding: 12)
            Text("Account details, balances, share counts and cost basis stay on this Mac. Results are cached in the encrypted database. Quotes may be delayed. The Dashboard keeps the balances from your imports.")
                .foregroundStyle(.secondary)
            if !request.symbols.isEmpty {
                Toggle("Refresh Yahoo prices every 5 minutes while active", isOn: $live)
                Text("Live updates stop when you leave Portfolio, change accounts or import positions.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(live ? "Start live prices" : "Refresh once") { refresh(live) }.keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 480)
    }
}

private struct PortfolioSummary: View {
    let analysis: PortfolioAnalysis
    var body: some View {
        let dates = analysis.positions.compactMap(\.quoteDate)
        HStack(spacing: 16) {
            PortfolioMetric(title: analysis.complete ? "Portfolio value" : "Known value", value: analysis.total.usd,
                            detail: "\(analysis.positions.count) positions in USD")
            Divider()
            PortfolioMetric(title: "Unrealized gain / loss", value: analysis.gain?.usd ?? "—",
                            detail: "\(analysis.gainRate?.signedPercent ?? "—")  ·  \(analysis.basisCount) with basis",
                            color: changeColor(analysis.gain?.number))
            Divider()
            PortfolioMetric(title: "Market quotes", value: "\(dates.count) of \(analysis.positions.count)",
                            detail: dates.min().map { "Oldest " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "Using imported values")
        }
        .frame(height: 68)
        .shepherdPanel(padding: 16)
    }
}

struct PortfolioMetric: View {
    let title, value, detail: String
    var color = ShepherdPalette.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(ShepherdPalette.secondary)
            Text(value).font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color)
            Text(detail).font(.caption).foregroundStyle(ShepherdPalette.secondary).help(detail)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Double {
    var percent: String { formatted(.percent.precision(.fractionLength(1))) }
    var signedPercent: String { formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) }
    var points: String { (self * 100).formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) + " pp" }
}

func changeColor(_ value: Double?) -> Color {
    guard let value, value != 0 else { return ShepherdPalette.ink }
    return value > 0 ? ShepherdPalette.inflow : ShepherdPalette.accent
}

private struct PortfolioHoldings: View {
    let analysis: PortfolioAnalysis
    let accounts: [Account]
    @State private var inspected: ValuedPosition?

    var body: some View {
        Table(analysis.positions) {
            TableColumn("Holding / account") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Button { inspected = row } label: {
                        HStack(spacing: 5) {
                            Text(row.holding.symbol).fontWeight(.semibold)
                            Image(systemName: "chart.xyaxis.line").font(.caption)
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel("Inspect " + row.holding.symbol)
                    Text(accounts.first { $0.id == row.holding.accountID }?.name ?? "Unknown account")
                        .font(.caption).foregroundStyle(ShepherdPalette.secondary)
                }
                .lineLimit(1).padding(.vertical, 7).help(row.holding.name)
            }.width(min: 105, ideal: 130)
            TableColumn("Shares") { row in
                Text(row.holding.quantity?.formatted() ?? "—")
            }.width(min: 56, ideal: 72)
            TableColumn("Price") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.price?.usd ?? "—")
                    Text(row.quoteDate?.formatted(.dateTime.month(.abbreviated).day()) ?? "Import")
                        .font(.caption).foregroundStyle(ShepherdPalette.secondary)
                }
                .help(row.quoteDate.map { "Yahoo Finance · " + $0.formatted() } ?? "Brokerage snapshot")
            }.width(min: 66, ideal: 75)
            TableColumn("Value / basis") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.value?.usd ?? "—").fontWeight(.medium)
                    Text(row.holding.costBasis?.usd ?? "—").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                }
            }.width(min: 88, ideal: 100)
            TableColumn("Gain / loss") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.gain?.usd ?? "—")
                    if let percent = row.gainRate { Text(percent.signedPercent).font(.caption) }
                }
                .foregroundStyle(changeColor(row.gain?.number))
            }.width(min: 85, ideal: 95)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .shepherdPanel(padding: 8)
        .sheet(item: $inspected) { HoldingHistoryView(position: $0) }
    }
}
