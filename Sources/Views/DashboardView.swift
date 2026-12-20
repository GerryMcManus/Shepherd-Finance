import SwiftUI
import Charts

struct DashboardView: View {
    @EnvironmentObject var state: AppState
    @State private var balanceSheet = false
    var netWorth: Decimal { state.accounts.reduce(0) { $0 + $1.balance } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 12) {
                        ShepherdMark(size: 62)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SHEPHERD FINANCE")
                                .font(.caption.weight(.bold))
                                .tracking(1.6)
                                .foregroundStyle(Color.accentColor)
                            Text("Dashboard")
                                .font(.system(size: 30, weight: .semibold, design: .serif))
                        }
                    }
                    HStack {
                        MetricCard(title: "Net worth", value: netWorth.currency)
                        MetricCard(title: "Cash flow (all transactions)",
                                   value: state.transactions.reduce(Decimal.zero) { $0 + $1.amount }.currency)
                        MetricCard(title: "Accounts", value: "\(state.accounts.count)")
                    }
                    HStack {
                        Text("Accounts").font(.title2.bold())
                        Spacer()
                        Button("Set Credit union balance…") { balanceSheet = true }
                    }
                    ForEach(state.accounts) { account in
                        HStack {
                            Text(account.name)
                            Text(account.institution).foregroundStyle(.secondary)
                            Spacer()
                            Text(account.balance.currency).monospacedDigit()
                        }
                    }
                    Chart(state.transactions) {
                        BarMark(x: .value("Date", $0.postedAt, unit: .day),
                                y: .value("Amount", NSDecimalNumber(decimal: $0.amount).doubleValue))
                            .foregroundStyle($0.amount >= 0 ? Color.green : Color.accentColor)
                    }
                    .frame(height: 260)
                }
                .padding()
            }
            .toolbar { Button("Refresh") { Task { await state.refresh() } } }
            .sheet(isPresented: $balanceSheet) { CreditUnionBalanceView() }
        }
    }
}

struct MetricCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

extension Decimal {
    var currency: String { formatted(.currency(code: Locale.current.currency?.identifier ?? "USD")) }
}
