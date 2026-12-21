import Foundation

enum FinancialToolName: String, Codable, CaseIterable, Sendable {
    case overview, balances, transactions, spending, runway, portfolio
    case compareSpending = "compare_spending"

    var title: String {
        switch self {
        case .overview: "Overview"
        case .balances: "Recorded balances"
        case .transactions: "Transaction search"
        case .spending: "Income and spending"
        case .compareSpending: "Period comparison"
        case .runway: "Emergency runway"
        case .portfolio: "Portfolio"
        }
    }
}

/// A read the app can perform. Nothing here grants access. `ReviewPolicy` decides that.
struct FinancialToolRequest: Codable, Equatable, Sendable {
    enum Measure: String, Codable, Sendable { case spending, income, surplus, savingsRate }
    enum Grouping: String, Codable, Sendable { case category, merchant }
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

    var display: String {
        switch unit {
        case .money(let code): ToolFormat.money(value, code)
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
}

struct ToolResult: Sendable {
    var evidence: ToolEvidence
    var rows: [[String: String]] = []
    var totalRows = 0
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

    static let live = FinancialToolbox(load: { try await DatabaseManager.shared.readLedgerSnapshot() })
}

enum ToolFormat {
    static func money(_ value: Decimal, _ code: String) -> String { value.formatted(.currency(code: code)) }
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

    private var snapshot: FinancialLedgerSnapshot { read.snapshot }
    private var today: LedgerDay { LedgerDay(from: now, in: policy.calendar) }

    func run(_ request: FinancialToolRequest) -> ToolResult {
        switch request.tool {
        case .overview: overview(request)
        case .balances: balances(request)
        case .transactions: transactions(request)
        case .spending: spending(request)
        case .compareSpending: comparison(request)
        case .runway: runway(request)
        case .portfolio: portfolio(request)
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

    private func evidence(
        _ request: FinancialToolRequest, headline: String, period: String,
        completeness: CoverageCompleteness, calculation: String
    ) -> ToolEvidence {
        ToolEvidence(
            tool: request.tool, headline: headline, period: period, accounts: accountsLabel(request),
            asOf: today.isoString, retrievedAt: now, ledgerRevision: read.revision,
            completeness: completeness, calculation: calculation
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
        return ToolResult(evidence: output, rows: rows, totalRows: rows.count)
    }

    private func netWorthFigures(_ result: RecordedNetWorthResult, code: String) -> [ToolFigure] {
        guard let net = result.combinedNetWorth, let assets = result.combinedAssetsTotal,
              let owed = result.combinedLiabilitiesOwed else { return [] }
        return [
            ToolFigure(label: "Net worth", value: net, unit: .money(code), basis: .recorded, subjects: ["net worth"]),
            ToolFigure(label: "Assets", value: assets, unit: .money(code), basis: .recorded, subjects: ["assets"]),
            ToolFigure(label: "Owed", value: owed, unit: .money(code), basis: .recorded, subjects: ["owe", "owed", "debt", "debts", "liabilities"])
        ]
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
        if let code = worth.currencyResolution.singleKnownCode, let net = worth.combinedNetWorth {
            parts.append("Your recorded net worth is \(ToolFormat.money(net, code)).")
            figures += netWorthFigures(worth, code: code)
        } else {
            parts.append("A combined net worth isn’t available.")
        }
        if let single = flow.singleCurrencyResult, flow.coverage.completeness != .missing {
            let code = single.currency.description
            parts.append("In \(scope.label) you had \(ToolFormat.money(single.income, code)) of income and spent \(ToolFormat.money(single.netExpenses, code)).")
            figures += flowFigures(single)
            if single.netExpenses < 0 { parts[parts.count - 1] = "In \(scope.label) you had \(ToolFormat.money(single.income, code)) of income, and refunds were \(ToolFormat.money(-single.netExpenses, code)) more than purchases." }
            if let warning = flow.misfiledDeposits { parts.append(warning.message) }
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

    private func flowFigures(_ result: CashFlowCurrencyResult) -> [ToolFigure] {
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
        return figures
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
            figures = flowFigures(flow)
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
                    if completeness == .complete { completeness = .partial }
                }
                figures += flow.categoryTotals.prefix(12).map {
                    ToolFigure(label: $0.category, value: $0.netExpenses, unit: unit, basis: .posted, subjects: [$0.category], isDetail: true)
                }
            }
        }
        var output = evidence(request, headline: headline, period: scope.label, completeness: completeness, calculation: calculation)
        output.figures = figures
        output.notes = notes
        let support = narrowed == nil && request.measure == .income
            ? TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: flowFilter(request), policy: policy)
                .filter { $0.flowKind == .income && $0.transaction.amount >= 0 }
            : breakdown.rows
        return ToolResult(evidence: output, rows: rows(support), totalRows: support.count)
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

    private func comparison(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Posted purchases less refunds in each period. Transfers and pending items are left out. A period still in progress is compared with the same number of days."
        guard let scopes = SpendingAnalysis.comparisonScopes(
            current: request.period ?? .currentMonthToDate, baseline: request.baseline, snapshot: snapshot, asOf: now, policy: policy
        ) else {
            return ToolResult(evidence: evidence(request, headline: "There is no earlier period to compare with.",
                                                 period: "All time", completeness: .missing, calculation: calculation))
        }
        func breakdown(_ scope: LedgerDateScope) -> SpendingBreakdown {
            SpendingAnalysis.breakdown(snapshot: snapshot, scope: scope, asOf: now, filter: flowFilter(request),
                                       category: request.category, merchant: request.merchant, policy: policy)
        }
        let current = breakdown(scopes.current), baseline = breakdown(scopes.baseline)
        let period = "\(scopes.current.label) and \(scopes.baseline.label)"
        let codes = Set([current, baseline].compactMap { $0.currency?.description })
        // An empty period has no currency of its own. One that mixes currencies can't be compared.
        guard codes.count == 1, let code = codes.first,
              [current, baseline].allSatisfy({ $0.currency != nil || $0.rows.isEmpty && $0.flow.byCurrency.allSatisfy { $0.postedMovement.transactionCount == 0 } }) else {
            let message = current.flow.currencyResolution.explanation ?? baseline.flow.currencyResolution.explanation
            return ToolResult(evidence: evidence(request, headline: message ?? "These periods can’t be compared in one currency.",
                                                 period: period, completeness: .mixedCurrencies, calculation: calculation))
        }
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
        let emptyPeriods = [(current, scopes.current), (baseline, scopes.baseline)]
            .filter { $0.0.flow.coverage.completeness == .missing }.map(\.1.label)
        var headline = "\(noun) was \(ToolFormat.money(delta.current, code)) in \(scopes.current.label) and \(ToolFormat.money(delta.baseline, code)) in \(scopes.baseline.label), "
        if delta.difference == 0 { headline += "the same amount." }
        else { headline += "\(delta.difference > 0 ? "up" : "down") \(ToolFormat.money(abs(delta.difference), code))\(percent(delta))." }
        if emptyPeriods.count == 2 { headline = "Nothing is posted in either period." }
        if subject(request) == nil {
            for (item, scope) in [(current, scopes.current), (baseline, scopes.baseline)] {
                if let warning = item.flow.misfiledDeposits { headline += " In \(scope.label), \(warning.message)" }
            }
        }

        let subjects = [request.category, request.merchant].compactMap { $0 }
            + (measuresIncome ? ["income", "earned"] : ["spending", "spent", "spend"])
        var figures = [
            ToolFigure(label: scopes.current.label, value: delta.current, unit: unit, basis: .posted, subjects: subjects),
            ToolFigure(label: scopes.baseline.label, value: delta.baseline, unit: unit, basis: .posted, subjects: subjects),
            ToolFigure(label: "Change", value: delta.difference, unit: unit, basis: .calculated, subjects: subjects, isChange: true)
        ]
        if let change = delta.percentChange {
            figures.append(ToolFigure(label: "Percent change", value: change, unit: .percent, basis: .calculated, subjects: subjects, isChange: true))
        }
        if !measuresIncome {
            for change in changes(current, baseline, byMerchant: subject(request) != nil).prefix(6) {
                for (label, value, isChange) in [("\(change.name), later", change.current, false),
                                                 ("\(change.name), earlier", change.baseline, false),
                                                 ("\(change.name), change", change.current - change.baseline, true)] {
                    figures.append(ToolFigure(label: label, value: value, unit: unit, basis: isChange ? .calculated : .posted,
                                              subjects: [change.name], isDetail: true, isChange: isChange))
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
        output.notes = flowNotes(current.flow)
        if delta.percentChange == nil, delta.difference != 0 {
            output.notes.append("There is no percentage because the earlier amount is zero.")
        }
        for label in emptyPeriods { output.notes.append("Nothing is posted in \(label), so a statement may be missing.") }
        for note in flowNotes(baseline.flow) where note.hasPrefix("Not counted because") {
            output.notes.append("In \(scopes.baseline.label): " + note)
        }
        let support = measuresIncome ? [] : current.rows + baseline.rows
        return ToolResult(evidence: output, rows: rows(support), totalRows: support.count)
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
                               basis: .posted, subjects: [$0.transaction.merchant], isDetail: true)
                }
            }
            headline += "."
        }
        var output = evidence(request, headline: headline, period: scope.label, completeness: matches.isEmpty ? .missing : .complete,
                              calculation: "Posted transactions, including transfers unless you asked for purchases. Totals cover every match, even when the list is shortened.")
        // A substring such as "in" is too common to identify a figure.
        output.figures = figures.map { var item = $0; if !item.isDetail, item.subjects.count == 1 { item.subjects = [] }; return item }
        if let message = units.explanation { output.notes.append(message) }
        if scope.isPartial { output.notes.append("This period is still in progress.") }
        return ToolResult(evidence: output, rows: rows(matches), totalRows: matches.count)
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
                           subjects: [$0.month.label()], isDetail: true)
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
        return ToolResult(evidence: output, rows: rows, totalRows: positions.count)
    }
}
