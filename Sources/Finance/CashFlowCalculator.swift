import Foundation

struct CategoryTotal: Equatable, Codable, Sendable, Identifiable {
    var id: String { category }
    let category: String
    let grossExpenses: Decimal
    let refunds: Decimal
    let netExpenses: Decimal
    let purchaseCount: Int
    let refundCount: Int
    let transactionCount: Int
    let isEssential: Bool
    let shareOfNetExpenses: Decimal?
    let transactionIDs: [UUID]
}

struct UnclassifiedSummary: Equatable, Codable, Sendable {
    let inflows: Decimal
    let outflows: Decimal
    let net: Decimal
    let inflowCount: Int
    let outflowCount: Int
    let transactionIDs: [UUID]
}

struct PostedMovementSummary: Equatable, Codable, Sendable {
    let totalNetMovement: Decimal
    let totalInflows: Decimal
    let totalOutflows: Decimal
    let operatingNet: Decimal
    let transferInflows: Decimal
    let transferOutflows: Decimal
    let transferNet: Decimal
    let financingInflows: Decimal
    let financingOutflows: Decimal
    let financingNet: Decimal
    let assetTradeInflows: Decimal
    let assetTradeOutflows: Decimal
    let assetTradeNet: Decimal
    let unclassifiedInflows: Decimal
    let unclassifiedOutflows: Decimal
    let unclassifiedNet: Decimal
    let transactionCount: Int
}

struct PendingCashFlowSummary: Equatable, Codable, Sendable {
    let pendingOutflows: Decimal
    let pendingInflows: Decimal
    let pendingTransferOutflows: Decimal
    let pendingTransferInflows: Decimal
    let pendingCount: Int
    let stalePendingCount: Int
    let duplicateMatchWarningCount: Int
    let pendingIDs: [UUID]
}

enum SavingsRateUnavailableReason: Equatable, Codable, Sendable {
    case nonPositiveIncome(income: Decimal)
    case insufficientCoverage(detail: String)
    case mixedOrUnknownCurrencies(detail: String)

    var explanation: String {
        switch self {
        case .nonPositiveIncome(let income):
            return "Operating savings rate is unavailable because external income in this period is \(income) (must be positive)."
        case .insufficientCoverage(let detail):
            return "Operating savings rate is unavailable due to insufficient coverage: \(detail)"
        case .mixedOrUnknownCurrencies(let detail):
            return detail
        }
    }
}

struct SavingsRateResult: Equatable, Codable, Sendable {
    /// Decimal fraction (e.g. `0.6375` for 63.75%; negative values preserved).
    let rate: Decimal?
    /// Percentage value (`63.75` for 63.75%; negative values preserved).
    let percentage: Decimal?
    let measureLabel: String
    let unavailableReason: SavingsRateUnavailableReason?

    var isAvailable: Bool { rate != nil }
}

struct CashFlowCurrencyResult: Equatable, Codable, Sendable, Identifiable {
    var id: String { currency.description }
    let currency: CurrencyUnit
    let income: Decimal
    let grossExpenses: Decimal
    let identifiedRefunds: Decimal
    let netExpenses: Decimal
    let operatingSurplus: Decimal
    let grossSpendingIncludingPending: Decimal
    let categoryTotals: [CategoryTotal]
    let unclassified: UnclassifiedSummary
    let postedMovement: PostedMovementSummary
    let pending: PendingCashFlowSummary
    let savingsRate: SavingsRateResult
    let unresolvedTransferOutflowImpact: Decimal
    let unresolvedTransferInflowImpact: Decimal
    let unresolvedTransferCandidateCount: Int
}

struct PeriodComparisonMetricDelta: Equatable, Codable, Sendable {
    let current: Decimal
    let baseline: Decimal
    let difference: Decimal
    let percentChange: Decimal?
    let baselineZeroExplanation: String?

    static func between(
        current: Decimal, baseline: Decimal, metricName: String, baselineLabel: String
    ) -> PeriodComparisonMetricDelta {
        let difference = FinancialRounding.normalizedZero(current - baseline)
        return PeriodComparisonMetricDelta(
            current: current,
            baseline: baseline,
            difference: difference,
            percentChange: baseline == 0 ? nil : FinancialRounding.normalizedZero((difference / abs(baseline)) * 100),
            baselineZeroExplanation: baseline == 0
                ? "Baseline \(metricName) in \(baselineLabel) is 0; percentage change is unavailable." : nil
        )
    }
}

struct CashFlowComparisonResult: Equatable, Codable, Sendable {
    let comparisonScope: LedgerComparisonScope
    let currency: CurrencyUnit?
    let income: PeriodComparisonMetricDelta?
    let netExpenses: PeriodComparisonMetricDelta?
    let operatingSurplus: PeriodComparisonMetricDelta?
    let warnings: [CalculationWarning]
}

struct CashFlowResult: Equatable, Codable, Sendable {
    let scope: LedgerDateScope
    let currencyResolution: CurrencyResolution
    let singleCurrencyResult: CashFlowCurrencyResult?
    let byCurrency: [CashFlowCurrencyResult]
    let comparison: CashFlowComparisonResult?
    let coverage: CoverageReport
}

enum CashFlowCalculator {
    static func baselineScope(_ comparison: LedgerComparisonScope, timeZoneIdentifier: String) -> LedgerDateScope {
        LedgerDateScope(
            preset: .custom(start: comparison.startDay, end: comparison.endDay),
            startDay: comparison.startDay,
            endDay: comparison.endDay,
            localStart: comparison.localStart,
            localExclusiveEnd: comparison.localExclusiveEnd,
            timeZoneIdentifier: timeZoneIdentifier,
            isPartial: comparison.isPartialElapsed,
            elapsedDays: comparison.dayCount,
            totalPeriodDays: comparison.dayCount,
            label: comparison.label,
            comparisonScope: nil,
            isValid: true,
            validationMessage: nil
        )
    }

    static func calculate(
        snapshot: FinancialLedgerSnapshot,
        preset: LedgerDatePreset = .currentMonthToDate,
        asOf now: Date = Date(),
        filter: FinancialAccountFilter = .allIncludingInactive,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy(),
        includeComparison: Bool = true
    ) -> CashFlowResult {
        let cal = policy.calendar
        let bounds = snapshot.dataDayBounds(policy: policy)
        let scope = LedgerCalendar.resolveScope(
            preset,
            asOf: now,
            calendar: cal,
            earliestDataDay: bounds.earliest,
            latestDataDay: bounds.latest
        )
        return calculate(
            snapshot: snapshot,
            scope: scope,
            asOf: now,
            filter: filter,
            policy: policy,
            includeComparison: includeComparison
        )
    }

    static func calculate(
        snapshot: FinancialLedgerSnapshot,
        scope: LedgerDateScope,
        asOf now: Date = Date(),
        filter: FinancialAccountFilter = .allIncludingInactive,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy(),
        includeComparison: Bool = true
    ) -> CashFlowResult {
        let cal = policy.calendar
        let asOfDay = LedgerDay(from: now, in: cal)
        let accountMap = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0) })
        let confirmedTransfers = snapshot.confirmedTransferTransactionIDs()
        let mergedRoles = TransactionClassifier.mergedCategoryRoles(policy: policy, records: snapshot.categories)

        let matchingAccounts = snapshot.accounts.filter { filter.matchesKindAndID($0) }
        var includedAccounts: [Account] = []
        var excludedInactive: [Account] = []
        var warnings: [CalculationWarning] = []

        for account in matchingAccounts {
            let active = snapshot.isAccountActive(account, on: scope.endDay ?? asOfDay)
            if !filter.includeInactive && !active {
                excludedInactive.append(account)
            } else {
                includedAccounts.append(account)
            }
        }
        let includedIDs = Set(includedAccounts.map(\.id))

        let scopedPosted = snapshot.transactions.filter { tx in
            includedIDs.contains(tx.accountID)
                && LedgerCalendar.contains(date: tx.postedAt, in: scope, interpretation: policy.dateInterpretation, calendar: cal)
        }

        let classified = scopedPosted.map { tx in
            TransactionClassifier.classify(
                tx,
                snapshot: snapshot,
                accountMap: accountMap,
                confirmedTransferIDs: confirmedTransfers,
                mergedRoles: mergedRoles,
                policy: policy
            )
        }

        // Guard against double-counting already matched pending items if caller passed raw pending rows.
        let openPendingCandidates = snapshot.pendingTransactions.filter { item in
            !snapshot.matchedPendingIDs.contains(item.id)
                && includedIDs.contains(item.accountID)
                && LedgerCalendar.contains(date: item.day, in: scope, interpretation: policy.dateInterpretation, calendar: cal)
        }
        let pendingReviews = ReconciliationEngine().reviews(openPendingCandidates, available: scopedPosted)
        let autoMatchedPendingIDs = Set(pendingReviews.filter { $0.automatic != nil }.map(\.id))
        if !autoMatchedPendingIDs.isEmpty {
            warnings.append(CalculationWarning(
                code: "pending_auto_matched_excluded",
                severity: .warning,
                message: "Excluded \(autoMatchedPendingIDs.count) pending item(s) that already match a posted transaction in this period to prevent double-counting."
            ))
        }
        let openPending = openPendingCandidates.filter { !autoMatchedPendingIDs.contains($0.id) }

        // Check coverage across active spending/cash accounts in filter.
        var missingCoverageAccountIDs: [UUID] = []
        var accountStatuses: [AccountScopeStatus] = []
        for account in includedAccounts {
            let txCount = scopedPosted.filter { $0.accountID == account.id }.count
            let pendingCount = openPending.filter { $0.accountID == account.id }.count
            let obsCount = snapshot.balanceObservations.filter { $0.accountID == account.id }.count
            let (unit, mismatch) = snapshot.resolvedAccountCurrency(for: account.id, policy: policy)
            if mismatch {
                warnings.append(CalculationWarning(
                    code: "currency_mismatch_account",
                    severity: .blocking,
                    message: "Account \(account.name) has mixed observation currencies.",
                    accountID: account.id
                ))
            }

            if let expectation = snapshot.accountCoverage[account.id] {
                if expectation.hasExplicitGap {
                    missingCoverageAccountIDs.append(account.id)
                    warnings.append(CalculationWarning(
                        code: "explicit_coverage_gap",
                        severity: .warning,
                        message: expectation.note ?? "Account \(account.name) has incomplete statement coverage for \(scope.label).",
                        accountID: account.id
                    ))
                } else if let sDay = scope.startDay, let eDay = scope.endDay {
                    let fromOk = expectation.coveredFrom.map { $0 <= sDay } ?? true
                    let thruOk = expectation.coveredThrough.map { $0 >= eDay } ?? true
                    if !fromOk || !thruOk {
                        missingCoverageAccountIDs.append(account.id)
                        warnings.append(CalculationWarning(
                            code: "partial_statement_coverage",
                            severity: .warning,
                            message: expectation.note ?? "Statement coverage for \(account.name) does not span all of \(scope.label).",
                            accountID: account.id
                        ))
                    }
                }
            }

            accountStatuses.append(AccountScopeStatus(
                accountID: account.id,
                name: account.name,
                kind: account.kind,
                isActive: snapshot.isAccountActive(account, on: scope.endDay ?? asOfDay),
                currency: unit,
                included: true,
                exclusionReason: nil,
                observationCount: obsCount,
                transactionCount: txCount,
                pendingCount: pendingCount
            ))
        }

        // Unresolved transfer candidate impacts scoped to this period's transactions.
        let scopedTxIDs = Set(scopedPosted.map(\.id))
        let scopedUnresolvedCandidates = snapshot.transferCandidates.filter { candidate in
            candidate.isOpen && (
                candidate.outflowID.map(scopedTxIDs.contains) == true
                || candidate.secondaryOutflowID.map(scopedTxIDs.contains) == true
                || candidate.inflowID.map(scopedTxIDs.contains) == true
            )
        }

        // Group items by currency.
        var allUnits = Set(classified.map(\.currency))
        allUnits.formUnion(openPending.map { snapshot.resolvedPendingCurrency(for: $0, policy: policy) })
        if allUnits.isEmpty && !includedAccounts.isEmpty {
            allUnits.formUnion(includedAccounts.map { snapshot.resolvedAccountCurrency(for: $0.id, policy: policy).unit })
        }
        let currencyResolution = CurrencyResolution.resolve(allUnits)
        if let explanation = currencyResolution.explanation {
            warnings.append(CalculationWarning(
                code: "mixed_or_unknown_currencies",
                severity: .blocking,
                message: explanation
            ))
        }

        let sortedUnits = allUnits.sorted()
        let perCurrencyResults: [CashFlowCurrencyResult] = sortedUnits.map { unit in
            let unitClassified = classified.filter { $0.currency == unit }
            let unitPending = openPending.filter { snapshot.resolvedPendingCurrency(for: $0, policy: policy) == unit }
            return buildCurrencyResult(
                currency: unit,
                classified: unitClassified,
                openPending: unitPending,
                duplicateMatchWarningCount: autoMatchedPendingIDs.count,
                unresolvedCandidates: scopedUnresolvedCandidates,
                snapshot: snapshot,
                asOfDay: asOfDay,
                scope: scope,
                missingCoverageAccountIDs: missingCoverageAccountIDs,
                currencyResolution: currencyResolution,
                policy: policy
            )
        }

        if let sole = perCurrencyResults.first, perCurrencyResults.count == 1 {
            if sole.unclassified.inflowCount > 0 || sole.unclassified.outflowCount > 0 {
                warnings.append(CalculationWarning(
                    code: "unclassified_transactions_present",
                    severity: .info,
                    message: "Scope includes \(sole.unclassified.inflowCount) unclassified inflow(s) (\(sole.unclassified.inflows)) and \(sole.unclassified.outflowCount) unclassified outflow(s) (\(sole.unclassified.outflows))."
                ))
            }
            if let warning = MisfiledDeposits.warning(in: classified) { warnings.append(warning) }
            if sole.netExpenses < 0 {
                warnings.append(CalculationWarning(
                    code: "refund_exceeds_gross_expenses",
                    severity: .info,
                    message: "Identified refunds (\(sole.identifiedRefunds)) exceed gross purchases (\(sole.grossExpenses)) in \(scope.label), producing negative net expenses (\(sole.netExpenses))."
                ))
            }
            if sole.unresolvedTransferCandidateCount > 0 {
                warnings.append(CalculationWarning(
                    code: "unresolved_transfers_present",
                    severity: .warning,
                    message: "\(sole.unresolvedTransferCandidateCount) unreviewed transfer/card-payment candidate(s) in \(scope.label) (outflow impact \(sole.unresolvedTransferOutflowImpact), inflow impact \(sole.unresolvedTransferInflowImpact))."
                ))
            }
        }

        let completeness: CoverageCompleteness
        if case .mixed = currencyResolution {
            completeness = .mixedCurrencies
        } else if case .unknown = currencyResolution {
            completeness = .mixedCurrencies
        } else if !scope.isValid || (scopedPosted.isEmpty && openPending.isEmpty) {
            completeness = .missing
        } else if !missingCoverageAccountIDs.isEmpty || scope.isPartial {
            completeness = .partial
        } else {
            completeness = .complete
        }

        let coverage = CoverageReport(
            completeness: completeness,
            accountStatuses: accountStatuses,
            missingAccountIDs: missingCoverageAccountIDs,
            staleAccountIDs: [],
            unknownSignAccountIDs: [],
            excludedInactiveAccountIDs: excludedInactive.map(\.id),
            currencyResolution: currencyResolution,
            warnings: warnings
        )

        let singleResult: CashFlowCurrencyResult? = (currencyResolution.singleKnownCode != nil && perCurrencyResults.count == 1)
            ? perCurrencyResults.first
            : nil

        let comparison: CashFlowComparisonResult?
        if includeComparison, let compScope = scope.comparisonScope {
            let baselineDateScope = baselineScope(compScope, timeZoneIdentifier: scope.timeZoneIdentifier)
            let baselineResult = calculate(
                snapshot: snapshot,
                scope: baselineDateScope,
                asOf: now,
                filter: filter,
                policy: policy,
                includeComparison: false
            )
            comparison = buildComparison(
                current: singleResult,
                baseline: baselineResult.singleCurrencyResult,
                comparisonScope: compScope
            )
        } else {
            comparison = nil
        }

        return CashFlowResult(
            scope: scope,
            currencyResolution: currencyResolution,
            singleCurrencyResult: singleResult,
            byCurrency: perCurrencyResults,
            comparison: comparison,
            coverage: coverage
        )
    }

    private static func buildCurrencyResult(
        currency: CurrencyUnit,
        classified: [ClassifiedTransaction],
        openPending: [PendingTransaction],
        duplicateMatchWarningCount: Int,
        unresolvedCandidates: [TransferCandidate],
        snapshot: FinancialLedgerSnapshot,
        asOfDay: LedgerDay,
        scope: LedgerDateScope,
        missingCoverageAccountIDs: [UUID],
        currencyResolution: CurrencyResolution,
        policy: FinancialCalculationPolicy
    ) -> CashFlowCurrencyResult {
        var income: Decimal = 0
        var grossExpenses: Decimal = 0
        var identifiedRefunds: Decimal = 0

        var transferIn: Decimal = 0
        var transferOut: Decimal = 0
        var financingIn: Decimal = 0
        var financingOut: Decimal = 0
        var tradeIn: Decimal = 0
        var tradeOut: Decimal = 0
        var unclassifiedIn: Decimal = 0
        var unclassifiedOut: Decimal = 0
        var unclassifiedInCount = 0
        var unclassifiedOutCount = 0
        var unclassifiedIDs: [UUID] = []

        var totalNetMovement: Decimal = 0
        var totalInflows: Decimal = 0
        var totalOutflows: Decimal = 0

        struct CategoryBucket {
            var label: String
            var gross: Decimal = 0
            var refunds: Decimal = 0
            var purchaseCount: Int = 0
            var refundCount: Int = 0
            var isEssential: Bool = false
            var ids: [UUID] = []
        }
        var categoryBuckets: [String: CategoryBucket] = [:]

        func recordExpenseCategory(label: String, isEssential: Bool, grossAdd: Decimal, refundAdd: Decimal, txID: UUID) {
            let key = TransactionClassifier.normalizedKey(label)
            var bucket = categoryBuckets[key] ?? CategoryBucket(label: label, isEssential: isEssential)
            bucket.gross += grossAdd
            bucket.refunds += refundAdd
            if grossAdd > 0 { bucket.purchaseCount += 1 }
            if refundAdd > 0 { bucket.refundCount += 1 }
            bucket.isEssential = bucket.isEssential || isEssential
            bucket.ids.append(txID)
            categoryBuckets[key] = bucket
        }

        for item in classified {
            let amt = item.transaction.amount
            totalNetMovement += amt
            if amt > 0 { totalInflows += amt }
            if amt < 0 { totalOutflows += -amt }

            switch item.flowKind {
            case .income:
                if amt >= 0 {
                    income += amt
                } else {
                    grossExpenses += -amt
                    recordExpenseCategory(
                        label: item.canonicalCategory ?? "Income Reversal",
                        isEssential: false,
                        grossAdd: -amt,
                        refundAdd: 0,
                        txID: item.transaction.id
                    )
                }

            case .expense:
                if amt < 0 {
                    let magnitude = -amt
                    grossExpenses += magnitude
                    recordExpenseCategory(
                        label: item.canonicalCategory ?? "Unclassified",
                        isEssential: item.isEssential,
                        grossAdd: magnitude,
                        refundAdd: 0,
                        txID: item.transaction.id
                    )
                } else if amt > 0 {
                    identifiedRefunds += amt
                    recordExpenseCategory(
                        label: item.canonicalCategory ?? "Refunds",
                        isEssential: item.isEssential,
                        grossAdd: 0,
                        refundAdd: amt,
                        txID: item.transaction.id
                    )
                }

            case .refund:
                if amt > 0 {
                    identifiedRefunds += amt
                    recordExpenseCategory(
                        label: item.canonicalCategory ?? "Refunds",
                        isEssential: item.isEssential,
                        grossAdd: 0,
                        refundAdd: amt,
                        txID: item.transaction.id
                    )
                } else if amt < 0 {
                    let magnitude = -amt
                    grossExpenses += magnitude
                    recordExpenseCategory(
                        label: item.canonicalCategory ?? "Refunds",
                        isEssential: item.isEssential,
                        grossAdd: magnitude,
                        refundAdd: 0,
                        txID: item.transaction.id
                    )
                }

            case .transfer:
                if amt > 0 { transferIn += amt }
                if amt < 0 { transferOut += -amt }

            case .financing:
                if amt > 0 { financingIn += amt }
                if amt < 0 { financingOut += -amt }

            case .assetTrade:
                if amt > 0 { tradeIn += amt }
                if amt < 0 { tradeOut += -amt }

            case .unclassified:
                if policy.unclassifiedPolicy == .includeUncategorizedOutflowsAsExpenses && amt < 0 {
                    let magnitude = -amt
                    grossExpenses += magnitude
                    recordExpenseCategory(
                        label: "Unclassified",
                        isEssential: false,
                        grossAdd: magnitude,
                        refundAdd: 0,
                        txID: item.transaction.id
                    )
                } else {
                    if amt > 0 {
                        unclassifiedIn += amt
                        unclassifiedInCount += 1
                    } else if amt < 0 {
                        unclassifiedOut += -amt
                        unclassifiedOutCount += 1
                    }
                    unclassifiedIDs.append(item.transaction.id)
                }
            }
        }

        let netExpenses = FinancialRounding.normalizedZero(grossExpenses - identifiedRefunds)
        let operatingSurplus = FinancialRounding.normalizedZero(income - netExpenses)

        let categoryTotals: [CategoryTotal] = categoryBuckets.values.map { bucket in
            let net = FinancialRounding.normalizedZero(bucket.gross - bucket.refunds)
            let share: Decimal? = (netExpenses > 0 && net >= 0) ? (net / netExpenses) : nil
            return CategoryTotal(
                category: bucket.label,
                grossExpenses: FinancialRounding.normalizedZero(bucket.gross),
                refunds: FinancialRounding.normalizedZero(bucket.refunds),
                netExpenses: net,
                purchaseCount: bucket.purchaseCount,
                refundCount: bucket.refundCount,
                transactionCount: bucket.purchaseCount + bucket.refundCount,
                isEssential: bucket.isEssential,
                shareOfNetExpenses: share,
                transactionIDs: bucket.ids
            )
        }.sorted {
            if $0.netExpenses != $1.netExpenses { return $0.netExpenses > $1.netExpenses }
            return $0.category < $1.category
        }

        let unclassified = UnclassifiedSummary(
            inflows: FinancialRounding.normalizedZero(unclassifiedIn),
            outflows: FinancialRounding.normalizedZero(unclassifiedOut),
            net: FinancialRounding.normalizedZero(unclassifiedIn - unclassifiedOut),
            inflowCount: unclassifiedInCount,
            outflowCount: unclassifiedOutCount,
            transactionIDs: unclassifiedIDs
        )

        let postedMovement = PostedMovementSummary(
            totalNetMovement: FinancialRounding.normalizedZero(totalNetMovement),
            totalInflows: FinancialRounding.normalizedZero(totalInflows),
            totalOutflows: FinancialRounding.normalizedZero(totalOutflows),
            operatingNet: operatingSurplus,
            transferInflows: FinancialRounding.normalizedZero(transferIn),
            transferOutflows: FinancialRounding.normalizedZero(transferOut),
            transferNet: FinancialRounding.normalizedZero(transferIn - transferOut),
            financingInflows: FinancialRounding.normalizedZero(financingIn),
            financingOutflows: FinancialRounding.normalizedZero(financingOut),
            financingNet: FinancialRounding.normalizedZero(financingIn - financingOut),
            assetTradeInflows: FinancialRounding.normalizedZero(tradeIn),
            assetTradeOutflows: FinancialRounding.normalizedZero(tradeOut),
            assetTradeNet: FinancialRounding.normalizedZero(tradeIn - tradeOut),
            unclassifiedInflows: policy.unclassifiedPolicy == .includeUncategorizedOutflowsAsExpenses ? FinancialRounding.normalizedZero(unclassifiedIn) : unclassified.inflows,
            unclassifiedOutflows: policy.unclassifiedPolicy == .includeUncategorizedOutflowsAsExpenses ? 0 : unclassified.outflows,
            unclassifiedNet: policy.unclassifiedPolicy == .includeUncategorizedOutflowsAsExpenses ? FinancialRounding.normalizedZero(unclassifiedIn) : unclassified.net,
            transactionCount: classified.count
        )

        // Pending cash flows (kept strictly separate from posted cash flow and surplus).
        var pendingOut: Decimal = 0
        var pendingIn: Decimal = 0
        var pendingTransferOut: Decimal = 0
        var pendingTransferIn: Decimal = 0
        var stalePending = 0
        let cal = policy.calendar
        for item in openPending {
            let pDay = LedgerCalendar.ledgerDay(for: item.day, interpretation: policy.dateInterpretation, calendar: cal)
            let age = pDay.daysCount(through: asOfDay) - 1
            if age >= policy.pendingStaleDays {
                stalePending += 1
            }
            if item.isTransfer {
                if item.amount < 0 { pendingTransferOut += -item.amount }
                if item.amount > 0 { pendingTransferIn += item.amount }
            } else {
                if item.amount < 0 { pendingOut += -item.amount }
                if item.amount > 0 { pendingIn += item.amount }
            }
        }
        let pendingSummary = PendingCashFlowSummary(
            pendingOutflows: FinancialRounding.normalizedZero(pendingOut),
            pendingInflows: FinancialRounding.normalizedZero(pendingIn),
            pendingTransferOutflows: FinancialRounding.normalizedZero(pendingTransferOut),
            pendingTransferInflows: FinancialRounding.normalizedZero(pendingTransferIn),
            pendingCount: openPending.count,
            stalePendingCount: stalePending,
            duplicateMatchWarningCount: duplicateMatchWarningCount,
            pendingIDs: openPending.map(\.id)
        )

        // Unresolved transfer impact in this currency.
        let txByID = Dictionary(uniqueKeysWithValues: classified.map { ($0.transaction.id, $0.transaction) })
        let relevantTx = unresolvedCandidates.flatMap { cand in
            [cand.outflowID, cand.secondaryOutflowID, cand.inflowID]
                .compactMap { $0 }
                .compactMap { txByID[$0] }
        }
        let unresolvedReport = TransferCandidateDetector.summarizeUnresolved(
            candidates: unresolvedCandidates,
            transactions: relevantTx
        )

        // Operating savings rate.
        let savingsRate: SavingsRateResult
        let measureLabel = "Operating savings rate (operating surplus ÷ positive external income)"
        if let explanation = currencyResolution.explanation {
            savingsRate = SavingsRateResult(
                rate: nil,
                percentage: nil,
                measureLabel: measureLabel,
                unavailableReason: .mixedOrUnknownCurrencies(detail: explanation)
            )
        } else if !scope.isValid {
            savingsRate = SavingsRateResult(
                rate: nil,
                percentage: nil,
                measureLabel: measureLabel,
                unavailableReason: .insufficientCoverage(detail: scope.validationMessage ?? "Invalid date scope.")
            )
        } else if !missingCoverageAccountIDs.isEmpty {
            savingsRate = SavingsRateResult(
                rate: nil,
                percentage: nil,
                measureLabel: measureLabel,
                unavailableReason: .insufficientCoverage(detail: "One or more accounts lack statement coverage for \(scope.label).")
            )
        } else if classified.isEmpty {
            savingsRate = SavingsRateResult(
                rate: nil,
                percentage: nil,
                measureLabel: measureLabel,
                unavailableReason: .insufficientCoverage(detail: "No posted transactions exist in \(scope.label).")
            )
        } else if income <= 0 {
            savingsRate = SavingsRateResult(
                rate: nil,
                percentage: nil,
                measureLabel: measureLabel,
                unavailableReason: .nonPositiveIncome(income: income)
            )
        } else {
            let rate = FinancialRounding.normalizedZero(operatingSurplus / income)
            let pct = FinancialRounding.normalizedZero(rate * 100)
            savingsRate = SavingsRateResult(
                rate: rate,
                percentage: pct,
                measureLabel: measureLabel,
                unavailableReason: nil
            )
        }

        return CashFlowCurrencyResult(
            currency: currency,
            income: FinancialRounding.normalizedZero(income),
            grossExpenses: FinancialRounding.normalizedZero(grossExpenses),
            identifiedRefunds: FinancialRounding.normalizedZero(identifiedRefunds),
            netExpenses: netExpenses,
            operatingSurplus: operatingSurplus,
            grossSpendingIncludingPending: FinancialRounding.normalizedZero(grossExpenses + pendingSummary.pendingOutflows),
            categoryTotals: categoryTotals,
            unclassified: unclassified,
            postedMovement: postedMovement,
            pending: pendingSummary,
            savingsRate: savingsRate,
            unresolvedTransferOutflowImpact: unresolvedReport.unresolvedOutflowImpact,
            unresolvedTransferInflowImpact: unresolvedReport.unresolvedInflowImpact,
            unresolvedTransferCandidateCount: unresolvedReport.pendingReviewCount
        )
    }

    private static func buildComparison(
        current: CashFlowCurrencyResult?,
        baseline: CashFlowCurrencyResult?,
        comparisonScope: LedgerComparisonScope
    ) -> CashFlowComparisonResult {
        var warnings: [CalculationWarning] = []
        if comparisonScope.isPartialElapsed {
            warnings.append(CalculationWarning(
                code: "partial_period_comparison",
                severity: .info,
                message: "Comparing elapsed portion against \(comparisonScope.label)."
            ))
        }
        guard let current, let baseline, current.currency == baseline.currency else {
            return CashFlowComparisonResult(
                comparisonScope: comparisonScope,
                currency: current?.currency,
                income: nil,
                netExpenses: nil,
                operatingSurplus: nil,
                warnings: warnings
            )
        }

        return CashFlowComparisonResult(
            comparisonScope: comparisonScope,
            currency: current.currency,
            income: .between(current: current.income, baseline: baseline.income, metricName: "income", baselineLabel: comparisonScope.label),
            netExpenses: .between(current: current.netExpenses, baseline: baseline.netExpenses, metricName: "net expenses", baselineLabel: comparisonScope.label),
            operatingSurplus: .between(current: current.operatingSurplus, baseline: baseline.operatingSurplus, metricName: "operating surplus", baselineLabel: comparisonScope.label),
            warnings: warnings
        )
    }
}
