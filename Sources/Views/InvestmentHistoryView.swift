import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InvestmentReturnPanel: View {
    let analysis: PortfolioAnalysis
    let data: PortfolioData
    @State private var managing = false

    var body: some View {
        let accounts = Set(analysis.positions.map(\.holding.accountID))
        let trades = data.trades.filter { accounts.contains($0.key.accountID) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your investment return").font(.title2.weight(.semibold))
                Spacer()
                Button("Trade history…") { managing = true }
            }
            if trades.isEmpty {
                Text("Import brokerage activity or enter purchases to measure returns from the dates you invested.")
                    .foregroundStyle(ShepherdPalette.secondary)
            } else {
                let performance = InvestmentPerformance(positions: analysis.positions, trades: trades, records: data.records)
                if !performance.issues.isEmpty, let earliest = trades.map(\.day).min() {
                    Text("\(trades.count) saved records since \(earliest.formatted(date: .abbreviated, time: .omitted)). Add earlier activity or enter missing purchases in Trade history.")
                        .font(.callout).foregroundStyle(ShepherdPalette.secondary)
                    HStack {
                        ForEach([InvestmentTrade.Kind.buy, .sell, .dividend, .reinvest]) { kind in
                            let rows = trades.filter { $0.kind == kind }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(kind.rawValue) · \(rows.count)").font(.caption).foregroundStyle(.secondary)
                                Text(rows.reduce(Decimal.zero) { $0 + $1.amount }.usd)
                                    .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                InvestmentReturnSummary(performance: performance)
                DisclosureGroup("How your return is calculated") {
                    Text("This uses all saved trades in the selected accounts, including closed positions. Purchases and reinvestments count as money paid. Sales, distributions and remaining positions at their latest values count as money received. The annualized return (XIRR) accounts for transaction dates. Cash balances, deposits and withdrawals are excluded. Missing activity can change your result even if shares match.")
                        .foregroundStyle(ShepherdPalette.secondary).padding(.top, 5)
                }.font(.callout)
            }
        }
        .shepherdPanel()
        .sheet(isPresented: $managing) { InvestmentHistoryView(accountIDs: accounts) }
    }
}

struct InvestmentReturnSummary: View {
    let performance: InvestmentPerformance

    var body: some View {
        if !performance.issues.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("Return unavailable. " + performance.issues.prefix(2).joined(separator: " · ") + ".")
                    .foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
                if performance.issues.count > 2 {
                    DisclosureGroup("Show \(performance.issues.count - 2) more issues") {
                        Text(performance.issues.dropFirst(2).joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else {
            HStack {
                PortfolioMetric(title: "First purchase", value: performance.firstPurchase?.formatted(date: .abbreviated, time: .omitted) ?? "—",
                                detail: performance.through.map { "Through " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
                PortfolioMetric(title: "Investment gain", value: performance.gain?.usd ?? "—",
                                detail: "Including distributions", color: changeColor(performance.gain?.number))
                PortfolioMetric(title: "Annualized return", value: performance.annualReturn?.signedPercent ?? "—",
                                detail: "Money-weighted · XIRR", color: changeColor(performance.annualReturn))
            }
            if performance.annualReturn == nil {
                Text("These cash flows don’t give a reliable annualized rate.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct InvestmentHistoryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let accountIDs: Set<UUID>
    var initialFile: ActivityFile? = nil
    @State private var reviewing: ActivityFile?
    @State private var selected: UUID?
    @State private var pending: InvestmentHistoryImport?
    @State private var manual = false
    @State private var symbol = ""
    @State private var day = Date()
    @State private var kind = InvestmentTrade.Kind.buy
    @State private var units = ""
    @State private var amount = ""
    @State private var message: String?
    @State private var problem: String?
    @State private var removing: InvestmentTrade?
    @State private var saving = false

    private var accounts: [Account] { state.accounts.filter { accountIDs.contains($0.id) } }
    private var accountID: UUID? { selected ?? accounts.first?.id }
    private var saved: [InvestmentTrade] { state.portfolio.trades.filter { $0.key.accountID == accountID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Trade history").font(.title2.weight(.semibold))
                Spacer()
                Picker("Account", selection: Binding(get: { accountID }, set: { id in
                    selected = id
                    if let reviewing { preview(reviewing) } else { reset() }
                })) {
                    ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                }
                .disabled(manual).frame(maxWidth: 300)
            }
            Text("Activity adds trades to your return history. Deposits and cash funds are excluded. Import a Positions CSV to update shares and balances.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let reviewing, reviewing.numbers.count > 1 {
                Text("This file contains \(reviewing.numbers.count) accounts. Only the selected account will be imported.")
                    .font(.callout)
            }
            if let pending {
                let count = InvestmentTrade.additions(pending.trades, existing: saved).count
                Text("\(count) new · \(pending.trades.count - count) already saved · \(pending.skipped.count) skipped")
                    .font(.headline)
                if let number = pending.accountNumber {
                    Text("Exported account ending in \(number.suffix(4))")
                } else {
                    Text("No account number in the file. Verify the selected account.").foregroundStyle(ShepherdPalette.accent)
                }
                if !pending.skipped.isEmpty {
                    DisclosureGroup("Review skipped rows") {
                        ScrollView { Text(pending.skipped.joined(separator: "\n")).textSelection(.enabled) }
                            .frame(maxHeight: 68)
                    }
                }
            } else if manual {
                entry
            } else {
                HStack {
                    Button("Import activity CSV…", systemImage: "square.and.arrow.down") { chooseFile() }
                    Button("Add manually…", systemImage: "plus") { reset(); manual = true }
                    Spacer()
                    Text("\(saved.count) saved").foregroundStyle(.secondary)
                }
            }
            List(pending?.trades ?? saved) { trade in
                HStack {
                    Text(trade.day, format: .dateTime.month(.abbreviated).day().year()).frame(width: 102, alignment: .leading)
                    Text(trade.key.symbol).fontWeight(.medium).frame(width: 68, alignment: .leading)
                    Text(trade.kind.rawValue)
                    Spacer()
                    if trade.kind != .dividend { Text(trade.shareChange.formatted() + " sh").foregroundStyle(.secondary) }
                    Text(trade.cashFlow.usd).frame(width: 108, alignment: .trailing)
                    if pending == nil {
                        Button("Remove", systemImage: "trash") { removing = trade }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }.monospacedDigit().padding(.vertical, 4)
            }
            .frame(minHeight: 150)
            .overlay {
                if saved.isEmpty && pending == nil { Text("No saved activity for this account").foregroundStyle(.secondary) }
            }
            if let problem { Text(problem).foregroundStyle(ShepherdPalette.accent) }
            if let message { Text(message).foregroundStyle(ShepherdPalette.inflow) }
            HStack {
                if pending != nil || manual {
                    Button("Cancel") { reset() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(manual ? "Save trade" : "Import history") { save() }.keyboardShortcut(.defaultAction)
                } else {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24).frame(width: 680, height: 550).disabled(saving)
        .onAppear { if let initialFile { preview(initialFile, match: true) } }
        .alert("Remove this trade?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { trade in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await state.removeInvestmentTrade(trade); message = "Trade removed." }
                    catch { problem = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { trade in
            Text("\(trade.key.symbol) · \(trade.kind.rawValue) · \(trade.day.formatted(date: .abbreviated, time: .omitted))")
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Ticker", text: $symbol).frame(width: 90)
                Picker("Action", selection: $kind) {
                    ForEach(InvestmentTrade.Kind.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden()
                DatePicker("Trade date", selection: $day, in: ...Date.now, displayedComponents: .date)
                    .environment(\.timeZone, MarketDay.calendar.timeZone)
            }
            HStack {
                if kind != .dividend {
                    TextField(kind == .split ? "Signed change in shares" : "Shares", text: $units)
                }
                if kind != .split { TextField("Total USD amount, including fees", text: $amount) }
            }
        }
    }

    private func reset() {
        pending = nil
        reviewing = nil
        manual = false
        message = nil
        problem = nil
        symbol = ""
        units = ""
        amount = ""
        kind = .buy
        day = .now
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reset()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard let file = try ActivityFile(url) else {
                throw CSVError.invalid("Choose the original Activity & Orders CSV or tab-separated export.")
            }
            preview(file, match: true)
        } catch { problem = error.localizedDescription }
    }

    private func preview(_ file: ActivityFile, match: Bool = false) {
        reset()
        reviewing = file
        let links = state.portfolio.brokerageNumbers
        let matches = file.matchingAccounts(links, allowed: accountIDs)
        if match, let current = accountID, !matches.contains(current),
           let first = accounts.first(where: { matches.contains($0.id) }) { selected = first.id }
        guard let accountID, matches.contains(accountID), let linked = links[accountID] else {
            problem = "No matching activity for this account. Choose a matching account or import its Positions CSV first."
            return
        }
        do { pending = try InvestmentHistoryParser.parse(file, accountID: accountID, linkedNumber: linked) }
        catch { problem = error.localizedDescription }
    }

    private func save() {
        guard let accountID else { return }
        let batch: InvestmentHistoryImport
        do {
            if let pending {
                batch = pending
            } else {
                guard let shares = kind == .dividend ? Decimal.zero : InvestmentHistoryParser.number(units),
                      let total = kind == .split ? Decimal.zero : InvestmentHistoryParser.number(amount) else {
                    throw CSVError.invalid("Enter numeric shares and total USD amount.")
                }
                let trade = try InvestmentTrade(accountID: accountID, symbol: symbol, day: day,
                                                kind: kind, shares: shares, amount: total)
                batch = InvestmentHistoryImport(accountNumber: nil, trades: [trade], skipped: [])
            }
        } catch { problem = error.localizedDescription; return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let count = try await state.addInvestmentHistory(batch, accountID: accountID)
                reset()
                message = count == 0 ? "These trades are already saved." : "Saved \(count) new trade records."
            } catch { problem = error.localizedDescription }
        }
    }
}
