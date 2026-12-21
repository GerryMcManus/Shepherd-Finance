import Foundation

struct MerchantTotal: Equatable, Sendable {
    let merchant: String
    let netSpending: Decimal
    let purchaseCount: Int
}

/// Spending for one period, narrowed to a category, a merchant or both.
struct SpendingBreakdown: Sendable {
    let flow: CashFlowResult
    let currency: CurrencyUnit?
    let gross: Decimal
    let refunds: Decimal
    let net: Decimal
    /// Money out with no category that is part of `net`. Only merchant views include it.
    let uncategorizedIncluded: Decimal
    let rows: [ClassifiedTransaction]
    let merchants: [MerchantTotal]

    var purchaseCount: Int { rows.filter { $0.transaction.amount < 0 }.count }
}

enum SpendingAnalysis {
    /// Without a merchant, totals are exactly the dashboard's classified expenses. A merchant
    /// view also counts that merchant's uncategorized purchases, because its name identifies them.
    static func breakdown(
        snapshot: FinancialLedgerSnapshot,
        scope: LedgerDateScope,
        asOf now: Date,
        filter: FinancialAccountFilter = .allIncludingInactive,
        category: String? = nil,
        merchant: String? = nil,
        includeUncategorized: Bool = false,
        policy: FinancialCalculationPolicy
    ) -> SpendingBreakdown {
        let flow = CashFlowCalculator.calculate(
            snapshot: snapshot, scope: scope, asOf: now, filter: filter, policy: policy, includeComparison: false
        )
        let countsUncategorized = category == nil && (merchant != nil || includeUncategorized)
        let key = category.map(TransactionClassifier.normalizedKey)
        let rows = TransactionClassifier.classified(snapshot: snapshot, scope: scope, filter: filter, policy: policy)
            .filter { row in
                let spending = row.flowKind == .expense || row.flowKind == .refund
                let uncategorized = row.flowKind == .unclassified && row.transaction.amount < 0
                guard spending || (countsUncategorized && uncategorized) else { return false }
                if let key, row.canonicalCategory.map(TransactionClassifier.normalizedKey) != key { return false }
                if let merchant, !row.transaction.merchant.localizedCaseInsensitiveContains(merchant) { return false }
                return true
            }
        let currency = flow.currencyResolution.singleKnownCode.map(CurrencyUnit.code)
        let gross = rows.reduce(Decimal.zero) { $0 + max(0, -$1.transaction.amount) }
        let refunds = rows.reduce(Decimal.zero) { $0 + max(0, $1.transaction.amount) }
        let uncategorized = rows.filter { $0.flowKind == .unclassified }
            .reduce(Decimal.zero) { $0 - $1.transaction.amount }
        let merchants = Dictionary(grouping: rows) { TransactionClassifier.normalizedKey($0.transaction.merchant) }
            .values.map { group in
                MerchantTotal(
                    merchant: group[0].transaction.merchant,
                    netSpending: FinancialRounding.normalizedZero(group.reduce(Decimal.zero) { $0 - $1.transaction.amount }),
                    purchaseCount: group.filter { $0.transaction.amount < 0 }.count
                )
            }
            .sorted { ($1.netSpending, $0.merchant) < ($0.netSpending, $1.merchant) }
        return SpendingBreakdown(
            flow: flow, currency: currency, gross: gross, refunds: refunds,
            net: FinancialRounding.normalizedZero(gross - refunds),
            uncategorizedIncluded: uncategorized, rows: rows, merchants: merchants
        )
    }

    /// Picks the later period first and compares only the elapsed part of a period still in progress.
    static func comparisonScopes(
        current: LedgerDatePreset, baseline: LedgerDatePreset?,
        snapshot: FinancialLedgerSnapshot, asOf now: Date, policy: FinancialCalculationPolicy
    ) -> (current: LedgerDateScope, baseline: LedgerDateScope)? {
        let calendar = policy.calendar
        func resolve(_ preset: LedgerDatePreset) -> LedgerDateScope {
            let bounds = snapshot.dataDayBounds(policy: policy)
            return LedgerCalendar.resolveScope(preset, asOf: now, calendar: calendar,
                                               earliestDataDay: bounds.earliest, latestDataDay: bounds.latest)
        }
        var later = resolve(current)
        guard let baseline else {
            return later.comparisonScope.map {
                (later, CashFlowCalculator.baselineScope($0, timeZoneIdentifier: later.timeZoneIdentifier))
            }
        }
        var earlier = resolve(baseline)
        guard let firstStart = earlier.startDay, let secondStart = later.startDay else { return nil }
        if firstStart > secondStart { swap(&earlier, &later) }
        guard later.isPartial, let elapsed = later.elapsedDays,
              let start = earlier.startDay, let end = earlier.endDay else { return (later, earlier) }
        if let matching = later.comparisonScope, matching.startDay == start {
            return (later, CashFlowCalculator.baselineScope(matching, timeZoneIdentifier: later.timeZoneIdentifier))
        }
        let trimmedEnd = min(end, start.addingDays(elapsed - 1))
        guard trimmedEnd < end else { return (later, earlier) }
        let trimmed = LedgerComparisonScope(
            startDay: start, endDay: trimmedEnd,
            localStart: start.startOfDay(in: calendar), localExclusiveEnd: trimmedEnd.exclusiveNextDayStart(in: calendar),
            dayCount: elapsed, isPartialElapsed: true,
            label: "\(start.isoString) to \(trimmedEnd.isoString) (elapsed comparison)"
        )
        return (later, CashFlowCalculator.baselineScope(trimmed, timeZoneIdentifier: later.timeZoneIdentifier))
    }
}

/// Deposits that lower spending because their category is for spending, when that looks like a mistake.
enum MisfiledDeposits {
    static let warningCode = "deposits_counted_as_refunds"
    private static let pay = #"\b(payroll|salary|wages|pay ?check|direct dep(osit)?|dir dep)\b"#

    /// Flags pay, or every refund when a period has more refunds than purchases.
    static func warning(in rows: [ClassifiedTransaction]) -> CalculationWarning? {
        let refunds = rows.filter { $0.flowKind == .refund && $0.transaction.amount > 0 }
        let net = rows.filter { $0.flowKind == .expense || $0.flowKind == .refund }.reduce(Decimal.zero) { $0 - $1.transaction.amount }
        let suspects = net < 0 ? refunds : refunds.filter {
            let text = $0.transaction.merchant.lowercased()
            return text.range(of: pay, options: .regularExpression) != nil && !text.contains("refund")
        }
        func total(_ rows: [ClassifiedTransaction]) -> Decimal { rows.reduce(0) { $0 + $1.transaction.amount } }
        let largest = Dictionary(grouping: suspects) { "\($0.transaction.merchant.lowercased())|\($0.canonicalCategory ?? "")" }
            .values.max { (total($0), $1[0].transaction.merchant) < (total($1), $0[0].transaction.merchant) }
        guard let largest, let first = largest.first else { return nil }
        let amount = total(largest).formatted(.currency(code: first.currency.description).locale(Locale(identifier: "en_US")))
        let category = first.canonicalCategory.map { " under “\($0)”" } ?? ""
        return CalculationWarning(
            code: warningCode, severity: .warning,
            message: "\(amount) from \(first.transaction.merchant) is filed\(category), so it counts as a refund and lowers your spending. If it’s pay or other income, set its category to Income."
        )
    }
}

extension CashFlowResult {
    var misfiledDeposits: CalculationWarning? { coverage.warnings.first { $0.code == MisfiledDeposits.warningCode } }
}
