import SwiftUI

struct DashboardDrillDownSheet: View {
    @Environment(\.dismiss) private var dismiss
    let result: DashboardDrillDownResult
    let onJumpToTransactions: (String) -> Void
    @State private var selected = Set<UUID>()
    @State private var categorizing: CategoryEdit?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: result.title) {
                let visible = selected.intersection(result.rows.map(\.id))
                Button("Set category…") { categorizing = CategoryEdit(transactionIDs: visible) }
                    .buttonStyle(.bordered)
                    .disabled(visible.isEmpty)
                    .help("Select one or more transactions first")
                if let query = result.suggestedSearchQuery {
                    Button("Open in Transactions") {
                        onJumpToTransactions(query)
                    }
                    .buttonStyle(.bordered)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack {
                Text(result.subtitle)
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
                Spacer()
                if let total = result.displayMagnitudeOrNet,
                   let code = result.currencyResolution.singleKnownCode {
                    Text("Total: \(DashboardFormatting.money(total, currencyCode: code))")
                        .font(.headline)
                        .monospacedDigit()
                }
            }

            if result.rows.isEmpty {
                ContentUnavailableView(
                    "No transactions in this slice",
                    systemImage: "tray",
                    description: Text("Try widening the date range or switching the account filter.")
                )
            } else {
                List(result.rows, selection: $selected) { row in
                    HStack(spacing: 12) {
                        Text(row.postedDay.isoString)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ShepherdPalette.secondary)
                            .frame(width: 82, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.transaction.merchant).fontWeight(.medium)
                            Text("\(row.accountName) · \(row.canonicalCategory ?? row.flowKind.rawValue)")
                                .font(.caption)
                                .foregroundStyle(ShepherdPalette.secondary)
                        }
                        Spacer()
                        Text(DashboardFormatting.money(row.transaction.amount, currency: row.currency))
                            .monospacedDigit()
                            .fontWeight(.semibold)
                            .foregroundStyle(row.transaction.amount >= 0 ? ShepherdPalette.inflow : ShepherdPalette.accent)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 460)
        .sheet(item: $categorizing) { CategoryEditorView(edit: $0) }
    }
}

struct DashboardRunwaySheet: View {
    @Environment(\.dismiss) private var dismiss
    let runway: RunwayResult

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Emergency runway details") {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let months = runway.runwayMonthsRounded,
               let cash = runway.eligibleLiquidCash,
               let avg = runway.averageMonthlyEssentialExpenses,
               let currency = runway.currency {
                HStack(spacing: 24) {
                    stat("Runway", value: "\(months.formatted(.number.precision(.fractionLength(0...1)))) months")
                    stat("Eligible liquid cash", value: DashboardFormatting.money(cash, currency: currency))
                    stat("Avg monthly essentials", value: DashboardFormatting.money(avg, currency: currency))
                }
                .shepherdPanel(padding: 14)
            } else if let reason = runway.unavailableReason {
                Label(reason.explanation, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.accent)
                    .shepherdPanel(padding: 14)
            }

            Text("Complete months in window").font(.headline)
            List(runway.monthlyBreakdowns) { month in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(month.month.description).fontWeight(.medium)
                        Text(month.hasCoverage ? "\(month.transactionCount) posted row(s)" : "Missing statement coverage")
                            .font(.caption)
                            .foregroundStyle(month.hasCoverage ? ShepherdPalette.secondary : ShepherdPalette.accent)
                    }
                    Spacer()
                    if let currency = runway.currency {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Essentials: \(DashboardFormatting.money(month.essentialNetExpenses, currency: currency))")
                                .monospacedDigit()
                            if month.essentialRefunds > 0 {
                                Text("Gross \(DashboardFormatting.money(month.essentialGrossExpenses, currency: currency)) − Refund \(DashboardFormatting.money(month.essentialRefunds, currency: currency))")
                                    .font(.caption2)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 160)

            Text("Essential categories: \(runway.essentialCategories.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(ShepherdPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(minWidth: 640, minHeight: 500)
    }

    private func stat(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(ShepherdPalette.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }
}

struct DashboardCoverageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: DashboardReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Coverage & calculation policy") {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            List {
                Section("Accounts in filter") {
                    ForEach(report.overview.recordedNetWorth.coverage.accountStatuses) { status in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(status.name).fontWeight(.medium)
                                Text(status.exclusionReason ?? "\(status.kind.rawValue) · \(status.currency.description) · \(status.observationCount) obs · \(status.transactionCount) tx")
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                            Spacer()
                            Text(status.included ? "Included" : "Excluded")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(status.included ? ShepherdPalette.inflow : ShepherdPalette.secondary)
                        }
                    }
                }

                if !report.balanceExceptions.isEmpty || !report.overview.cashFlow.coverage.warnings.isEmpty {
                    Section("Warnings & exceptions") {
                        let allWarnings = report.balanceExceptions + report.overview.cashFlow.coverage.warnings
                        ForEach(Array(allWarnings.enumerated()), id: \.offset) { _, warning in
                            Label(warning.message, systemImage: warning.severity == .info ? "info.circle" : "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(warning.severity == .info ? ShepherdPalette.secondary : ShepherdPalette.accent)
                        }
                    }
                }

                Section("Active policy choices") {
                    ForEach(report.overview.policyDecisions, id: \.topic) { decision in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(decision.topic).fontWeight(.semibold)
                            Text(decision.choice).font(.callout)
                            Text(decision.rationale).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(22)
        .frame(minWidth: 660, minHeight: 520)
    }
}
