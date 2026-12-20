import Charts
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var state: AppState
    @Binding var selection: FinanceSection
    @State private var balanceSheet = false
    @State private var refreshing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Dashboard") {
                    Text(Date.now, format: .dateTime.month(.wide).day().year())
                        .foregroundStyle(ShepherdPalette.secondary)
                    Button {
                        refreshing = true
                        Task {
                            await state.refresh()
                            refreshing = false
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .labelStyle(.iconOnly)
                    .controlSize(.large)
                    .disabled(refreshing)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh accounts and activity")
                }
                BalanceBanner(
                    netWorth: state.accounts.reduce(0) { $0 + $1.balance },
                    cashFlow: state.transactions.reduce(0) { $0 + $1.amount },
                    accountCount: state.accounts.count
                )
                if state.accounts.isEmpty && state.transactions.isEmpty {
                    getStarted
                } else {
                    HStack(alignment: .top, spacing: 18) {
                        activity
                        accounts
                    }
                }
            }
            .padding(26)
        }
        .sheet(isPresented: $balanceSheet) { CreditUnionBalanceView() }
    }

    private var getStarted: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get started").font(.title2.weight(.semibold))
            shortcut("Transactions", detail: "Import a bank, credit union, or brokerage statement.",
                     icon: "doc.badge.plus") { selection = .transactions }
            Divider()
            shortcut("Credit union balance", detail: "Enter a checking or savings balance.",
                     icon: "building.columns") { balanceSheet = true }
            Divider()
            shortcut("Portfolio", detail: "Review a brokerage positions file before importing your holdings.",
                     icon: "chart.pie") { selection = .portfolio }
        }
        .shepherdPanel()
    }

    private func shortcut(_ title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2)
                    .foregroundStyle(ShepherdPalette.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(ShepherdPalette.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(ShepherdPalette.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Daily cash flow").font(.title2.weight(.semibold))
                Spacer()
                Button("Transactions") { selection = .transactions }
                    .buttonStyle(.link).foregroundStyle(ShepherdPalette.accent)
            }
            if state.transactions.isEmpty {
                Text("Import a statement in Transactions to see money coming in and going out.")
                    .foregroundStyle(ShepherdPalette.secondary)
                    .frame(maxWidth: .infinity, minHeight: 170)
            } else {
                HStack(spacing: 18) {
                    Label("Inflow", systemImage: "arrow.down.left")
                        .foregroundStyle(ShepherdPalette.inflow)
                    Label("Outflow", systemImage: "arrow.up.right")
                        .foregroundStyle(ShepherdPalette.accent)
                }
                .font(.subheadline.weight(.medium))
                Chart(state.transactions) { item in
                    BarMark(x: .value("Date", item.postedAt, unit: .day),
                            y: .value("Amount", NSDecimalNumber(decimal: item.amount).doubleValue))
                        .foregroundStyle(item.amount >= 0 ? ShepherdPalette.inflow : ShepherdPalette.accent)
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.notation(.compactName))
                    }
                }
                .frame(height: 175)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 237, alignment: .topLeading)
        .shepherdPanel()
    }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Accounts").font(.title2.weight(.semibold))
            ForEach(state.accounts) { account in
                HStack(spacing: 10) {
                    Image(systemName: account.kind.symbol)
                        .foregroundStyle(ShepherdPalette.secondary)
                        .frame(width: 30, height: 30)
                        .background(ShepherdPalette.canvas, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.name).fontWeight(.medium)
                        Text(account.institution).font(.subheadline).foregroundStyle(ShepherdPalette.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(account.balance.currency).monospacedDigit().fontWeight(.medium)
                        .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                }
                Divider()
            }
            Button { balanceSheet = true } label: {
                Label("Set credit union balance…", systemImage: "plus.circle")
            }
            .buttonStyle(.link)
            .foregroundStyle(ShepherdPalette.accent)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shepherdPanel()
    }
}

private struct BalanceBanner: View {
    let netWorth: Decimal
    let cashFlow: Decimal
    let accountCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Net worth").font(.headline).foregroundStyle(ShepherdPalette.cream)
            Text(netWorth.currency)
                .font(.system(size: 40, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            Spacer(minLength: 12)
            HStack(spacing: 20) {
                metric("Cash flow · all transactions", value: cashFlow.currency)
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 34)
                metric("Accounts", value: accountCount.formatted())
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .padding(.vertical, 24)
        .padding(.leading, 26)
        .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in width * 0.56 }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 202)
        .background(alignment: .trailing) {
            ShepherdArtwork.overlook.resizable().scaledToFit()
                .accessibilityHidden(true)
        }
        .background(Color(red: 0.058, green: 0.078, blue: 0.135))
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.8))
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
        }
    }
}

private extension AccountKind {
    var symbol: String {
        switch self {
        case .checking, .savings: "building.columns"
        case .creditCard: "creditcard"
        case .brokerage, .retirement: "chart.line.uptrend.xyaxis"
        case .loan: "banknote"
        }
    }
}

extension Decimal {
    var currency: String { formatted(.currency(code: Locale.current.currency?.identifier ?? "USD")) }
}
