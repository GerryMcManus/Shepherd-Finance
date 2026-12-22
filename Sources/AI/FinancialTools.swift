import Foundation

enum FinancialToolName: String, Codable, CaseIterable, Sendable {
    case overview, balances, transactions, spending, runway, portfolio
    case compareSpending = "compare_spending"
    case oneOffs = "one_offs"
    case typical
    case goals
    case scenario = "goal_scenario"
    case growth = "growth_odds"
    case afford = "affordability"

    var title: String {
        switch self {
        case .overview: "Overview"
        case .balances: "Recorded balances"
        case .transactions: "Transaction search"
        case .spending: "Income and spending"
        case .compareSpending: "Period comparison"
        case .oneOffs: "One-off purchases"
        case .typical: "Typical month"
        case .runway: "Emergency runway"
        case .portfolio: "Portfolio"
        case .goals: "Goals"
        case .scenario: "Goal projection"
        case .growth: "Growth odds"
        case .afford: "Affordability"
        }
    }
}

/// A read the app can perform. Nothing here grants access. `ReviewPolicy` decides that.
struct FinancialToolRequest: Codable, Equatable, Sendable {
    enum Measure: String, Codable, Sendable { case spending, income, surplus, savingsRate }
    enum Grouping: String, Codable, Sendable { case category, merchant, month }
    enum Order: String, Codable, Sendable { case recent, largest }

    var tool: FinancialToolName
    var period: LedgerDatePreset?
    var baseline: LedgerDatePreset?
    var category: String?
    var merchant: String?
    var accountIDs: Set<UUID>?
    var measure: Measure = .spending
    var grouping: Grouping = .category
    var order: Order = .recent
    /// The saved goal to read, and values to try in place of its own. Trying a value never saves it.
    var goalID: UUID?
    var goalChanges: GoalChanges?
    /// Set only from the user’s own words or the Growth odds screen.
    var growth: GrowthRequest?
    /// Set only from the user’s own words, a saved goal or the Goals screen.
    var afford: AffordRequest?
}

/// The days a figure covers, so a number can't be quoted for another month.
struct LedgerDaySpan: Codable, Equatable, Sendable {
    var start: LedgerDay
    var end: LedgerDay

    init(_ start: LedgerDay, _ end: LedgerDay) { self.start = start; self.end = end }
    init?(_ scope: LedgerDateScope) {
        guard let start = scope.startDay, let end = scope.endDay else { return nil }
        self.init(start, end)
    }
}

struct ToolFigure: Codable, Equatable, Sendable {
    enum Unit: Codable, Equatable, Sendable {
        case money(String), percent, months, ratio
        case count(String)
    }
    /// How the value came to be, so an estimate is never shown as a recorded amount.
    enum Basis: String, Codable, Sendable { case posted, pending, recorded, calculated, estimated, modeled }

    var label: String
    var value: Decimal
    var unit: Unit
    var basis: Basis
    /// Words that refer to this figure in a sentence, used to check the model's prose.
    var subjects: [String] = []
    /// A row in a breakdown, not one of the main results.
    var isDetail = false
    var isChange = false
    var span: LedgerDaySpan?

    func covering(_ span: LedgerDaySpan?) -> ToolFigure {
        var copy = self
        copy.span = span
        return copy
    }

    var display: String {
        switch unit {
        case .money(let code): basis == .modeled ? ToolFormat.modeled(value, code) : ToolFormat.money(value, code)
        case .percent: "\(FinancialRounding.percentageDisplay(value))%"
        case .months: "\(FinancialRounding.runwayMonthsDisplay(value)) months"
        case .ratio: "\(FinancialRounding.round(value, scale: 2, mode: .plain))"
        case .count(let noun): ToolFormat.count(value, noun)
        }
    }
}

struct ToolEvidence: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = ToolEvidence.currentVersion
    var tool: FinancialToolName
    /// The result in plain words, written by the app and never by the model.
    var headline: String
    var period: String
    var accounts: String
    var asOf: String
    var retrievedAt: Date
    var ledgerRevision: Int64
    var completeness: CoverageCompleteness
    var hasStaleInputs = false
    var calculation: String
    var figures: [ToolFigure] = []
    var notes: [String] = []
    /// Set when one side of a comparison has nothing posted, so the change may only be a missing statement.
    var hasEmptyPeriod: Bool?
    /// A problem in the records that distorts the result, such as pay filed as spending.
    var dataProblem: String?
    /// Shares and differences the app worked out for a reply. The model never calculates its own.
    var derived: [ToolFigure]?
    /// The read behind this result, so a report can repeat it. Nil in answers saved before reports existed.
    var request: FinancialToolRequest?
    /// Set when saved goals were read, so an answer goes out of date when a goal changes.
    var goalsRevision: Int64?

    var allFigures: [ToolFigure] { figures + (derived ?? []) }

    func isCurrent(goalsRevision current: Int64?) -> Bool {
        guard let goalsRevision, let current else { return true }
        return goalsRevision == current
    }
}

/// Calculations a person would expect in conversation, done here because the model may not do them.
enum DerivedFigures {
    static func add(to evidence: [ToolEvidence], requests: [FinancialToolRequest?]) -> [ToolEvidence] {
        var output = evidence
        for index in output.indices {
            var found = output[index].tool == .spending ? shares(output[index]) : []
            guard let request = requests.indices.contains(index) ? requests[index] : nil else {
                output[index].derived = found.isEmpty ? nil : found
                continue
            }
            for earlier in 0..<index where requests.indices.contains(earlier) && found.count < 9 {
                guard let other = requests[earlier] else { continue }
                found += difference(output[index], request, output[earlier], other) + between(output[index], request, output[earlier], other)
            }
            output[index].derived = found.isEmpty ? nil : found
        }
        return output
    }

    private static func total(_ evidence: ToolEvidence) -> ToolFigure? {
        evidence.figures.first { $0.label == "Spending, net of refunds" }
    }

    private static func shares(_ evidence: ToolEvidence) -> [ToolFigure] {
        guard let total = total(evidence), total.value > 0 else { return [] }
        return evidence.figures.filter { $0.isDetail && $0.unit == total.unit && $0.value > 0 && $0.value <= total.value }
            .sorted { $0.value > $1.value }.prefix(3).map {
                ToolFigure(label: "\($0.label), share of spending", value: $0.value / total.value * 100, unit: .percent, basis: .calculated,
                           subjects: $0.subjects, isDetail: true, span: total.span)
            }
    }

    /// Two categories over the same dates: how far apart they are, and what they come to together.
    private static func between(_ one: ToolEvidence, _ first: FinancialToolRequest, _ two: ToolEvidence, _ second: FinancialToolRequest) -> [ToolFigure] {
        guard first.tool == .spending, second.tool == .spending, first.measure == .spending, second.measure == .spending,
              first.grouping != .month, second.grouping != .month, first.merchant == nil, second.merchant == nil, first.accountIDs == second.accountIDs,
              let left = first.category, let right = second.category, left != right,
              let a = total(one), let b = total(two), a.unit == b.unit, let span = a.span, span == b.span else { return [] }
        return [
            ToolFigure(label: "\(left) compared with \(right)", value: a.value - b.value, unit: a.unit, basis: .calculated, subjects: [left], isChange: true, span: span),
            ToolFigure(label: "\(right) compared with \(left)", value: b.value - a.value, unit: a.unit, basis: .calculated, subjects: [right], isChange: true, span: span),
            ToolFigure(label: "\(right) and \(left) together", value: a.value + b.value, unit: a.unit, basis: .calculated,
                       subjects: ["together", "combined", "altogether", "both", "total"], span: span)
        ]
    }

    /// Only two totals of the same thing over separate dates have a meaningful gap.
    private static func difference(_ one: ToolEvidence, _ first: FinancialToolRequest, _ two: ToolEvidence, _ second: FinancialToolRequest) -> [ToolFigure] {
        guard first.tool == .spending, second.tool == .spending, first.measure == .spending, second.measure == .spending,
              first.grouping != .month, second.grouping != .month,
              first.category == second.category, first.merchant == second.merchant, first.accountIDs == second.accountIDs,
              let a = total(one), let b = total(two), a.unit == b.unit, let left = a.span, let right = b.span,
              left.end < right.start || right.end < left.start else { return [] }
        let (later, earlier, laterName, earlierName) = left.start > right.start ? (a, b, one.period, two.period) : (b, a, two.period, one.period)
        let delta = PeriodComparisonMetricDelta.between(current: later.value, baseline: earlier.value, metricName: "spending", baselineLabel: earlierName)
        var figures = [ToolFigure(label: "Change from \(earlierName) to \(laterName)", value: delta.difference, unit: a.unit, basis: .calculated,
                                  subjects: a.subjects, isChange: true)]
        if let percent = delta.percentChange {
            figures.append(ToolFigure(label: "Percent change from \(earlierName) to \(laterName)", value: percent, unit: .percent, basis: .calculated,
                                      subjects: a.subjects, isChange: true))
        }
        return figures
    }
}

struct ToolSupport: Sendable {
    struct Position: Sendable {
        var symbol, name, account: String
        var value: Decimal?
        var priced: LedgerDay?
    }

    var transactions: [ClassifiedTransaction] = []
    var balances: [AccountBalanceSnapshot] = []
    var positions: [Position] = []
    var goal: GoalComparison?
    var growth: GrowthComparison?
    var afford: Affordability?
}

struct ToolResult: Sendable {
    var evidence: ToolEvidence
    var rows: [[String: String]] = []
    var totalRows = 0
    /// Every record behind the result, typed and not shortened. Reports are built from these.
    var support = ToolSupport()
    var truncated: Bool { rows.count < totalRows }
}

/// A ledger snapshot with the revision it belongs to.
struct LedgerSnapshotRead: Sendable {
    var snapshot: FinancialLedgerSnapshot
    var revision: Int64
}

struct FinancialToolbox: Sendable {
    var load: @Sendable () async throws -> LedgerSnapshotRead
    var policy = FinancialCalculationPolicy()
    var clock: @Sendable () -> Date = { Date() }
    /// Reads only the revision. Without it, the whole snapshot is read again to compare revisions.
    var revision: (@Sendable () async throws -> Int64)?
    var goalsRevision: (@Sendable () async throws -> Int64)?

    /// Nil when this toolbox can’t tell, which leaves saved answers as they are.
    func currentGoalsRevision() async throws -> Int64? { try await goalsRevision?() }

    func currentRevision() async throws -> Int64 {
        if let revision { return try await revision() }
        return try await load().revision
    }

    static let live = FinancialToolbox(load: { try await DatabaseManager.shared.readLedgerSnapshot() },
                                       revision: { try await DatabaseManager.shared.fetchLedgerRevision() },
                                       goalsRevision: { try await DatabaseManager.shared.goalsRevision() })
}

enum ToolFormat {
    static func money(_ value: Decimal, _ code: String) -> String { value.formatted(.currency(code: code)) }
    /// Whole amounts drop the cents, because a projection isn’t that exact.
    static func modeled(_ value: Decimal, _ code: String) -> String {
        FinancialRounding.round(value, scale: 0, mode: .plain) == value ? value.formatted(.currency(code: code).precision(.fractionLength(0))) : money(value, code)
    }
    /// Short axis labels, such as $1.2M.
    static func compact(_ amount: Double, _ code: String) -> String {
        let (scale, suffix): (Double, String) = abs(amount) >= 1_000_000_000 ? (1e9, "B") : abs(amount) >= 1_000_000 ? (1e6, "M") : abs(amount) >= 1_000 ? (1e3, "K") : (1, "")
        return Decimal(amount / scale).formatted(.currency(code: code).precision(.fractionLength(0...1))) + suffix
    }
    static func count(_ value: Decimal, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }
    static func list(_ names: [String], limit: Int = 4) -> String {
        guard names.count > limit else { return names.formatted(.list(type: .and)) }
        return names.prefix(limit).joined(separator: ", ") + " and \(names.count - limit) more"
    }
}

/// Runs one typed read through the same services the dashboard uses.
struct FinancialToolRunner {
    static let rowLimit = 100

    let read: LedgerSnapshotRead
    let policy: FinancialCalculationPolicy
    let now: Date

    var snapshot: FinancialLedgerSnapshot { read.snapshot }
    var today: LedgerDay { LedgerDay(from: now, in: policy.calendar) }

    func run(_ request: FinancialToolRequest) -> ToolResult {
        switch request.tool {
        case .overview: overview(request)
        case .balances: balances(request)
        case .transactions: transactions(request)
        case .spending: spending(request)
        case .compareSpending: comparison(request)
        case .oneOffs: oneOffs(request)
        case .typical: typical(request)
        case .runway: runway(request)
        case .portfolio: portfolio(request)
        case .goals: goals(request)
        case .scenario: scenario(request)
        case .growth: growth(request)
        case .afford: afford(request)
        }
    }

    // MARK: Scope

    private func balanceFilter(_ request: FinancialToolRequest) -> FinancialAccountFilter {
        request.accountIDs.map { FinancialAccountFilter(accountIDs: $0, includeInactive: true) } ?? .allActive
    }

    private func flowFilter(_ request: FinancialToolRequest) -> FinancialAccountFilter {
        FinancialAccountFilter(accountIDs: request.accountIDs, includeInactive: true)
    }

    func resolve(_ preset: LedgerDatePreset) -> LedgerDateScope {
        let bounds = snapshot.dataDayBounds(policy: policy)
        return LedgerCalendar.resolveScope(preset, asOf: now, calendar: policy.calendar,
                                           earliestDataDay: bounds.earliest, latestDataDay: bounds.latest)
    }

    private func accountsLabel(_ request: FinancialToolRequest) -> String {
        guard let ids = request.accountIDs else { return "All accounts" }
        return ToolFormat.list(snapshot.accounts.filter { ids.contains($0.id) }.map(\.name).sorted())
    }

    func evidence(
        _ request: FinancialToolRequest, headline: String, period: String,
        completeness: CoverageCompleteness, calculation: String
    ) -> ToolEvidence {
        ToolEvidence(
            tool: request.tool, headline: headline, period: period, accounts: accountsLabel(request),
            asOf: today.isoString, retrievedAt: now, ledgerRevision: read.revision,
            completeness: completeness, calculation: calculation, request: request
        )
    }

    private func percent(_ delta: PeriodComparisonMetricDelta) -> String {
        delta.percentChange.map { " (\(FinancialRounding.percentageDisplay(abs($0)))%)" } ?? ""
    }

    // MARK: Balances

    private func balanceNotes(_ result: RecordedNetWorthResult) -> [String] {
        let rows = result.accountSnapshots
        var notes: [String] = []
        let undated = rows.filter { $0.source == .accountFallback }.map(\.accountName)
        if !undated.isEmpty {
            notes.append("\(ToolFormat.list(undated)): the saved balance has no date, so it may be out of date.")
        }
        for row in rows where row.isStale {
            notes.append("\(row.accountName)’s balance is from \(row.observationDate?.isoString ?? "an earlier date").")
        }
        for row in rows where row.source == .observed && row.unverifiedMovementsAfterObservationCount > 0 {
            let count = ToolFormat.count(Decimal(row.unverifiedMovementsAfterObservationCount), "transaction")
            notes.append("\(row.accountName): \(count) posted after its last recorded balance.")
        }
        let missing = rows.filter { $0.source == .missing }.map(\.accountName)
        if !missing.isEmpty { notes.append("\(ToolFormat.list(missing)): no balance is recorded.") }
        let unknown = rows.filter { $0.source == .unknownSign }.map(\.accountName)
        if !unknown.isEmpty { notes.append("\(ToolFormat.list(unknown)): Shepherd can’t tell whether the balance is owed.") }
        if let message = result.currencyResolution.explanation { notes.append(message) }
        return notes
    }

    private func stale(_ result: RecordedNetWorthResult) -> Bool {
        result.accountSnapshots.contains { $0.isStale || $0.source == .accountFallback }
    }

    private func balanceFigure(_ row: AccountBalanceSnapshot) -> ToolFigure? {
        guard let value = row.signedBalance, case .code(let code) = row.currency else { return nil }
        let owes = (row.accountKind == .creditCard || row.accountKind == .loan) && value < 0
        return ToolFigure(label: owes ? "\(row.accountName) (owed)" : row.accountName, value: owes ? -value : value,
                          unit: .money(code), basis: .recorded, subjects: [row.accountName], isDetail: true)
            .covering(row.observationDate.map { LedgerDaySpan($0, $0) })
    }

    private func balances(_ request: FinancialToolRequest) -> ToolResult {
        let result = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: now, filter: balanceFilter(request), policy: policy)
        let figures = result.accountSnapshots.compactMap(balanceFigure)
        var headline: String
        if result.accountSnapshots.isEmpty {
            headline = "There are no matching accounts with a balance."
        } else if result.accountSnapshots.count == 1, let row = result.accountSnapshots.first {
            if let figure = figures.first {
                headline = figure.label.hasSuffix("(owed)")
                    ? "You owe \(figure.display) on \(row.accountName)"
                    : "\(row.accountName) has a recorded balance of \(figure.display)"
                headline += row.observationDate.map { ", as of \($0.isoString)." } ?? "."
            } else {
                headline = "No usable balance is recorded for \(row.accountName)."
            }
        } else if let assets = result.combinedAssetsTotal, let owed = result.combinedLiabilitiesOwed,
                  let net = result.combinedNetWorth, let code = result.currencyResolution.singleKnownCode {
            headline = "Your \(result.accountSnapshots.count) accounts hold \(ToolFormat.money(assets, code))"
            headline += owed == 0 ? "." : " and you owe \(ToolFormat.money(owed, code)), leaving \(ToolFormat.money(net, code))."
        } else {
            headline = "These balances can’t be added together. Each account is listed separately."
        }
        var output = evidence(
            request, headline: headline, period: "Latest recorded balances", completeness: result.coverage.completeness,
            calculation: "The latest recorded balance of each account. Amounts owed are subtracted once. Holdings are not added on top."
        )
        if figures.count > 1, let code = result.currencyResolution.singleKnownCode {
            output.figures = netWorthFigures(result, code: code)
        }
        output.figures += figures
        output.notes = balanceNotes(result)
        output.hasStaleInputs = stale(result)
        let rows = result.accountSnapshots.map { row in
            ["Account": row.accountName,
             "Balance": balanceFigure(row)?.display ?? "Unavailable",
             "Recorded": row.observationDate?.isoString ?? "No date"]
        }
        return ToolResult(evidence: output, rows: rows, totalRows: rows.count, support: ToolSupport(balances: result.accountSnapshots))
    }

    private func netWorthFigures(_ result: RecordedNetWorthResult, code: String) -> [ToolFigure] {
        guard let net = result.combinedNetWorth, let assets = result.combinedAssetsTotal,
              let owed = result.combinedLiabilitiesOwed else { return [] }
        return [
            ToolFigure(label: "Net worth", value: net, unit: .money(code), basis: .recorded, subjects: ["net worth"]),
            ToolFigure(label: "Assets", value: assets, unit: .money(code), basis: .recorded, subjects: ["assets"]),
            ToolFigure(label: "Owed", value: owed, unit: .money(code), basis: .recorded, subjects: ["owe", "owed", "debt", "debts", "liabilities"])
        ].map { $0.covering(LedgerDaySpan(today, today)) }
    }

    // MARK: Overview

    private func overview(_ request: FinancialToolRequest) -> ToolResult {
        let worth = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: now, filter: balanceFilter(request), policy: policy)
        let scope = resolve(request.period ?? .currentMonthToDate)
        let flow = CashFlowCalculator.calculate(snapshot: snapshot, scope: scope, asOf: now, filter: flowFilter(request),
                                                policy: policy, includeComparison: false)
        let runway = runwayResult(request)
        var parts: [String] = []
        var figures: [ToolFigure] = []
        var dataProblem: String?
        if let code = worth.currencyResolution.singleKnownCode, let net = worth.combinedNetWorth {
            parts.append("Your recorded net worth is \(ToolFormat.money(net, code)).")
            figures += netWorthFigures(worth, code: code)
        } else {
            parts.append("A combined net worth isn’t available.")
        }
        if let single = flow.singleCurrencyResult, flow.coverage.completeness != .missing {
            let code = single.currency.description
            parts.append("In \(scope.label) you had \(ToolFormat.money(single.income, code)) of income and spent \(ToolFormat.money(single.netExpenses, code)).")
            figures += flowFigures(single, scope)
            if single.netExpenses < 0 { parts[parts.count - 1] = "In \(scope.label) you had \(ToolFormat.money(single.income, code)) of income, and refunds were \(ToolFormat.money(-single.netExpenses, code)) more than purchases." }
            if let warning = flow.misfiledDeposits { parts.append(warning.message); dataProblem = warning.message }
        } else {
            parts.append("Nothing is posted in \(scope.label).")
        }
        if let months = runway.runwayMonthsRounded {
            parts.append("Your cash covers about \(ToolFormat.count(months, "month")) of essential spending.")
            figures += runwayFigures(runway)
        }
        var output = evidence(
            request, headline: parts.joined(separator: " "), period: scope.label,
            completeness: worse(worth.coverage.completeness, flow.coverage.completeness),
            calculation: "The dashboard’s net worth, income, spending and runway. Purchases, individual accounts and investments were not read into this answer."
        )
        output.figures = figures
        output.notes = balanceNotes(worth) + flowNotes(flow)
            + (runway.unavailableReason.map { [$0.explanation] } ?? [])
        output.hasStaleInputs = stale(worth)
        output.dataProblem = dataProblem
        return ToolResult(evidence: output)
    }

    private func worse(_ first: CoverageCompleteness, _ second: CoverageCompleteness) -> CoverageCompleteness {
        let order: [CoverageCompleteness] = [.complete, .partial, .missing, .mixedCurrencies]
        if first == second { return first }
        // One side being empty leaves a usable but partial answer.
        let worst = order.firstIndex(of: first)! > order.firstIndex(of: second)! ? first : second
        return worst == .missing ? .partial : worst
    }

    // MARK: Income and spending

    private func flowFigures(_ result: CashFlowCurrencyResult, _ scope: LedgerDateScope) -> [ToolFigure] {
        let unit = ToolFigure.Unit.money(result.currency.description)
        var figures = [
            ToolFigure(label: "Income", value: result.income, unit: unit, basis: .posted, subjects: ["income", "earned", "earnings"]),
            ToolFigure(label: "Spending, net of refunds", value: result.netExpenses, unit: unit, basis: .posted,
                       subjects: ["spending", "spent", "spend", "expenses"]),
            ToolFigure(label: "Left after spending", value: result.operatingSurplus, unit: unit, basis: .calculated,
                       subjects: ["surplus", "left", "left over", "saved", "shortfall"])
        ]
        if result.identifiedRefunds != 0 {
            figures.append(ToolFigure(label: "Refunds", value: result.identifiedRefunds, unit: unit, basis: .posted, subjects: ["refund", "refunds"]))
        }
        if let rate = result.savingsRate.percentage {
            figures.append(ToolFigure(label: "Savings rate", value: rate, unit: .percent, basis: .calculated, subjects: ["savings rate"]))
        }
        if result.pending.pendingOutflows != 0 {
            figures.append(ToolFigure(label: "Pending, not included", value: result.pending.pendingOutflows, unit: unit, basis: .pending, subjects: ["pending"]))
        }
        if result.unclassified.outflows != 0 {
            figures.append(ToolFigure(label: "Uncategorized money out", value: result.unclassified.outflows, unit: unit, basis: .posted, subjects: ["uncategorized"]))
        }
        return figures.map { $0.covering(LedgerDaySpan(scope)) }
    }

    private func flowNotes(_ flow: CashFlowResult) -> [String] {
        var notes: [String] = []
        if flow.scope.isPartial { notes.append("This period is still in progress.") }
        if let single = flow.singleCurrencyResult {
            let code = single.currency.description
            if single.unclassified.outflowCount > 0 || single.unclassified.inflowCount > 0 {
                notes.append("Not counted because they have no category: \(ToolFormat.money(single.unclassified.outflows, code)) out and \(ToolFormat.money(single.unclassified.inflows, code)) in.")
            }
            if single.unresolvedTransferCandidateCount > 0 {
                notes.append("\(ToolFormat.count(Decimal(single.unresolvedTransferCandidateCount), "possible transfer")) still need review on the Reconcile screen.")
            }
        }
        if !flow.coverage.missingAccountIDs.isEmpty { notes.append("Some accounts are missing statements for this period.") }
        if let message = flow.currencyResolution.explanation { notes.append(message) }
        return notes
    }

    private func subject(_ request: FinancialToolRequest) -> String? {
        switch (request.category, request.merchant) {
        case let (category?, merchant?): "\(category) at “\(merchant)”"
        case let (category?, nil): category
        case let (nil, merchant?): "purchases matching “\(merchant)”"
        default: nil
        }
    }

    private func spending(_ request: FinancialToolRequest) -> ToolResult {
        if request.grouping == .month { return monthly(request) }
        let scope = resolve(request.period ?? .currentMonthToDate)
        let breakdown = SpendingAnalysis.breakdown(
            snapshot: snapshot, scope: scope, asOf: now, filter: flowFilter(request),
            category: request.category, merchant: request.merchant,
            includeUncategorized: request.grouping == .merchant, policy: policy
        )
        let calculation = "Posted purchases less refunds. Transfers, card payments, loan principal and pending items are left out."
        guard let code = breakdown.currency?.description, let flow = breakdown.flow.singleCurrencyResult else {
            var output = evidence(request, headline: breakdown.flow.currencyResolution.explanation ?? "No accounts match this question.",
                                  period: scope.label, completeness: breakdown.flow.coverage.completeness, calculation: calculation)
            output.notes = flowNotes(breakdown.flow)
            return ToolResult(evidence: output)
        }
        let unit = ToolFigure.Unit.money(code)
        let narrowed = subject(request)
        var figures: [ToolFigure] = []
        var headline: String
        var notes = flowNotes(breakdown.flow)
        var completeness = breakdown.flow.coverage.completeness
        var dataProblem: String?

        if narrowed != nil || request.grouping == .merchant {
            let name = narrowed ?? "purchases"
            if breakdown.rows.isEmpty {
                headline = "I found no posted spending for \(name) in \(scope.label)."
                completeness = .missing
                if let category = request.category, !knowsCategory(category) {
                    notes.insert("No transaction uses a category called “\(category)”.", at: 0)
                }
            } else {
                headline = "You spent \(ToolFormat.money(breakdown.net, code)) on \(name) in \(scope.label)"
                headline += breakdown.refunds == 0 ? "." : ", after \(ToolFormat.money(breakdown.refunds, code)) in refunds."
                if breakdown.net < 0 { headline = refundsExceedPurchases(by: breakdown.net, code: code, subject: name, period: scope.label) }
                if narrowed == nil, let top = breakdown.merchants.first {
                    headline = "\(top.merchant) was your largest merchant in \(scope.label), at \(ToolFormat.money(top.netSpending, code))."
                }
                let subjects = [request.category, request.merchant].compactMap { $0 } + ["spending", "spent", "spend"]
                figures.append(ToolFigure(label: "Spending, net of refunds", value: breakdown.net, unit: unit, basis: .posted, subjects: subjects))
                if breakdown.refunds != 0 {
                    figures.append(ToolFigure(label: "Refunds", value: breakdown.refunds, unit: unit, basis: .posted, subjects: ["refund", "refunds"]))
                }
                figures.append(ToolFigure(label: "Purchases", value: Decimal(breakdown.purchaseCount), unit: .count("purchase"), basis: .posted, subjects: ["purchase", "purchases"]))
                figures += merchantFigures(breakdown.merchants, unit: unit)
            }
            if breakdown.uncategorizedIncluded != 0 {
                notes.append("Includes \(ToolFormat.money(breakdown.uncategorizedIncluded, code)) with no category, which the dashboard’s spending total leaves out.")
                notes.removeAll { $0.hasPrefix("Not counted because") }
            }
        } else {
            figures = flowFigures(flow, scope)
            if breakdown.flow.coverage.completeness == .missing {
                headline = "Nothing is posted in \(scope.label)."
                figures = []
            } else {
                switch request.measure {
                case .spending:
                    headline = "You spent \(ToolFormat.money(flow.netExpenses, code)) in \(scope.label)"
                    headline += flow.identifiedRefunds == 0 ? "." : ", after \(ToolFormat.money(flow.identifiedRefunds, code)) in refunds."
                    if flow.netExpenses < 0 { headline = refundsExceedPurchases(by: flow.netExpenses, code: code, subject: nil, period: scope.label) }
                    if let top = flow.categoryTotals.first, top.netExpenses > 0 {
                        headline += " The largest category was \(top.category), at \(ToolFormat.money(top.netExpenses, code))."
                    }
                    if flow.unclassified.outflows != 0 {
                        headline += " Another \(ToolFormat.money(flow.unclassified.outflows, code)) going out has no category, so it isn’t counted."
                    }
                case .income:
                    headline = "You had \(ToolFormat.money(flow.income, code)) of income in \(scope.label)."
                case .surplus:
                    headline = flow.operatingSurplus >= 0
                        ? "You had \(ToolFormat.money(flow.operatingSurplus, code)) left after spending in \(scope.label)."
                        : "You spent \(ToolFormat.money(-flow.operatingSurplus, code)) more than you earned in \(scope.label)."
                case .savingsRate:
                    headline = flow.savingsRate.percentage.map {
                        "Your savings rate was \(FinancialRounding.percentageDisplay($0))% in \(scope.label)."
                    } ?? flow.savingsRate.unavailableReason?.explanation ?? "A savings rate isn’t available."
                }
                // Pay filed as spending distorts every one of these measures, so say so in the answer itself.
                if let warning = breakdown.flow.misfiledDeposits {
                    headline += " " + warning.message
                    dataProblem = warning.message
                    if completeness == .complete { completeness = .partial }
                }
                figures += flow.categoryTotals.prefix(12).map {
                    ToolFigure(label: $0.category, value: $0.netExpenses, unit: unit, basis: .posted, subjects: [$0.category], isDetail: true)
                }
            }
        }
        var output = evidence(request, headline: headline, period: scope.label, completeness: completeness, calculation: calculation)
        output.figures = figures.map { $0.covering(LedgerDaySpan(scope)) }
        output.notes = notes
        output.dataProblem = dataProblem
        let support = narrowed == nil && request.measure == .income
            ? TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: flowFilter(request), policy: policy)
                .filter { $0.flowKind == .income && $0.transaction.amount >= 0 }
            : breakdown.rows
        // The dashboard counts pay that was taken back as spending, so a full breakdown has to list it.
        let reversals = narrowed == nil && request.grouping == .category && request.measure != .income
            ? TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: flowFilter(request), policy: policy)
                .filter { $0.flowKind == .income && $0.transaction.amount < 0 } : []
        return ToolResult(evidence: output, rows: rows(support), totalRows: support.count, support: ToolSupport(transactions: support + reversals))
    }

    static let highest = ["highest", "most", "biggest", "largest", "priciest", "costliest", "peak", "top"]
    static let lowest = ["lowest", "least", "smallest", "cheapest"]

    /// Each calendar month in the period, so “which month cost the most?” is answered, not the period's total.
    private func monthly(_ request: FinancialToolRequest) -> ToolResult {
        let scope = resolve(request.period ?? .trailing12Months)
        let income = request.measure == .income && subject(request) == nil
        let calculation = income ? "Income for each calendar month, with the dashboard’s rules."
            : "Posted purchases less refunds for each calendar month, with the dashboard’s rules. Transfers, card payments and pending items are left out."
        func result(_ headline: String, _ completeness: CoverageCompleteness) -> ToolResult {
            ToolResult(evidence: evidence(request, headline: headline, period: scope.label, completeness: completeness, calculation: calculation))
        }
        guard let start = scope.startDay, let end = scope.endDay, start <= end else { return result("There are no months in this period.", .missing) }

        var months: [(label: String, breakdown: SpendingBreakdown, partial: Bool, span: LedgerDaySpan)] = []
        var month = start.yearMonth
        while month <= end.yearMonth, months.count < 36 {
            let first = max(month.firstDay, start), last = min(month.lastDay, end)
            let partial = first != month.firstDay || last != month.lastDay
            let piece = partial ? resolve(.custom(start: first, end: last)) : resolve(.month(year: month.year, month: month.month))
            let breakdown = SpendingAnalysis.breakdown(snapshot: snapshot, scope: piece, asOf: now, filter: flowFilter(request),
                                                       category: request.category, merchant: request.merchant, policy: policy)
            months.append((month.label() + (partial ? " (part)" : ""), breakdown, partial, LedgerDaySpan(first, last)))
            month = month.addingMonths(1)
        }
        // Months with nothing posted may just be missing statements, so they aren't ranked.
        let posted = months.filter { $0.breakdown.flow.coverage.completeness != .missing }
        let codes = Set(posted.compactMap { $0.breakdown.currency?.description })
        guard !posted.isEmpty else { return result("Nothing is posted in \(scope.label).", .missing) }
        guard codes.count == 1, let code = codes.first, posted.allSatisfy({ $0.breakdown.flow.singleCurrencyResult != nil }) else {
            return result("These months use different currencies, so they can’t be ranked together.", .mixedCurrencies)
        }
        func amount(_ item: SpendingBreakdown) -> Decimal { income ? (item.flow.singleCurrencyResult?.income ?? 0) : item.net }
        let ranked = posted.sorted { (amount($1.breakdown), $0.label) < (amount($0.breakdown), $1.label) }
        let top = ranked[0], bottom = ranked[ranked.count - 1]
        let noun = income ? "income" : subject(request).map { "spending on \($0)" } ?? "spending"
        var headline = "\(top.label) had the highest \(noun) in \(scope.label), at \(ToolFormat.money(amount(top.breakdown), code))."
        if ranked.count > 1 {
            headline += " The lowest was \(bottom.label), at \(ToolFormat.money(amount(bottom.breakdown), code))."
        }
        var completeness = posted.count < months.count ? CoverageCompleteness.partial : .complete
        var notes: [String] = []
        var dataProblem: String?
        // Pay filed as spending makes a month look cheaper than it was, so the ranking can't be trusted.
        if !income, let misfiled = posted.first(where: { $0.breakdown.flow.misfiledDeposits != nil }), let warning = misfiled.breakdown.flow.misfiledDeposits {
            dataProblem = "This ranking may be wrong. In \(misfiled.label), \(warning.message)"
            headline += " " + dataProblem!
            completeness = .partial
        }
        let empty = months.filter { $0.breakdown.flow.coverage.completeness == .missing }.map(\.label)
        if !empty.isEmpty { notes.append("Nothing is posted in \(ToolFormat.list(empty)), so those months aren’t ranked.") }
        if months.contains(where: \.partial) { notes.append("Months marked “part” are only partly inside the period, or still in progress.") }
        let uncategorized = posted.reduce(Decimal.zero) { $0 + ($1.breakdown.flow.singleCurrencyResult?.unclassified.outflows ?? 0) }
        if !income, uncategorized != 0 { notes.append("\(ToolFormat.money(uncategorized, code)) going out has no category, so it isn’t counted in any month.") }

        var output = result(headline, completeness)
        let unit = ToolFigure.Unit.money(code)
        let subjects = [request.category, request.merchant].compactMap { $0 } + (income ? ["income", "earned"] : ["spending", "spent", "spend"])
        output.evidence.figures = [
            ToolFigure(label: "Highest month, \(top.label)", value: amount(top.breakdown), unit: unit, basis: .posted, subjects: subjects + Self.highest, span: top.span),
            ToolFigure(label: "Lowest month, \(bottom.label)", value: amount(bottom.breakdown), unit: unit, basis: .posted, subjects: Self.lowest, span: bottom.span)
        ] + posted.map {
            ToolFigure(label: $0.label, value: amount($0.breakdown), unit: unit, basis: .posted,
                       subjects: [$0.label, String($0.label.prefix(3))] + subjects, isDetail: true, span: $0.span)
        }
        output.evidence.notes = notes
        output.evidence.dataProblem = dataProblem
        let support = income ? [] : top.breakdown.rows
        output.rows = rows(support)
        output.totalRows = support.count
        output.support.transactions = income ? incomeRows(scope, request) : posted.flatMap(\.breakdown.rows)
        return output
    }

    private func incomeRows(_ scope: LedgerDateScope, _ request: FinancialToolRequest) -> [ClassifiedTransaction] {
        TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: flowFilter(request), policy: policy)
            .filter { $0.flowKind == .income && $0.transaction.amount >= 0 }
    }

    private func refundsExceedPurchases(by net: Decimal, code: String, subject: String?, period: String) -> String {
        "Refunds\(subject.map { " for \($0)" } ?? "") were \(ToolFormat.money(-net, code)) more than purchases in \(period)."
    }

    private func merchantFigures(_ merchants: [MerchantTotal], unit: ToolFigure.Unit) -> [ToolFigure] {
        merchants.prefix(10).map {
            ToolFigure(label: $0.merchant, value: $0.netSpending, unit: unit, basis: .posted, subjects: [$0.merchant], isDetail: true)
        }
    }

    private func knowsCategory(_ name: String) -> Bool {
        let key = TransactionClassifier.normalizedKey(name)
        return snapshot.transactions.contains { $0.category.map(TransactionClassifier.normalizedKey) == key }
    }

    // MARK: Comparison

    private struct ComparedPeriods {
        var scopes: (current: LedgerDateScope, baseline: LedgerDateScope)
        var current: SpendingBreakdown
        var baseline: SpendingBreakdown
        var code: String
        var period: String { "\(scopes.current.label) and \(scopes.baseline.label)" }
        /// Nothing at all is posted in these periods, which usually means a missing statement.
        var emptyPeriods: [String] {
            [(current, scopes.current), (baseline, scopes.baseline)]
                .filter { $0.0.flow.coverage.completeness == .missing }.map(\.1.label)
        }
    }

    private enum PeriodReads {
        case ready(ComparedPeriods)
        case unavailable(ToolResult)
    }

    private func comparePeriods(_ request: FinancialToolRequest, calculation: String) -> PeriodReads {
        guard let scopes = SpendingAnalysis.comparisonScopes(
            current: request.period ?? .currentMonthToDate, baseline: request.baseline, snapshot: snapshot, asOf: now, policy: policy
        ) else {
            return .unavailable(ToolResult(evidence: evidence(request, headline: "There is no earlier period to compare with.",
                                                              period: "All time", completeness: .missing, calculation: calculation)))
        }
        func breakdown(_ scope: LedgerDateScope) -> SpendingBreakdown {
            SpendingAnalysis.breakdown(snapshot: snapshot, scope: scope, asOf: now, filter: flowFilter(request),
                                       category: request.category, merchant: request.merchant, policy: policy)
        }
        let current = breakdown(scopes.current), baseline = breakdown(scopes.baseline)
        let codes = Set([current, baseline].compactMap { $0.currency?.description })
        // An empty period has no currency of its own. One that mixes currencies can't be compared.
        guard codes.count == 1, let code = codes.first,
              [current, baseline].allSatisfy({ $0.currency != nil || $0.rows.isEmpty && $0.flow.byCurrency.allSatisfy { $0.postedMovement.transactionCount == 0 } }) else {
            let message = current.flow.currencyResolution.explanation ?? baseline.flow.currencyResolution.explanation
            return .unavailable(ToolResult(evidence: evidence(
                request, headline: message ?? "These periods can’t be compared in one currency.",
                period: "\(scopes.current.label) and \(scopes.baseline.label)", completeness: .mixedCurrencies, calculation: calculation)))
        }
        return .ready(ComparedPeriods(scopes: scopes, current: current, baseline: baseline, code: code))
    }

    private func comparison(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Posted purchases less refunds in each period. Transfers and pending items are left out. A period still in progress is compared with the same number of days."
        let compared: ComparedPeriods
        switch comparePeriods(request, calculation: calculation) {
        case .ready(let value): compared = value
        case .unavailable(let result): return result
        }
        let (scopes, current, baseline, code) = (compared.scopes, compared.current, compared.baseline, compared.code)
        let period = compared.period
        let unit = ToolFigure.Unit.money(code)
        let measuresIncome = request.measure == .income && subject(request) == nil
        let noun = measuresIncome ? "Income" : (subject(request).map { "Spending on \($0)" } ?? "Spending")
        func amount(_ item: SpendingBreakdown) -> Decimal {
            measuresIncome ? (item.flow.singleCurrencyResult?.income ?? 0) : item.net
        }
        let delta = PeriodComparisonMetricDelta.between(
            current: amount(current), baseline: amount(baseline),
            metricName: noun.lowercased(), baselineLabel: scopes.baseline.label
        )
        let emptyPeriods = compared.emptyPeriods
        var headline = "\(noun) was \(ToolFormat.money(delta.current, code)) in \(scopes.current.label) and \(ToolFormat.money(delta.baseline, code)) in \(scopes.baseline.label), "
        if delta.difference == 0 { headline += "the same amount." }
        else { headline += "\(delta.difference > 0 ? "up" : "down") \(ToolFormat.money(abs(delta.difference), code))\(percent(delta))." }
        if emptyPeriods.count == 2 { headline = "Nothing is posted in either period." }
        var problems: [String] = []
        if subject(request) == nil {
            for (item, scope) in [(current, scopes.current), (baseline, scopes.baseline)] {
                if let warning = item.flow.misfiledDeposits { problems.append("In \(scope.label), \(warning.message)") }
            }
        }
        headline = ([headline] + problems).joined(separator: " ")

        let subjects = [request.category, request.merchant].compactMap { $0 }
            + (measuresIncome ? ["income", "earned"] : ["spending", "spent", "spend"])
        var figures = [
            ToolFigure(label: scopes.current.label, value: delta.current, unit: unit, basis: .posted, subjects: subjects, span: LedgerDaySpan(scopes.current)),
            ToolFigure(label: scopes.baseline.label, value: delta.baseline, unit: unit, basis: .posted, subjects: subjects, span: LedgerDaySpan(scopes.baseline)),
            ToolFigure(label: "Change", value: delta.difference, unit: unit, basis: .calculated, subjects: subjects, isChange: true)
        ]
        if let change = delta.percentChange {
            figures.append(ToolFigure(label: "Percent change", value: change, unit: .percent, basis: .calculated, subjects: subjects, isChange: true))
        }
        if !measuresIncome {
            for change in changes(current, baseline, byMerchant: subject(request) != nil).prefix(6) {
                for (label, value, isChange, span) in [("\(change.name), later", change.current, false, LedgerDaySpan(scopes.current)),
                                                       ("\(change.name), earlier", change.baseline, false, LedgerDaySpan(scopes.baseline)),
                                                       ("\(change.name), change", change.current - change.baseline, true, nil)] {
                    figures.append(ToolFigure(label: label, value: value, unit: unit, basis: isChange ? .calculated : .posted,
                                              subjects: [change.name], isDetail: true, isChange: isChange, span: span))
                }
            }
        }
        var output = evidence(
            request, headline: headline, period: period,
            completeness: emptyPeriods.isEmpty ? worse(current.flow.coverage.completeness, baseline.flow.coverage.completeness)
                : emptyPeriods.count == 2 ? .missing : .partial,
            calculation: calculation
        )
        output.figures = emptyPeriods.count == 2 ? [] : figures
        output.hasEmptyPeriod = !emptyPeriods.isEmpty
        output.dataProblem = problems.isEmpty ? nil : problems.joined(separator: " ")
        output.notes = flowNotes(current.flow)
        if delta.percentChange == nil, delta.difference != 0 {
            output.notes.append("There is no percentage because the earlier amount is zero.")
        }
        for label in emptyPeriods { output.notes.append("Nothing is posted in \(label), so a statement may be missing.") }
        for note in flowNotes(baseline.flow) where note.hasPrefix("Not counted because") {
            output.notes.append("In \(scopes.baseline.label): " + note)
        }
        let support = measuresIncome ? [] : current.rows + baseline.rows
        return ToolResult(evidence: output, rows: rows(support), totalRows: support.count, support: ToolSupport(
            transactions: measuresIncome ? incomeRows(scopes.current, request) + incomeRows(scopes.baseline, request) : support))
    }

    private func changes(_ current: SpendingBreakdown, _ baseline: SpendingBreakdown, byMerchant: Bool)
        -> [(name: String, current: Decimal, baseline: Decimal)] {
        func totals(_ item: SpendingBreakdown) -> [(String, Decimal)] {
            byMerchant ? item.merchants.map { ($0.merchant, $0.netSpending) }
                : (item.flow.singleCurrencyResult?.categoryTotals ?? []).map { ($0.category, $0.netExpenses) }
        }
        var merged: [String: (name: String, current: Decimal, baseline: Decimal)] = [:]
        for (name, value) in totals(current) { merged[TransactionClassifier.normalizedKey(name)] = (name, value, 0) }
        for (name, value) in totals(baseline) {
            merged[TransactionClassifier.normalizedKey(name), default: (name, 0, 0)].baseline = value
        }
        return merged.values.filter { $0.current != $0.baseline }.sorted {
            let first = abs($0.current - $0.baseline), second = abs($1.current - $1.baseline)
            return first == second ? $0.name < $1.name : first > second
        }
    }

    // MARK: Typical month

    /// Answers “is that normal?” by setting one month against the average of the months before it.
    private func typical(_ request: FinancialToolRequest) -> ToolResult {
        let scope = resolve(request.period ?? .currentMonthToDate)
        guard let start = scope.startDay, let end = scope.endDay, start.day == 1, start.yearMonth == end.yearMonth else {
            // Only a calendar month has a typical amount. For anything longer, show its months instead.
            var ranked = request
            ranked.tool = .spending; ranked.grouping = .month; ranked.measure = .spending
            return monthly(ranked)
        }
        let isWhole = end == start.yearMonth.lastDay
        let calculation = "Posted purchases less refunds, set against the average of up to six earlier months\(isWhole ? "" : " over the same days"). Months with nothing posted are left out."
        func breakdown(_ scope: LedgerDateScope) -> SpendingBreakdown {
            SpendingAnalysis.breakdown(snapshot: snapshot, scope: scope, asOf: now, filter: flowFilter(request),
                                       category: request.category, merchant: request.merchant, policy: policy)
        }
        func result(_ headline: String, _ completeness: CoverageCompleteness) -> ToolResult {
            ToolResult(evidence: evidence(request, headline: headline, period: scope.label, completeness: completeness, calculation: calculation))
        }
        let current = breakdown(scope)
        let earlier = (1...6).reversed().map { offset -> (label: String, span: LedgerDaySpan, breakdown: SpendingBreakdown) in
            let month = start.yearMonth.addingMonths(-offset)
            let last = isWhole ? month.lastDay : LedgerDay(year: month.year, month: month.month, day: min(end.day, month.dayCount))!
            return (month.label(), LedgerDaySpan(month.firstDay, last), breakdown(resolve(.custom(start: month.firstDay, end: last))))
        }.filter { $0.breakdown.flow.coverage.completeness != .missing }

        let all = earlier.map(\.breakdown) + [current]
        guard current.flow.coverage.completeness != .missing else { return result("Nothing is posted in \(scope.label).", .missing) }
        let codes = Set(all.compactMap { $0.currency?.description })
        guard codes.count == 1, let code = codes.first, all.allSatisfy({ $0.flow.singleCurrencyResult != nil }) else {
            return result("These months use different currencies, so there is no typical amount.", .mixedCurrencies)
        }
        let unit = ToolFigure.Unit.money(code)
        let name = subject(request).map { " on \($0)" } ?? ""
        let spent = "You spent \(ToolFormat.money(current.net, code))\(name) in \(scope.label)."
        let subjects = [request.category, request.merchant].compactMap { $0 } + ["spending", "spent", "spend"]
        let usual = ["average", "averaged", "usual", "usually", "typical", "typically", "normal", "normally"]
        var output = result(spent + " There aren’t enough earlier months to say what is normal.", .partial)
        output.evidence.figures = [ToolFigure(label: scope.label, value: current.net, unit: unit, basis: .posted, subjects: subjects, span: LedgerDaySpan(scope))]
        output.evidence.notes = flowNotes(current.flow)
        output.rows = rows(current.rows)
        output.totalRows = current.rows.count
        output.support.transactions = current.rows + earlier.flatMap(\.breakdown.rows)
        guard earlier.count >= 2 else { return output }

        let average = FinancialRounding.round(earlier.reduce(Decimal.zero) { $0 + $1.breakdown.net } / Decimal(earlier.count), scale: 2, mode: .bankers)
        let delta = PeriodComparisonMetricDelta.between(current: current.net, baseline: average, metricName: "spending", baselineLabel: "the average")
        let count = ToolFormat.count(Decimal(earlier.count), "month")
        var headline = spent + " The \(count) before averaged \(ToolFormat.money(average, code))\(isWhole ? "" : " over the same days"), so this is "
        headline += delta.difference == 0 ? "the same as usual."
            : "\(ToolFormat.money(abs(delta.difference), code))\(percent(delta)) \(delta.difference > 0 ? "more" : "less") than usual."
        if subject(request) == nil, let warning = all.lazy.compactMap(\.flow.misfiledDeposits).first {
            output.evidence.dataProblem = "This comparison may be wrong. " + warning.message
            headline += " " + output.evidence.dataProblem!
        }
        output.evidence.headline = headline
        output.evidence.completeness = output.evidence.dataProblem == nil ? worse(current.flow.coverage.completeness, .complete) : .partial
        output.evidence.figures.append(ToolFigure(label: "Average of the \(count) before", value: average, unit: unit, basis: .calculated, subjects: usual))
        output.evidence.figures.append(ToolFigure(label: "Difference from the average", value: delta.difference, unit: unit, basis: .calculated,
                                                  subjects: subjects + usual, isChange: true))
        if let change = delta.percentChange {
            output.evidence.figures.append(ToolFigure(label: "Percent difference from the average", value: change, unit: .percent, basis: .calculated,
                                                      subjects: subjects + usual, isChange: true))
        }
        output.evidence.figures += (earlier.map { ($0.label, $0.span, $0.breakdown.net) } + [(scope.label, LedgerDaySpan(start, end), current.net)]).map {
            ToolFigure(label: $0.0, value: $0.2, unit: unit, basis: .posted, subjects: [$0.0] + subjects, isDetail: true, span: $0.1)
        }
        return output
    }

    // MARK: One-off purchases

    /// “SOFA WORLD #12” and “Sofa World” are the same place.
    private static func merchantKey(_ merchant: String) -> String {
        let words = merchant.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !$0.contains(where: \.isNumber) }
        return words.isEmpty ? merchant.lowercased() : words.joined(separator: " ")
    }

    /// Finds large purchases that don't repeat, in whichever period cost more, and compares both periods without them.
    private func oneOffs(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "A purchase counts as a one-off when it is at least a fifth of the change and 5% of that period’s spending, and either nothing else was bought there in the year before or it is at least three times any other purchase there."
        let compared: ComparedPeriods
        switch comparePeriods(request, calculation: calculation) {
        case .ready(let value): compared = value
        case .unavailable(let result): return result
        }
        let (current, baseline, code) = (compared.current, compared.baseline, compared.code)
        let isLater = current.net >= baseline.net
        let target = isLater ? current : baseline
        let scope = isLater ? compared.scopes.current : compared.scopes.baseline
        func result(_ headline: String, _ completeness: CoverageCompleteness) -> ToolResult {
            ToolResult(evidence: evidence(request, headline: headline, period: compared.period, completeness: completeness, calculation: calculation))
        }
        guard let start = scope.startDay, let end = compared.scopes.current.endDay, !target.rows.isEmpty else {
            return result("There are no purchases to check for one-offs.", .missing)
        }
        let history = SpendingAnalysis.breakdown(
            snapshot: snapshot, scope: resolve(.custom(start: start.addingDays(-365), end: end)), asOf: now, filter: flowFilter(request),
            category: request.category, merchant: request.merchant, policy: policy
        ).rows
        // With under four weeks of earlier purchases, everything would look new.
        guard let earliest = history.map(\.postedDay).min(), earliest <= start.addingDays(-28) else {
            return result("There isn’t enough earlier history to tell which purchases are one-offs.", .missing)
        }

        let floor = max(abs(current.net - baseline.net) / 5, target.net / 20)
        let past = Dictionary(grouping: history) { Self.merchantKey($0.transaction.merchant) }
        let found: [(row: ClassifiedTransaction, amount: Decimal, isNew: Bool)] = target.rows.compactMap { row in
            let price = -row.transaction.amount
            guard price > 0 else { return nil }
            let key = Self.merchantKey(row.transaction.merchant)
            // A purchase that was refunded only costs what was kept.
            let kept = target.rows.filter { Self.merchantKey($0.transaction.merchant) == key }.reduce(Decimal.zero) { $0 - $1.transaction.amount }
            let amount = min(price, kept)
            let others = (past[key] ?? []).filter { $0.transaction.id != row.transaction.id && $0.transaction.amount < 0 }.map { -$0.transaction.amount }
            guard amount > 0, amount >= floor, others.allSatisfy({ price >= $0 * 3 }) else { return nil }
            return (row, amount, others.isEmpty)
        }.sorted { ($1.amount, $0.row.transaction.merchant) < ($0.amount, $1.row.transaction.merchant) }.prefix(3).map { $0 }

        var output = result("No single purchase in \(scope.label) stands out as a one-off.",
                            worse(current.flow.coverage.completeness, baseline.flow.coverage.completeness))
        output.evidence.hasEmptyPeriod = !compared.emptyPeriods.isEmpty
        output.evidence.notes = ["Purchases since \(earliest.isoString) were checked. A yearly bill, or the first payment of a new regular bill, can look like a one-off."]
        guard !found.isEmpty else { return output }

        let total = found.reduce(Decimal.zero) { $0 + $1.amount }
        let later = current.net - (isLater ? total : 0), earlier = baseline.net - (isLater ? 0 : total)
        let unit = ToolFigure.Unit.money(code)
        let names = found.map { "\(ToolFormat.money($0.amount, code)) at \($0.row.transaction.merchant) on \($0.row.postedDay.isoString)" }
        let gap = later - earlier
        output.evidence.headline = "\(names.formatted(.list(type: .and))) \(found.count == 1 ? "looks like a one-off" : "look like one-offs"). "
            + "Without \(found.count == 1 ? "it" : "them"), spending would have been \(ToolFormat.money(later, code)) in \(compared.scopes.current.label) and \(ToolFormat.money(earlier, code)) in \(compared.scopes.baseline.label), "
            + (gap == 0 ? "the same amount." : "\(gap > 0 ? "up" : "down") \(ToolFormat.money(abs(gap), code)).")
        output.evidence.figures = [
            ToolFigure(label: "\(compared.scopes.current.label), without one-offs", value: later, unit: unit, basis: .calculated, subjects: ["without"], span: LedgerDaySpan(compared.scopes.current)),
            ToolFigure(label: "\(compared.scopes.baseline.label), without one-offs", value: earlier, unit: unit, basis: .calculated, subjects: ["without"], span: LedgerDaySpan(compared.scopes.baseline)),
            ToolFigure(label: "Change, without one-offs", value: gap, unit: unit, basis: .calculated, subjects: ["without"], isChange: true)
        ] + found.map {
            ToolFigure(label: "\($0.row.transaction.merchant), \($0.row.postedDay.isoString)", value: $0.amount, unit: unit, basis: .posted,
                       subjects: [$0.row.transaction.merchant], isDetail: true, span: LedgerDaySpan($0.row.postedDay, $0.row.postedDay))
        }
        output.evidence.notes += found.map {
            $0.isNew ? "\($0.row.transaction.merchant): no other purchase there in those records."
                : "\($0.row.transaction.merchant): at least three times any other purchase there."
        }
        output.rows = rows(found.map(\.row))
        output.totalRows = found.count
        output.support.transactions = found.map(\.row)
        return output
    }

    // MARK: Transactions

    private func transactions(_ request: FinancialToolRequest) -> ToolResult {
        let scope = resolve(request.period ?? .trailing30Days)
        let key = request.category.map(TransactionClassifier.normalizedKey)
        var matches = TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: flowFilter(request), policy: policy)
            .filter { row in
                if let key, row.canonicalCategory.map(TransactionClassifier.normalizedKey) != key { return false }
                guard let text = request.merchant else { return true }
                return row.transaction.merchant.localizedCaseInsensitiveContains(text)
                    || row.transaction.memo?.localizedCaseInsensitiveContains(text) == true
            }
        if request.order == .largest {
            matches = matches.filter { $0.transaction.amount < 0 && $0.flowKind != .transfer }
                .sorted { $0.transaction.amount < $1.transaction.amount }
        }
        let units = CurrencyResolution.resolve(Set(matches.map(\.currency)))
        let name = request.order == .largest ? "purchase" : "transaction"
        let filterText = subject(request).map { _ in
            " matching \([request.category, request.merchant].compactMap { $0 }.map { "“\($0)”" }.joined(separator: " and "))"
        } ?? ""
        var figures: [ToolFigure] = []
        var headline: String
        if matches.isEmpty {
            headline = "I found no posted \(name)s\(filterText) in \(scope.label)."
        } else {
            headline = "I found \(ToolFormat.count(Decimal(matches.count), name))\(filterText) in \(scope.label)"
            figures.append(ToolFigure(label: "Matches", value: Decimal(matches.count), unit: .count(name), basis: .posted, subjects: [name, name + "s"]))
            if let code = units.singleKnownCode {
                let unit = ToolFigure.Unit.money(code)
                let out = matches.reduce(Decimal.zero) { $0 + max(0, -$1.transaction.amount) }
                let incoming = matches.reduce(Decimal.zero) { $0 + max(0, $1.transaction.amount) }
                if out != 0 { figures.append(ToolFigure(label: "Money out", value: out, unit: unit, basis: .posted, subjects: ["out"])) }
                if incoming != 0 { figures.append(ToolFigure(label: "Money in", value: incoming, unit: unit, basis: .posted, subjects: ["in"])) }
                if request.order == .largest, let top = matches.first {
                    headline += ". The largest was \(ToolFormat.money(-top.transaction.amount, code)) at \(top.transaction.merchant) on \(top.postedDay.isoString)"
                }
                figures += matches.prefix(10).map {
                    ToolFigure(label: "\($0.transaction.merchant), \($0.postedDay.isoString)", value: $0.transaction.amount, unit: unit,
                               basis: .posted, subjects: [$0.transaction.merchant], isDetail: true, span: LedgerDaySpan($0.postedDay, $0.postedDay))
                }
            }
            headline += "."
        }
        var output = evidence(request, headline: headline, period: scope.label, completeness: matches.isEmpty ? .missing : .complete,
                              calculation: "Posted transactions, including transfers unless you asked for purchases. Totals cover every match, even when the list is shortened.")
        // A substring such as "in" is too common to identify a figure.
        output.figures = figures.map { var item = $0; if !item.isDetail, item.subjects.count == 1 { item.subjects = [] }; if !item.isDetail { item.span = LedgerDaySpan(scope) }; return item }
        if let message = units.explanation { output.notes.append(message) }
        if scope.isPartial { output.notes.append("This period is still in progress.") }
        return ToolResult(evidence: output, rows: rows(matches), totalRows: matches.count, support: ToolSupport(transactions: matches))
    }

    private func rows(_ items: [ClassifiedTransaction]) -> [[String: String]] {
        let names = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.name) })
        return items.prefix(Self.rowLimit).map { item in
            let amount: String = if case .code(let code) = item.currency { ToolFormat.money(item.transaction.amount, code) }
                else { "\(item.transaction.amount) (unknown currency)" }
            return ["Date": item.postedDay.isoString, "Merchant": item.transaction.merchant, "Amount": amount,
                    "Category": item.canonicalCategory ?? "None", "Account": names[item.transaction.accountID] ?? "Unknown"]
        }
    }

    // MARK: Runway

    private func runwayResult(_ request: FinancialToolRequest) -> RunwayResult {
        RunwayCalculator.calculate(
            snapshot: snapshot, asOf: now,
            eligibleAccountIDs: balanceFilter(request).runwayAccountIDs(in: snapshot.accounts, policy: policy), policy: policy
        )
    }

    private func runwayFigures(_ result: RunwayResult) -> [ToolFigure] {
        guard let months = result.runwayMonths, let cash = result.eligibleLiquidCash,
              let average = result.averageMonthlyEssentialExpenses, case .code(let code)? = result.currency else { return [] }
        return [
            ToolFigure(label: "Runway", value: months, unit: .months, basis: .calculated, subjects: ["runway"]),
            ToolFigure(label: "Available cash", value: cash, unit: .money(code), basis: .recorded, subjects: ["cash"]),
            ToolFigure(label: "Essential spending per month", value: average, unit: .money(code), basis: .calculated, subjects: ["essential", "essentials"])
        ]
    }

    private func runway(_ request: FinancialToolRequest) -> ToolResult {
        let result = runwayResult(request)
        let window = [result.windowMonths.first, result.windowMonths.last].compactMap { $0?.label() }.joined(separator: " to ")
        let figures = runwayFigures(result)
        var headline = result.unavailableReason?.explanation ?? "Emergency runway isn’t available."
        if let months = result.runwayMonthsRounded, figures.count == 3 {
            headline = "Your cash would cover about \(ToolFormat.count(months, "month")): \(figures[1].display) divided by \(figures[2].display) of essential spending a month."
        }
        let undated = result.eligibleAccounts.filter { $0.source == .accountFallback }.map(\.accountName)
        let old = result.eligibleAccounts.filter(\.isStale)
        var output = evidence(
            request, headline: headline, period: "Average of \(window)",
            completeness: !result.isAvailable ? .missing : undated.isEmpty && old.isEmpty ? .complete : .partial,
            calculation: "Checking and savings balances divided by average monthly spending in essential categories. Investments are not counted as cash."
        )
        output.figures = figures
        if case .code(let code)? = result.currency {
            output.figures += result.monthlyBreakdowns.filter(\.hasCoverage).map {
                ToolFigure(label: "\($0.month.label()) essentials", value: $0.essentialNetExpenses, unit: .money(code), basis: .posted,
                           subjects: [$0.month.label()], isDetail: true, span: LedgerDaySpan($0.month.firstDay, $0.month.lastDay))
            }
            let uncategorized = result.monthlyBreakdowns.reduce(Decimal.zero) { $0 + $1.unclassifiedOutflows }
            if uncategorized != 0 {
                output.notes.append("\(ToolFormat.money(uncategorized, code)) of money out in these months has no category, so the real figure may be shorter.")
            }
        }
        if !undated.isEmpty { output.notes.append("\(ToolFormat.list(undated)): the saved balance has no date, so it may be out of date.") }
        output.notes += old.map { "\($0.accountName)’s balance is from \($0.observationDate?.isoString ?? "an earlier date")." }
        output.hasStaleInputs = !undated.isEmpty || !old.isEmpty
        return ToolResult(evidence: output)
    }

    // MARK: Portfolio

    private func portfolio(_ request: FinancialToolRequest) -> ToolResult {
        let result = PortfolioMetricsSnapshot.evaluate(snapshot: snapshot, accountFilter: balanceFilter(request), asOf: now, policy: policy)
        let units = CurrencyResolution.resolve(Set(result.investmentAccounts.map {
            snapshot.resolvedAccountCurrency(for: $0.id, policy: policy).unit
        }))
        let recorded = result.recordedSnapshotDates.values.max().map {
            LedgerCalendar.ledgerDay(for: $0, interpretation: policy.dateInterpretation, calendar: policy.calendar)
        }
        var headline = "There are no investment accounts to read."
        var figures: [ToolFigure] = []
        var notes: [String] = []
        if let message = units.explanation {
            headline = message
        } else if let code = units.singleKnownCode {
            let unit = ToolFigure.Unit.money(code)
            headline = "Your investment accounts have a recorded value of \(ToolFormat.money(result.recordedAccountBalancesTotal, code))"
            headline += recorded.map { ", last imported \($0.isoString)." } ?? "."
            figures.append(ToolFigure(label: "Recorded value", value: result.recordedAccountBalancesTotal, unit: unit, basis: .recorded, subjects: ["recorded"]))
            if result.totalPositionCount > 0 {
                headline += " Holdings are worth about \(ToolFormat.money(result.currentEstimatedHoldingsTotal, code)) at the latest saved prices."
                figures.append(ToolFigure(label: "Holdings at latest saved prices", value: result.currentEstimatedHoldingsTotal, unit: unit, basis: .estimated, subjects: ["holdings"]))
                figures.append(ToolFigure(label: "Positions", value: Decimal(result.totalPositionCount), unit: .count("position"), basis: .recorded, subjects: ["position", "positions"]))
            }
            if let gain = result.unrealizedGain {
                figures.append(ToolFigure(label: "Unrealized gain", value: gain, unit: unit, basis: .estimated, subjects: ["gain", "gains", "loss", "losses"]))
            }
            if let gain = result.actualTradesGain {
                figures.append(ToolFigure(label: "Gain from recorded trades", value: gain, unit: unit, basis: .calculated, subjects: ["trades"]))
            }
            for (label, value, unit) in [("Annual return from trades", result.actualTradesXIRR.map { $0 * 100 }, ToolFigure.Unit.percent),
                                         ("Largest drop, past year", result.modeledMaxDrawdown.map { $0 * 100 }, .percent),
                                         ("Volatility, past year", result.modeledVolatility.map { $0 * 100 }, .percent),
                                         ("Beta, past year", result.modeledBeta, .ratio)] {
                guard let value, value.isFinite else { continue }
                figures.append(ToolFigure(label: label, value: FinancialRounding.round(Decimal(value), scale: 4, mode: .plain), unit: unit,
                                          basis: label.hasPrefix("Annual") ? .calculated : .modeled,
                                          subjects: [["Annual": "return", "Largest": "drop", "Volatility": "volatility"][label.split(separator: " ").first.map(String.init) ?? ""] ?? "beta"]))
            }
            if let reason = result.modeledUnavailableReason { notes.append("Risk measures aren’t available. \(reason)") }
            if result.quotedPositionCount < result.totalPositionCount {
                notes.append("\(result.quotedPositionCount) of \(result.totalPositionCount) positions have a saved market price. The rest use imported values.")
            }
            notes += result.actualTradesIssues
        }
        let accountIDs = Set(result.investmentAccounts.map(\.id))
        let positions = PortfolioAnalysis(holdings: snapshot.holdings.filter { accountIDs.contains($0.accountID) }, data: snapshot.portfolio)
            .positions.sorted { ($0.value ?? 0) > ($1.value ?? 0) }
        if let code = units.singleKnownCode {
            figures += positions.prefix(10).compactMap { position in
                position.value.map {
                    ToolFigure(label: position.holding.symbol, value: $0, unit: .money(code), basis: .estimated,
                               subjects: [position.holding.symbol, position.holding.name], isDetail: true)
                }
            }
        }
        let quoteDay = result.latestQuoteDate.map { LedgerDay(from: $0, in: policy.calendar) }
        let latest = [recorded, quoteDay].compactMap { $0 }.max()
        let isOld = latest.map { $0.daysCount(through: today) - 1 > policy.staleObservationDays } ?? true
        var output = evidence(
            request, headline: headline, period: quoteDay.map { "Prices saved \($0.isoString)" } ?? "Imported values",
            completeness: units.singleKnownCode == nil ? .missing
                : result.quotedPositionCount < result.totalPositionCount || isOld ? .partial : .complete,
            calculation: "Imported account values, shown separately from saved prices and modeled risk. Pending trades are not added."
        )
        output.figures = figures
        output.notes = notes
        output.hasStaleInputs = isOld && !result.investmentAccounts.isEmpty
        if output.hasStaleInputs { output.notes.append("These values are more than \(policy.staleObservationDays) days old. Import a newer file or refresh prices in Portfolio.") }
        let rows = positions.prefix(Self.rowLimit).map { position in
            ["Holding": position.holding.symbol, "Name": position.holding.name,
             "Value": position.value.map { ToolFormat.money($0, units.singleKnownCode ?? policy.defaultCurrency) } ?? "Unavailable"]
        }
        let names = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.name) })
        return ToolResult(evidence: output, rows: rows, totalRows: positions.count, support: ToolSupport(positions: positions.map { position in
            ToolSupport.Position(symbol: position.holding.symbol, name: position.holding.name, account: names[position.holding.accountID] ?? "Unknown",
                                 value: position.value, priced: position.quoteDate.map { LedgerDay(from: $0, in: policy.calendar) })
        }))
    }
}
