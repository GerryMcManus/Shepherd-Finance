import Charts
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var state: AppState
    @Binding var selection: FinanceSection
    @Binding var transactionQuery: String
    private let referenceNow: Date?
    private let calculationPolicy: FinancialCalculationPolicy

    @State private var dateOption: DashboardDateOption = .currentMonthToDate
    @State private var customStart: Date
    @State private var customEnd: Date
    @State private var accountOption: DashboardAccountOption = .allActive
    @State private var drillDownTarget: DashboardDrillDownTarget?
    @State private var showingRunwayDetails = false
    @State private var showingCoverageDetails = false
    @State private var showingPending = false
    @State private var showingReconciliation = false
    @State private var balanceSheet = false
    @State private var refreshing = false

    init(
        selection: Binding<FinanceSection>,
        transactionQuery: Binding<String> = .constant(""),
        referenceNow: Date? = nil,
        calculationPolicy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) {
        self._selection = selection
        self._transactionQuery = transactionQuery
        self.referenceNow = referenceNow
        self.calculationPolicy = calculationPolicy
        let now = referenceNow ?? Date()
        let cal = calculationPolicy.calendar
        let today = LedgerDay(from: now, in: cal)
        self._customStart = State(initialValue: today.yearMonth.firstDay.startOfDay(in: cal))
        self._customEnd = State(initialValue: today.startOfDay(in: cal))
    }

    private var effectiveNow: Date { referenceNow ?? Date() }

    private var report: DashboardReport {
        let cal = calculationPolicy.calendar
        return DashboardReport.build(
            snapshot: state.financialSnapshot,
            dateOption: dateOption,
            customStart: LedgerDay(from: customStart, in: cal),
            customEnd: LedgerDay(from: customEnd, in: cal),
            accountOption: accountOption,
            asOf: effectiveNow,
            policy: calculationPolicy
        )
    }

    var body: some View {
        let currentReport = report
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(report: currentReport)
                if currentReport.hasAnyData {
                    filterBar(report: currentReport)
                    banner(report: currentReport)
                    exceptionsSection(report: currentReport)
                    kpiCardsSection(report: currentReport)
                    chartsSection(report: currentReport)
                    categorySection(report: currentReport)
                    lowerGridSection(report: currentReport)
                } else {
                    getStarted
                }
            }
            .padding(24)
        }
        .sheet(item: $drillDownTarget) { target in
            DashboardDrillDownSheet(
                result: currentReport.drillDown(for: target),
                onJumpToTransactions: { query in
                    drillDownTarget = nil
                    transactionQuery = query
                    selection = .transactions
                }
            )
        }
        .sheet(isPresented: $showingRunwayDetails) {
            DashboardRunwaySheet(runway: currentReport.overview.emergencyRunway)
        }
        .sheet(isPresented: $showingCoverageDetails) {
            DashboardCoverageSheet(report: currentReport)
        }
        .sheet(isPresented: $showingPending) { PendingView() }
        .sheet(isPresented: $showingReconciliation) { ReconciliationView() }
        .sheet(isPresented: $balanceSheet) { AccountBalanceView() }
    }

    // MARK: - Header & Filters

    private func header(report: DashboardReport) -> some View {
        PageHeader(title: "Dashboard") {
            Button {
                showingCoverageDetails = true
            } label: {
                coveragePill(report.overview.recordedNetWorth.coverage.completeness, flowCompleteness: report.overview.cashFlow.coverage.completeness)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Coverage status")
            .accessibilityHint("Inspect account coverage and calculation policy notes")

            Text(report.scope.label)
                .font(.callout)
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
    }

    private func coveragePill(_ balanceComp: CoverageCompleteness, flowCompleteness: CoverageCompleteness) -> some View {
        let severity: CoverageCompleteness = {
            if balanceComp == .mixedCurrencies || flowCompleteness == .mixedCurrencies { return .mixedCurrencies }
            if balanceComp == .missing || flowCompleteness == .missing { return .missing }
            if balanceComp == .partial || flowCompleteness == .partial { return .partial }
            return .complete
        }()
        let text: String
        let color: Color
        switch severity {
        case .complete:
            text = "No known gaps"
            color = ShepherdPalette.inflow
        case .partial:
            text = "Partial coverage"
            color = .orange
        case .missing:
            text = "Missing coverage"
            color = ShepherdPalette.accent
        case .mixedCurrencies:
            text = "Mixed currencies"
            color = ShepherdPalette.accent
        }
        return Label(text, systemImage: severity == .complete ? "checkmark.seal" : "exclamationmark.triangle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func filterBar(report: DashboardReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    datePickerControl
                    Spacer(minLength: 8)
                    accountPickerControl
                }
                VStack(alignment: .leading, spacing: 10) {
                    datePickerControl
                    accountPickerControl
                }
            }

            if dateOption == .custom {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        DatePicker("From", selection: $customStart, displayedComponents: .date)
                        DatePicker("To", selection: $customEnd, displayedComponents: .date)
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        DatePicker("From", selection: $customStart, displayedComponents: .date)
                        DatePicker("To", selection: $customEnd, displayedComponents: .date)
                    }
                }
                .font(.callout)
            }

            if !report.scope.isValid, let message = report.scope.validationMessage {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.accent)
            } else if report.scope.isPartial, let elapsed = report.scope.elapsedDays, let total = report.scope.totalPeriodDays {
                let compText = report.scope.comparisonScope.map { " · Comparing against \($0.label)" } ?? ""
                Label("Partial period: day \(elapsed) of \(total)\(compText)", systemImage: "calendar.badge.clock")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
        }
        .shepherdPanel(padding: 14)
    }

    private var datePickerControl: some View {
        Picker("Period", selection: $dateOption) {
            ForEach(DashboardDateOption.allCases) { option in
                Text(option.rawValue).tag(option)
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 220, alignment: .leading)
        .accessibilityLabel("Date range preset")
    }

    private var accountPickerControl: some View {
        Picker("Accounts", selection: $accountOption) {
            Text("All active accounts").tag(DashboardAccountOption.allActive)
            Text("All accounts (incl. inactive)").tag(DashboardAccountOption.allIncludingInactive)
            if !state.accounts.isEmpty {
                Divider()
                ForEach(AccountKind.allCases.filter { kind in state.accounts.contains { $0.kind == kind } }, id: \.self) { kind in
                    Text("Kind: \(DashboardAccountOption.kindLabel(kind))").tag(DashboardAccountOption.kind(kind))
                }
                Divider()
                ForEach(state.accounts) { account in
                    Text(account.isActive ? account.name : "\(account.name) (inactive)")
                        .tag(DashboardAccountOption.account(account.id))
                }
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 260, alignment: .leading)
        .accessibilityLabel("Account filter")
    }

    // MARK: - Balance Banner

    private func banner(report: DashboardReport) -> some View {
        let nw = report.overview.recordedNetWorth
        let flow = report.overview.cashFlow.singleCurrencyResult
        let nwValue: String = {
            if let combined = nw.combinedNetWorth, let code = nw.currencyResolution.singleKnownCode {
                return DashboardFormatting.money(combined, currencyCode: code)
            }
            if case .mixed = nw.currencyResolution { return "Mixed currencies" }
            if case .unknown = nw.currencyResolution { return "Unknown currency" }
            return "Unavailable"
        }()

        let surplusText: String = {
            if let flow {
                return DashboardFormatting.money(flow.operatingSurplus, currency: flow.currency)
            }
            if case .mixed = report.overview.cashFlow.currencyResolution { return "Mixed" }
            return "—"
        }()

        let incomeText = flow.map { DashboardFormatting.money($0.income, currency: $0.currency) } ?? "—"
        let netExpenseText = flow.map { DashboardFormatting.money($0.netExpenses, currency: $0.currency) } ?? "—"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recorded net worth · as of \(nw.asOfDay.isoString)")
                        .font(.headline)
                        .foregroundStyle(ShepherdPalette.cream)
                    Text(nwValue)
                        .font(.system(size: 36, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                ShepherdArtwork.overlook
                    .resizable()
                    .scaledToFit()
                    .frame(height: 112)
                    .accessibilityHidden(true)
            }

            if let assets = nw.combinedAssetsTotal, let liabilities = nw.combinedLiabilitiesOwed,
               let code = nw.currencyResolution.singleKnownCode {
                if report.movementsSinceRecordedBalances > 0 {
                    Text("Excludes \(report.movementsSinceRecordedBalances) posted transaction(s) since your last recorded balances. Set new balances to include them.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Assets \(DashboardFormatting.money(assets, currencyCode: code)) · Liabilities \(DashboardFormatting.money(liabilities, currencyCode: code))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.78))
            } else if !nw.byCurrency.isEmpty {
                Text(nw.byCurrency.map { "\($0.currency.description): \(DashboardFormatting.money($0.netWorth, currency: $0.currency))" }.joined(separator: " · "))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    bannerMetric("Operating surplus", value: surplusText)
                    dividerBar
                    bannerMetric("Income", value: incomeText)
                    dividerBar
                    bannerMetric("Net expenses", value: netExpenseText)
                    dividerBar
                    bannerMetric("Accounts", value: nw.accountSnapshots.count.formatted())
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 18) {
                        bannerMetric("Operating surplus", value: surplusText)
                        bannerMetric("Accounts", value: nw.accountSnapshots.count.formatted())
                    }
                    HStack(spacing: 18) {
                        bannerMetric("Income", value: incomeText)
                        bannerMetric("Net expenses", value: netExpenseText)
                    }
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.058, green: 0.078, blue: 0.135))
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    private var dividerBar: some View {
        Rectangle().fill(.white.opacity(0.24)).frame(width: 1, height: 32)
    }

    private func bannerMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.white.opacity(0.78))
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    // MARK: - Balance Exceptions & Unresolved Notices

    @ViewBuilder
    private func exceptionsSection(report: DashboardReport) -> some View {
        let unresolvedCount = report.overview.cashFlow.singleCurrencyResult?.unresolvedTransferCandidateCount ?? 0
        let warnings = report.balanceExceptions.filter { $0.severity != .info }
        let misfiled = report.overview.cashFlow.misfiledDeposits
        if !warnings.isEmpty || unresolvedCount > 0 || misfiled != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Attention & balance exceptions", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .foregroundStyle(ShepherdPalette.accent)
                    Spacer()
                    Button("Set balance…") { balanceSheet = true }
                        .buttonStyle(.bordered)
                    Button("Reconcile") { showingReconciliation = true }
                        .buttonStyle(.bordered)
                    Button("Coverage") { showingCoverageDetails = true }
                        .buttonStyle(.bordered)
                }
                if let misfiled {
                    HStack(alignment: .firstTextBaseline) {
                        Text("• \(misfiled.message)").font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Fix category…") { drillDownTarget = .refunds }.controlSize(.small)
                    }
                }
                ForEach(Array(warnings.prefix(4).enumerated()), id: \.offset) { _, warning in
                    Text("• \(warning.message)")
                        .font(.callout)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
                if warnings.count > 4 {
                    Button("Show all \(warnings.count) notices…") { showingCoverageDetails = true }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                if unresolvedCount > 0, let flow = report.overview.cashFlow.singleCurrencyResult {
                    Button {
                        showingReconciliation = true
                    } label: {
                        Label(
                            "\(unresolvedCount) transfer/card payment candidate(s) awaiting review (outflow impact \(DashboardFormatting.money(flow.unresolvedTransferOutflowImpact, currency: flow.currency)), inflow impact \(DashboardFormatting.money(flow.unresolvedTransferInflowImpact, currency: flow.currency)))",
                            systemImage: "arrow.left.arrow.right.circle"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shepherdPanel(padding: 16)
        }
    }

    // MARK: - KPI Cards

    private func kpiCardsSection(report: DashboardReport) -> some View {
        let columns = [GridItem(.adaptive(minimum: 235, maximum: 500), spacing: 14, alignment: .top)]
        let flow = report.overview.cashFlow.singleCurrencyResult
        let runway = report.overview.emergencyRunway

        return LazyVGrid(columns: columns, spacing: 14) {
            savingsRateCard(report: report, flow: flow, comparison: report.overview.cashFlow.comparison)
            runwayCard(runway: runway)
            transfersMovementCard(flow: flow)
            pendingCard(flow: flow)
        }
    }

    private func savingsRateCard(report: DashboardReport, flow: CashFlowCurrencyResult?, comparison: CashFlowComparisonResult?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Operating savings rate").font(.headline)
            if let flow, let pct = flow.savingsRate.percentage {
                let rounded = FinancialRounding.percentageDisplay(pct)
                Text("\(rounded.formatted(.number.precision(.fractionLength(0...2))))%")
                    .font(.title2.bold())
                    .monospacedDigit()
                    .foregroundStyle(pct < 0 ? ShepherdPalette.accent : ShepherdPalette.inflow)
                Text("Surplus \(DashboardFormatting.money(flow.operatingSurplus, currency: flow.currency)) on \(DashboardFormatting.money(flow.income, currency: flow.currency)) income")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
            } else {
                Text("Unavailable")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ShepherdPalette.secondary)
                Text(flow?.savingsRate.unavailableReason?.explanation ?? report.overview.cashFlow.currencyResolution.explanation ?? "No operating transactions in period.")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let comp = comparison?.netExpenses {
                if let pct = comp.percentChange {
                    let rounded = FinancialRounding.percentageDisplay(pct)
                    Text("Net spend vs prior: \(rounded >= 0 ? "+" : "")\(rounded.formatted(.number.precision(.fractionLength(0...1))))%")
                        .font(.caption2)
                        .foregroundStyle(ShepherdPalette.secondary)
                } else if let note = comp.baselineZeroExplanation {
                    Text(note).font(.caption2).foregroundStyle(ShepherdPalette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .shepherdPanel(padding: 16)
    }

    private func runwayCard(runway: RunwayResult) -> some View {
        Button {
            showingRunwayDetails = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Emergency runway").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(ShepherdPalette.secondary)
                }
                if let months = runway.runwayMonthsRounded, let cash = runway.eligibleLiquidCash,
                   let avg = runway.averageMonthlyEssentialExpenses, let currency = runway.currency {
                    Text("\(months.formatted(.number.precision(.fractionLength(0...1)))) months")
                        .font(.title2.bold())
                        .monospacedDigit()
                        .foregroundStyle(ShepherdPalette.inflow)
                    Text("\(DashboardFormatting.money(cash, currency: currency)) liquid ÷ \(DashboardFormatting.money(avg, currency: currency))/mo essentials")
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                } else {
                    Text("Unavailable")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ShepherdPalette.secondary)
                    Text(runway.unavailableReason?.explanation ?? "Insufficient data.")
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Window: \(runway.windowMonths.map(\.description).joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
            .contentShape(Rectangle())
            .shepherdPanel(padding: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Emergency runway details")
        .accessibilityHint("Inspect eligible liquid accounts, essential categories, and monthly window")
    }

    private func transfersMovementCard(flow: CashFlowCurrencyResult?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transfers & posted movement").font(.headline)
                Spacer()
                Button("Inspect") { drillDownTarget = .allPosted }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            if let flow {
                Text("Net movement \(DashboardFormatting.money(flow.postedMovement.totalNetMovement, currency: flow.currency))")
                    .font(.title3.bold())
                    .monospacedDigit()
                Button {
                    drillDownTarget = .transfers
                } label: {
                    Text("Transfers: out \(DashboardFormatting.money(flow.postedMovement.transferOutflows, currency: flow.currency)), in \(DashboardFormatting.money(flow.postedMovement.transferInflows, currency: flow.currency))")
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
                .buttonStyle(.plain)
                if flow.postedMovement.financingInflows > 0 || flow.postedMovement.financingOutflows > 0 ||
                    flow.postedMovement.assetTradeInflows > 0 || flow.postedMovement.assetTradeOutflows > 0 {
                    Text("Financing net \(DashboardFormatting.money(flow.postedMovement.financingNet, currency: flow.currency)) · Trades net \(DashboardFormatting.money(flow.postedMovement.assetTradeNet, currency: flow.currency))")
                        .font(.caption2)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
            } else {
                Text("—").font(.title3)
                Text("Select a single currency scope to view combined posted movement.").font(.caption).foregroundStyle(ShepherdPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .shepherdPanel(padding: 16)
    }

    private func pendingCard(flow: CashFlowCurrencyResult?) -> some View {
        Button {
            showingPending = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Pending items").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(ShepherdPalette.secondary)
                }
                if let flow {
                    Text(DashboardFormatting.money(flow.pending.pendingOutflows, currency: flow.currency))
                        .font(.title2.bold())
                        .monospacedDigit()
                        .foregroundStyle(flow.pending.pendingOutflows > 0 ? ShepherdPalette.accent : ShepherdPalette.ink)
                    Text("\(flow.pending.pendingCount) open · Gross spend incl. pending: \(DashboardFormatting.money(flow.grossSpendingIncludingPending, currency: flow.currency))")
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                    if flow.pending.stalePendingCount > 0 {
                        Text("\(flow.pending.stalePendingCount) pending item(s) 14+ days old")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("\(state.pending.count) open")
                        .font(.title3.weight(.semibold))
                    Text("Excluded from posted cash flow and net worth.")
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
            .contentShape(Rectangle())
            .shepherdPanel(padding: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pending transactions")
        .accessibilityHint("Review or dismiss open pending items")
    }

    // MARK: - Charts

    private func chartsSection(report: DashboardReport) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                monthlyIncomeExpensePanel(report: report)
                historicalNetWorthPanel(report: report)
            }
            VStack(alignment: .leading, spacing: 18) {
                monthlyIncomeExpensePanel(report: report)
                historicalNetWorthPanel(report: report)
            }
        }
    }

    private func monthlyIncomeExpensePanel(report: DashboardReport) -> some View {
        struct BarPoint: Identifiable {
            let id: String
            let monthLabel: String
            let series: String
            let amount: Double
        }
        let validMonths = report.monthlySeries.filter { !$0.hasMixedCurrencies && $0.transactionCount > 0 }
        let bars: [BarPoint] = validMonths.flatMap { point in
            [
                BarPoint(id: "\(point.month.description)-in", monthLabel: point.isPartial ? "\(point.label)*" : point.label, series: "Income", amount: point.income.number),
                BarPoint(id: "\(point.month.description)-out", monthLabel: point.isPartial ? "\(point.label)*" : point.label, series: "Net expenses", amount: point.netExpenses.number)
            ]
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Monthly income vs. expenses").font(.title3.weight(.semibold))
                Spacer()
                if let flow = report.overview.cashFlow.singleCurrencyResult {
                    Button("Income \(DashboardFormatting.money(flow.income, currency: flow.currency))") {
                        drillDownTarget = .income
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            if bars.isEmpty {
                Text(report.monthlySeriesNote ?? "Import posted transactions to compare monthly income and net expenses.")
                    .foregroundStyle(ShepherdPalette.secondary)
                    .frame(maxWidth: .infinity, minHeight: 170, alignment: .center)
            } else {
                HStack(spacing: 16) {
                    Label("Income", systemImage: "square.fill").foregroundStyle(ShepherdPalette.inflow)
                    Label("Net expenses", systemImage: "square.fill").foregroundStyle(ShepherdPalette.accent)
                    if validMonths.contains(where: \.isPartial) {
                        Text("* partial month").foregroundStyle(ShepherdPalette.secondary)
                    }
                }
                .font(.caption)
                Chart(bars) { item in
                    BarMark(
                        x: .value("Month", item.monthLabel),
                        y: .value("Amount", item.amount)
                    )
                    .foregroundStyle(by: .value("Series", item.series))
                    .position(by: .value("Series", item.series))
                }
                .chartForegroundStyleScale([
                    "Income": ShepherdPalette.inflow,
                    "Net expenses": ShepherdPalette.accent
                ])
                .chartLegend(.hidden)
                .frame(height: 175)

                if let flow = report.overview.cashFlow.singleCurrencyResult {
                    HStack(spacing: 14) {
                        Button("Gross purchases: \(DashboardFormatting.money(flow.grossExpenses, currency: flow.currency))") {
                            drillDownTarget = .grossExpenses
                        }
                        .buttonStyle(.link)
                        if flow.identifiedRefunds > 0 {
                            Button("Refunds: \(DashboardFormatting.money(flow.identifiedRefunds, currency: flow.currency))") {
                                drillDownTarget = .refunds
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
        .shepherdPanel()
    }

    private func historicalNetWorthPanel(report: DashboardReport) -> some View {
        let points = report.plottedHistoricalPoints
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Historical net worth").font(.title3.weight(.semibold))
                Spacer()
                Button("Add observation") { showingReconciliation = true }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            if points.count < 2 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(report.historicalSeriesNote ?? "Record at least two dated balance observations to chart net worth over time.")
                        .font(.callout)
                        .foregroundStyle(ShepherdPalette.secondary)
                    if let sole = points.first, let nw = sole.combinedNetWorth,
                       let code = sole.currencyResolution.singleKnownCode {
                        Text("Known point on \(sole.day.isoString): \(DashboardFormatting.money(nw, currencyCode: code))\(sole.isComplete ? "" : " (partial: \(sole.missingAccountIDs.count) account(s) missing)")")
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 175, alignment: .leading)
            } else {
                HStack(spacing: 14) {
                    Label("Complete", systemImage: "circle.fill").foregroundStyle(ShepherdPalette.inflow)
                    Label("Partial (missing earlier accounts)", systemImage: "circle").foregroundStyle(.orange)
                }
                .font(.caption)

                Chart(points) { point in
                    let date = point.day.startOfDay(in: calculationPolicy.calendar)
                    let value = (point.combinedNetWorth ?? 0).number
                    LineMark(
                        x: .value("Date", date),
                        y: .value("Net worth", value)
                    )
                    .foregroundStyle(ShepherdPalette.inflow)
                    PointMark(
                        x: .value("Date", date),
                        y: .value("Net worth", value)
                    )
                    .foregroundStyle(point.isComplete ? ShepherdPalette.inflow : .orange)
                }
                .frame(height: 175)

                if let note = report.historicalSeriesNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
        .shepherdPanel()
    }

    // MARK: - Category Breakdown

    private func categorySection(report: DashboardReport) -> some View {
        let flow = report.overview.cashFlow.singleCurrencyResult
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Category breakdown").font(.title3.weight(.semibold))
                Spacer()
                Text(report.scope.label).font(.caption).foregroundStyle(ShepherdPalette.secondary)
            }
            if let flow {
                if flow.categoryTotals.isEmpty && flow.unclassified.outflowCount == 0 && flow.unclassified.inflowCount == 0 {
                    Text("No household expenses or unclassified flows recorded in \(report.scope.label).")
                        .foregroundStyle(ShepherdPalette.secondary)
                        .font(.callout)
                } else {
                    ForEach(flow.categoryTotals) { cat in
                        Button {
                            drillDownTarget = .category(cat.category)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(cat.category).fontWeight(.medium)
                                        if cat.isEssential {
                                            Text("Essential")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(ShepherdPalette.inflow.opacity(0.14), in: Capsule())
                                                .foregroundStyle(ShepherdPalette.inflow)
                                        }
                                    }
                                    let detail: String = {
                                        if cat.refunds > 0 {
                                            return "\(cat.transactionCount) row(s) · Gross \(DashboardFormatting.money(cat.grossExpenses, currency: flow.currency)) − Refund \(DashboardFormatting.money(cat.refunds, currency: flow.currency))"
                                        }
                                        return "\(cat.transactionCount) row(s)"
                                    }()
                                    Text(detail).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                                }
                                Spacer()
                                Text(DashboardFormatting.money(cat.netExpenses, currency: flow.currency))
                                    .monospacedDigit()
                                    .fontWeight(.semibold)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(cat.category) net expenses \(DashboardFormatting.money(cat.netExpenses, currency: flow.currency))")
                        .accessibilityHint("Inspect matching transactions")
                        Divider()
                    }

                    if flow.unclassified.outflowCount > 0 || flow.unclassified.inflowCount > 0 {
                        Button {
                            drillDownTarget = .unclassified
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Unclassified (excluded from classified totals)").fontWeight(.medium).foregroundStyle(.orange)
                                    Text("\(flow.unclassified.outflowCount) outflow(s) (\(DashboardFormatting.money(flow.unclassified.outflows, currency: flow.currency))) · \(flow.unclassified.inflowCount) inflow(s) (\(DashboardFormatting.money(flow.unclassified.inflows, currency: flow.currency)))")
                                        .font(.caption)
                                        .foregroundStyle(ShepherdPalette.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Unclassified transactions")
                    }
                }
            } else {
                Text(report.overview.cashFlow.currencyResolution.explanation ?? "Select a single currency scope to view category totals.")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shepherdPanel()
    }

    // MARK: - Portfolio & Accounts

    private func lowerGridSection(report: DashboardReport) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                portfolioCard(report: report)
                accountsPanel(report: report)
            }
            VStack(alignment: .leading, spacing: 18) {
                portfolioCard(report: report)
                accountsPanel(report: report)
            }
        }
    }

    private func portfolioCard(report: DashboardReport) -> some View {
        let port = report.overview.portfolio
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Portfolio").font(.title3.weight(.semibold))
                Spacer()
                Button("Open Portfolio") { selection = .portfolio }
                    .buttonStyle(.link)
                    .foregroundStyle(ShepherdPalette.accent)
            }
            if port.investmentAccounts.isEmpty && port.totalPositionCount == 0 {
                Text("Import brokerage positions to track recorded snapshot values, market quotes, and trade returns separately from household cash flow.")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
            } else {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Recorded balance").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                        Text(port.recordedAccountBalancesTotal.usd).font(.headline).monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Quote estimate").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                        Text(port.currentEstimatedHoldingsTotal.usd).font(.headline).monospacedDigit()
                    }
                    if let gain = port.unrealizedGain {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Unrealized gain").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                            Text(gain.usd).font(.headline).monospacedDigit()
                                .foregroundStyle(gain >= 0 ? ShepherdPalette.inflow : ShepherdPalette.accent)
                        }
                    }
                }
                Text("\(port.quotedPositionCount) of \(port.totalPositionCount) position(s) using market quotes · \(port.pendingTradesExcludedNote)")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                if let xirr = port.actualTradesXIRR {
                    Text("Trade-weighted XIRR: \((xirr * 100).formatted(.number.precision(.fractionLength(2))))%")
                        .font(.caption.weight(.medium))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shepherdPanel()
    }

    private func accountsPanel(report: DashboardReport) -> some View {
        let snapshots = report.overview.recordedNetWorth.accountSnapshots
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Accounts (\(snapshots.count))").font(.title3.weight(.semibold))
                Spacer()
                Button { balanceSheet = true } label: {
                    Label("Set balance…", systemImage: "plus.circle")
                }
                .buttonStyle(.link)
                .foregroundStyle(ShepherdPalette.accent)
            }
            if snapshots.isEmpty {
                Text("No accounts match the active filter.")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
            } else {
                ForEach(snapshots) { snap in
                    Button {
                        drillDownTarget = .account(snap.accountID)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: snap.accountKind.symbol)
                                .foregroundStyle(ShepherdPalette.secondary)
                                .frame(width: 28, height: 28)
                                .background(ShepherdPalette.canvas, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(snap.accountName).fontWeight(.medium)
                                    if !snap.isActiveOnDate {
                                        Text("Inactive").font(.caption2).foregroundStyle(ShepherdPalette.secondary)
                                    }
                                    if snap.isOverpayment {
                                        Text("Overpayment").font(.caption2).foregroundStyle(ShepherdPalette.inflow)
                                    }
                                    if snap.isStale {
                                        Text("Stale").font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                                Text(accountSourceLabel(snap))
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                            Spacer(minLength: 0)
                            if let bal = snap.signedBalance {
                                Text(DashboardFormatting.money(bal, currency: snap.currency))
                                    .monospacedDigit()
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            } else {
                                Text(snap.source == .unknownSign ? "Unknown sign" : "Missing")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ShepherdPalette.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(snap.accountName) balance")
                    .accessibilityHint("Inspect period transactions for \(snap.accountName)")
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shepherdPanel()
    }

    private func accountSourceLabel(_ snap: AccountBalanceSnapshot) -> String {
        switch snap.source {
        case .observed:
            return "Observed \(snap.observationDate?.isoString ?? "")"
        case .derivedFromMovements:
            return "Derived from \(snap.observationDate?.isoString ?? "")"
        case .carriedForward:
            return "Carried forward from \(snap.observationDate?.isoString ?? "")"
        case .accountFallback:
            return "Stored account balance (unverified snapshot)"
        case .missing:
            return "Missing balance observation"
        case .unknownSign:
            return "Unknown sign convention"
        }
    }

    // MARK: - Empty State

    private var getStarted: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get started").font(.title2.weight(.semibold))
            shortcut("Transactions", detail: "Import a bank or brokerage statement.",
                     icon: "doc.badge.plus") { selection = .transactions }
            Divider()
            shortcut("Account balance", detail: "Enter a checking or savings balance.",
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
}

enum DashboardFormatting {
    static func money(_ value: Decimal, currency: CurrencyUnit) -> String {
        switch currency {
        case .code(let code):
            return money(value, currencyCode: code)
        case .unknown:
            return "\(FinancialRounding.currencyDisplay(value)) (unknown currency)"
        }
    }

    static func money(_ value: Decimal, currencyCode: String) -> String {
        value.formatted(.currency(code: currencyCode))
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
