import Foundation

enum DashboardDateOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case currentMonthToDate = "This month"
    case previousMonth = "Last month"
    case trailing30Days = "30 days"
    case yearToDate = "Year to date"
    case trailing12Months = "12 months"
    case allTime = "All time"
    case custom = "Custom"

    var id: Self { self }

    func preset(customStart: LedgerDay, customEnd: LedgerDay) -> LedgerDatePreset {
        switch self {
        case .currentMonthToDate: .currentMonthToDate
        case .previousMonth: .previousMonth
        case .trailing30Days: .trailing30Days
        case .yearToDate: .yearToDate
        case .trailing12Months: .trailing12Months
        case .allTime: .allTime
        case .custom: .custom(start: customStart, end: customEnd)
        }
    }
}

enum DashboardAccountOption: Hashable, Identifiable, Sendable {
    case allActive
    case allIncludingInactive
    case kind(AccountKind)
    case account(UUID)

    var id: String {
        switch self {
        case .allActive: "allActive"
        case .allIncludingInactive: "allIncludingInactive"
        case .kind(let kind): "kind:\(kind.rawValue)"
        case .account(let id): "account:\(id.uuidString)"
        }
    }

    var netWorthFilter: FinancialAccountFilter {
        switch self {
        case .allActive:
            return .allActive
        case .allIncludingInactive:
            return .allIncludingInactive
        case .kind(let kind):
            return FinancialAccountFilter(accountIDs: nil, accountKinds: [kind], includeInactive: false)
        case .account(let id):
            return FinancialAccountFilter(accountIDs: [id], accountKinds: nil, includeInactive: true)
        }
    }

    var flowFilter: FinancialAccountFilter {
        switch self {
        case .allActive, .allIncludingInactive:
            return .allIncludingInactive
        case .kind(let kind):
            return FinancialAccountFilter(accountIDs: nil, accountKinds: [kind], includeInactive: true)
        case .account(let id):
            return FinancialAccountFilter(accountIDs: [id], accountKinds: nil, includeInactive: true)
        }
    }

    func label(accounts: [Account]) -> String {
        switch self {
        case .allActive:
            return "All active accounts"
        case .allIncludingInactive:
            return "All accounts (incl. inactive)"
        case .kind(let kind):
            return Self.kindLabel(kind)
        case .account(let id):
            return accounts.first { $0.id == id }?.name ?? "Account"
        }
    }

    static func kindLabel(_ kind: AccountKind) -> String {
        switch kind {
        case .checking: "Checking"
        case .savings: "Savings"
        case .creditCard: "Credit cards"
        case .brokerage: "Brokerage"
        case .retirement: "Retirement"
        case .loan: "Loans"
        }
    }
}

struct DashboardMonthlyFlowPoint: Identifiable, Equatable, Sendable {
    var id: LedgerYearMonth { month }
    let month: LedgerYearMonth
    let label: String
    let currency: CurrencyUnit?
    let income: Decimal
    let grossExpenses: Decimal
    let refunds: Decimal
    let netExpenses: Decimal
    let operatingSurplus: Decimal
    let isPartial: Bool
    let hasMixedCurrencies: Bool
    let transactionCount: Int
}

enum DashboardDrillDownTarget: Identifiable, Hashable, Sendable {
    case income
    case grossExpenses
    case refunds
    case category(String)
    case unclassified
    case transfers
    case financing
    case assetTrades
    case allPosted
    case account(UUID)

    var id: String {
        switch self {
        case .income: "income"
        case .grossExpenses: "grossExpenses"
        case .refunds: "refunds"
        case .category(let name): "category:\(name)"
        case .unclassified: "unclassified"
        case .transfers: "transfers"
        case .financing: "financing"
        case .assetTrades: "assetTrades"
        case .allPosted: "allPosted"
        case .account(let id): "account:\(id.uuidString)"
        }
    }
}

struct DashboardDrillDownRow: Identifiable, Equatable, Sendable {
    var id: UUID { transaction.id }
    let transaction: Transaction
    let accountName: String
    let flowKind: TransactionFlowKind
    let canonicalCategory: String?
    let currency: CurrencyUnit
    let postedDay: LedgerDay
}

struct DashboardDrillDownResult: Identifiable, Equatable, Sendable {
    var id: String { target.id }
    let target: DashboardDrillDownTarget
    let title: String
    let subtitle: String
    let currencyResolution: CurrencyResolution
    let signedTransactionSum: Decimal?
    let displayMagnitudeOrNet: Decimal?
    let rows: [DashboardDrillDownRow]
    let suggestedSearchQuery: String?
}

struct DashboardReport: Sendable {
    let dateOption: DashboardDateOption
    let accountOption: DashboardAccountOption
    let scope: LedgerDateScope
    let overview: FinancialOverviewSnapshot
    let monthlySeries: [DashboardMonthlyFlowPoint]
    let monthlySeriesNote: String?
    let historicalNetWorth: HistoricalNetWorthResult
    let plottedHistoricalPoints: [HistoricalNetWorthPoint]
    let historicalSeriesNote: String?
    let balanceExceptions: [CalculationWarning]
    let hasAnyData: Bool
    private let classifiedTransactions: [ClassifiedTransaction]
    private let accountMap: [UUID: Account]
    private let policy: FinancialCalculationPolicy

    /// Posted rows newer than the balances behind the net worth headline.
    var movementsSinceRecordedBalances: Int {
        overview.recordedNetWorth.accountSnapshots
            .filter { $0.source == .observed }
            .reduce(0) { $0 + $1.unverifiedMovementsAfterObservationCount }
    }

    static func build(
        snapshot: FinancialLedgerSnapshot,
        dateOption: DashboardDateOption = .currentMonthToDate,
        customStart: LedgerDay? = nil,
        customEnd: LedgerDay? = nil,
        accountOption: DashboardAccountOption = .allActive,
        asOf now: Date = Date(),
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> DashboardReport {
        let cal = policy.calendar
        let today = LedgerDay(from: now, in: cal)
        let resolvedCustomStart = customStart ?? today.yearMonth.firstDay
        let resolvedCustomEnd = customEnd ?? today
        let preset = dateOption.preset(customStart: resolvedCustomStart, customEnd: resolvedCustomEnd)
        let bounds = snapshot.dataDayBounds(policy: policy)
        let scope = LedgerCalendar.resolveScope(
            preset,
            asOf: now,
            calendar: cal,
            earliestDataDay: bounds.earliest,
            latestDataDay: bounds.latest
        )

        let netWorthFilter = accountOption.netWorthFilter
        let flowFilter = accountOption.flowFilter

        let recordedNetWorth = NetWorthCalculator.recordedNetWorth(
            snapshot: snapshot,
            asOf: now,
            filter: netWorthFilter,
            policy: policy
        )
        let cashFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            scope: scope,
            asOf: now,
            filter: flowFilter,
            policy: policy,
            includeComparison: true
        )
        let runway = RunwayCalculator.calculate(
            snapshot: snapshot,
            asOf: now,
            eligibleAccountIDs: netWorthFilter.runwayAccountIDs(in: snapshot.accounts, policy: policy),
            policy: policy
        )
        let portfolio = PortfolioMetricsSnapshot.evaluate(
            snapshot: snapshot,
            accountFilter: netWorthFilter,
            asOf: now,
            policy: policy
        )
        let overview = FinancialOverviewSnapshot(
            asOfDay: today,
            recordedNetWorth: recordedNetWorth,
            cashFlow: cashFlow,
            emergencyRunway: runway,
            portfolio: portfolio,
            policyDecisions: FinancialCalculationPolicy.documentedChoices
        )

        // Monthly income vs. expenses series grounded strictly in CashFlowCalculator.
        let (monthlySeries, monthlyNote) = buildMonthlySeries(
            snapshot: snapshot,
            scope: scope,
            today: today,
            bounds: bounds,
            flowFilter: flowFilter,
            asOf: now,
            policy: policy
        )

        // Historical net worth series grounded strictly in dated observations & defensible movements.
        let (historicalResult, plottedPoints, historicalNote) = buildHistoricalSeries(
            snapshot: snapshot,
            dateOption: dateOption,
            scope: scope,
            today: today,
            bounds: bounds,
            netWorthFilter: netWorthFilter,
            policy: policy
        )

        // Collect balance exceptions (missing, stale, unknown sign, post-observation movements, inactive nonzero, mixed currencies).
        let exceptionCodes: Set<String> = [
            "missing_balance",
            "missing_observation_fallback",
            "stale_observation",
            "movements_after_observation",
            "unknown_debt_sign",
            "unconfirmed_positive_liability",
            "inactive_nonzero_balance",
            "currency_mismatch_observations",
            "mixed_or_unknown_currencies"
        ]
        var seenMessages = Set<String>()
        let balanceExceptions = recordedNetWorth.coverage.warnings.filter { warning in
            exceptionCodes.contains(warning.code) && seenMessages.insert("\(warning.code)|\(warning.accountID?.uuidString ?? "")|\(warning.message)").inserted
        }

        // Precompute classified transactions in scope for exact row-level drill-down.
        let accountMap = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0) })
        let confirmedTransfers = snapshot.confirmedTransferTransactionIDs()
        let mergedRoles = TransactionClassifier.mergedCategoryRoles(policy: policy, records: snapshot.categories)
        let scopedAccountIDs = Set(snapshot.accounts.filter { flowFilter.matchesKindAndID($0) }.map(\.id))
        let scopedTx = snapshot.transactions
            .filter {
                scopedAccountIDs.contains($0.accountID)
                    && LedgerCalendar.contains(date: $0.postedAt, in: scope, interpretation: policy.dateInterpretation, calendar: cal)
            }
            .sorted {
                if $0.postedAt != $1.postedAt { return $0.postedAt > $1.postedAt }
                return $0.merchant < $1.merchant
            }
        let classified = scopedTx.map {
            TransactionClassifier.classify(
                $0,
                snapshot: snapshot,
                accountMap: accountMap,
                confirmedTransferIDs: confirmedTransfers,
                mergedRoles: mergedRoles,
                policy: policy
            )
        }

        let hasAnyData = !snapshot.accounts.isEmpty
            || !snapshot.transactions.isEmpty
            || !snapshot.pendingTransactions.isEmpty
            || !snapshot.holdings.isEmpty
            || !snapshot.balanceObservations.isEmpty

        return DashboardReport(
            dateOption: dateOption,
            accountOption: accountOption,
            scope: scope,
            overview: overview,
            monthlySeries: monthlySeries,
            monthlySeriesNote: monthlyNote,
            historicalNetWorth: historicalResult,
            plottedHistoricalPoints: plottedPoints,
            historicalSeriesNote: historicalNote,
            balanceExceptions: balanceExceptions,
            hasAnyData: hasAnyData,
            classifiedTransactions: classified,
            accountMap: accountMap,
            policy: policy
        )
    }

    func drillDown(for target: DashboardDrillDownTarget) -> DashboardDrillDownResult {
        let filtered: [ClassifiedTransaction]
        let title: String
        let subtitle: String
        let suggestedQuery: String?

        switch target {
        case .income:
            filtered = classifiedTransactions.filter { $0.flowKind == .income }
            title = "Classified income"
            subtitle = scope.label
            suggestedQuery = nil
        case .grossExpenses:
            filtered = classifiedTransactions.filter {
                ($0.flowKind == .expense || $0.flowKind == .refund) && $0.transaction.amount < 0
                    || ($0.flowKind == .unclassified && policy.unclassifiedPolicy == .includeUncategorizedOutflowsAsExpenses && $0.transaction.amount < 0)
            }
            title = "Gross household purchases"
            subtitle = scope.label
            suggestedQuery = nil
        case .refunds:
            filtered = classifiedTransactions.filter { $0.flowKind == .refund && $0.transaction.amount > 0 }
            title = "Identified refunds"
            subtitle = scope.label
            suggestedQuery = nil
        case .category(let categoryName):
            let key = TransactionClassifier.normalizedKey(categoryName)
            if key == "unclassified" {
                filtered = classifiedTransactions.filter {
                    $0.flowKind == .unclassified
                        && (policy.unclassifiedPolicy != .includeUncategorizedOutflowsAsExpenses || $0.transaction.amount < 0)
                }
                title = "Unclassified transactions"
                suggestedQuery = "Needs review"
            } else {
                filtered = classifiedTransactions.filter {
                    ($0.flowKind == .expense || $0.flowKind == .refund)
                        && $0.canonicalCategory.map(TransactionClassifier.normalizedKey) == key
                }
                title = categoryName
                suggestedQuery = categoryName
            }
            subtitle = "Category rows in \(scope.label)"
        case .unclassified:
            filtered = classifiedTransactions.filter { $0.flowKind == .unclassified }
            title = "Unclassified transactions"
            subtitle = "Excluded from classified totals in \(scope.label)"
            suggestedQuery = "Needs review"
        case .transfers:
            filtered = classifiedTransactions.filter { $0.flowKind == .transfer }
            title = "Confirmed transfers & card payments"
            subtitle = "Excluded from operating income & expenses in \(scope.label)"
            suggestedQuery = nil
        case .financing:
            filtered = classifiedTransactions.filter { $0.flowKind == .financing }
            title = "Financing flows"
            subtitle = "Loan proceeds and principal payments in \(scope.label)"
            suggestedQuery = nil
        case .assetTrades:
            filtered = classifiedTransactions.filter { $0.flowKind == .assetTrade }
            title = "Asset trades & investment cash flows"
            subtitle = "Separated from household income & spending in \(scope.label)"
            suggestedQuery = nil
        case .allPosted:
            filtered = classifiedTransactions
            title = "All posted movement"
            subtitle = scope.label
            suggestedQuery = nil
        case .account(let accountID):
            filtered = classifiedTransactions.filter { $0.transaction.accountID == accountID }
            let name = accountMap[accountID]?.name ?? "Account"
            title = name
            subtitle = "Posted activity in \(scope.label)"
            suggestedQuery = nil
        }

        let rows = filtered.map { item in
            DashboardDrillDownRow(
                transaction: item.transaction,
                accountName: accountMap[item.transaction.accountID]?.name ?? "Unknown account",
                flowKind: item.flowKind,
                canonicalCategory: item.canonicalCategory,
                currency: item.currency,
                postedDay: item.postedDay
            )
        }

        let currencyRes = CurrencyResolution.resolve(Set(rows.map(\.currency)))
        let signedSum: Decimal? = currencyRes.singleKnownCode != nil
            ? FinancialRounding.normalizedZero(rows.reduce(Decimal.zero) { $0 + $1.transaction.amount })
            : nil

        let displayAmount: Decimal?
        if let signedSum {
            switch target {
            case .grossExpenses, .category:
                displayAmount = FinancialRounding.normalizedZero(-signedSum)
            default:
                displayAmount = signedSum
            }
        } else {
            displayAmount = nil
        }

        return DashboardDrillDownResult(
            target: target,
            title: title,
            subtitle: subtitle,
            currencyResolution: currencyRes,
            signedTransactionSum: signedSum,
            displayMagnitudeOrNet: displayAmount,
            rows: rows,
            suggestedSearchQuery: suggestedQuery
        )
    }

    // MARK: - Series Builders

    private static func buildMonthlySeries(
        snapshot: FinancialLedgerSnapshot,
        scope: LedgerDateScope,
        today: LedgerDay,
        bounds: (earliest: LedgerDay?, latest: LedgerDay?),
        flowFilter: FinancialAccountFilter,
        asOf now: Date,
        policy: FinancialCalculationPolicy
    ) -> ([DashboardMonthlyFlowPoint], String?) {
        guard scope.isValid else {
            return ([], scope.validationMessage)
        }
        let endDay = scope.endDay ?? bounds.latest ?? today
        let startDay = scope.startDay ?? bounds.earliest ?? endDay
        let startYM = startDay.yearMonth
        let endYM = endDay.yearMonth

        let months: [LedgerYearMonth]
        if startYM == endYM {
            // Single-month or short scope: show up to 6 trailing months through endYM where data exists.
            let earliestMonth = bounds.earliest?.yearMonth ?? endYM
            let floorMonth = max(earliestMonth, endYM.addingMonths(-5))
            months = monthSequence(from: floorMonth, through: endYM)
        } else {
            months = monthSequence(from: startYM, through: endYM)
        }

        let tz = policy.calendar.timeZone
        var points: [DashboardMonthlyFlowPoint] = []
        var hasMixed = false

        for ym in months {
            let mStart = max(ym.firstDay, startYM == endYM ? ym.firstDay : startDay)
            let mEnd = min(ym.lastDay, endYM == ym ? endDay : ym.lastDay)
            let monthPreset: LedgerDatePreset = (mStart == ym.firstDay && mEnd == ym.lastDay)
                ? .month(year: ym.year, month: ym.month)
                : .custom(start: mStart, end: mEnd)
            let result = CashFlowCalculator.calculate(
                snapshot: snapshot,
                preset: monthPreset,
                asOf: now,
                filter: flowFilter,
                policy: policy,
                includeComparison: false
            )
            let isPartial = (mStart > ym.firstDay) || (mEnd < ym.lastDay) || (ym == today.yearMonth && today < ym.lastDay)
            if let single = result.singleCurrencyResult {
                points.append(DashboardMonthlyFlowPoint(
                    month: ym,
                    label: ym.label(in: tz),
                    currency: single.currency,
                    income: single.income,
                    grossExpenses: single.grossExpenses,
                    refunds: single.identifiedRefunds,
                    netExpenses: single.netExpenses,
                    operatingSurplus: single.operatingSurplus,
                    isPartial: isPartial,
                    hasMixedCurrencies: false,
                    transactionCount: single.postedMovement.transactionCount
                ))
            } else {
                let txCount = result.byCurrency.reduce(0) { $0 + $1.postedMovement.transactionCount }
                if case .mixed = result.currencyResolution { hasMixed = true }
                if case .unknown = result.currencyResolution { hasMixed = true }
                points.append(DashboardMonthlyFlowPoint(
                    month: ym,
                    label: ym.label(in: tz),
                    currency: nil,
                    income: 0,
                    grossExpenses: 0,
                    refunds: 0,
                    netExpenses: 0,
                    operatingSurplus: 0,
                    isPartial: isPartial,
                    hasMixedCurrencies: txCount > 0,
                    transactionCount: txCount
                ))
            }
        }

        let note: String?
        if hasMixed {
            note = "Months with mixed or unknown currencies omit combined bars."
        } else if points.allSatisfy({ $0.transactionCount == 0 }) {
            note = "No posted transactions found across the charted months."
        } else {
            note = nil
        }
        return (points, note)
    }

    private static func buildHistoricalSeries(
        snapshot: FinancialLedgerSnapshot,
        dateOption: DashboardDateOption,
        scope: LedgerDateScope,
        today: LedgerDay,
        bounds: (earliest: LedgerDay?, latest: LedgerDay?),
        netWorthFilter: FinancialAccountFilter,
        policy: FinancialCalculationPolicy
    ) -> (HistoricalNetWorthResult, [HistoricalNetWorthPoint], String?) {
        let endDay = scope.endDay ?? bounds.latest ?? today
        let rawStart = scope.startDay ?? bounds.earliest ?? endDay
        let cal = policy.calendar
        let obsDaysAll = snapshot.balanceObservations.map {
            LedgerCalendar.ledgerDay(for: $0.effectiveDate, interpretation: policy.dateInterpretation, calendar: cal)
        }
        let startDay: LedgerDay
        if dateOption == .currentMonthToDate || dateOption == .previousMonth {
            let floorDay = endDay.yearMonth.addingMonths(-5).firstDay
            if let earliestObs = obsDaysAll.filter({ $0 <= endDay }).min() {
                startDay = min(rawStart, max(earliestObs, floorDay))
            } else {
                startDay = rawStart
            }
        } else {
            startDay = rawStart
        }
        guard scope.isValid, startDay <= endDay else {
            let empty = HistoricalNetWorthResult(points: [], allRequestedPointsComplete: false, policyNote: "Invalid date range.")
            return (empty, [], scope.validationMessage)
        }

        var candidateDays = Set<LedgerDay>()
        for d in obsDaysAll where d >= startDay && d <= endDay {
            candidateDays.insert(d)
        }
        var ym = startDay.yearMonth
        while ym <= endDay.yearMonth {
            let monthEnd = min(ym.lastDay, endDay)
            if monthEnd >= startDay {
                candidateDays.insert(monthEnd)
            }
            ym = ym.addingMonths(1)
        }
        // Include scope endpoints if observations exist on or before them.
        candidateDays.insert(startDay)
        candidateDays.insert(endDay)

        let result = NetWorthCalculator.historicalNetWorth(
            snapshot: snapshot,
            dates: Array(candidateDays).sorted(),
            filter: netWorthFilter,
            policy: policy
        )
        let plotted = result.points.filter { $0.combinedNetWorth != nil }

        let note: String?
        if snapshot.balanceObservations.isEmpty {
            note = "No dated balance observations recorded yet. Add statement or manual observations in Reconcile to track historical net worth without projecting today's balance backward."
        } else if plotted.count < 2 {
            note = "Sparse history: fewer than two points have known dated balances in this range."
        } else if !result.allRequestedPointsComplete {
            note = "Some points have partial account coverage (missing earlier observations are omitted rather than projected backward)."
        } else {
            note = nil
        }

        return (result, plotted, note)
    }

    private static func monthSequence(from start: LedgerYearMonth, through end: LedgerYearMonth) -> [LedgerYearMonth] {
        guard start <= end else { return [] }
        var list: [LedgerYearMonth] = []
        var cursor = start
        while cursor <= end {
            list.append(cursor)
            cursor = cursor.addingMonths(1)
        }
        return list
    }
}
