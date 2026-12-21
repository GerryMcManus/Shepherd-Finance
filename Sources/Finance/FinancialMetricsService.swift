import Foundation

/// Preserves existing `PortfolioAnalysis`, `InvestmentPerformance`, and `PortfolioPerformance`
/// services while separating recorded balances, quote-based estimates, modeled returns, and
/// actual dated trade flows with explicit as-of dates and coverage.
struct PortfolioMetricsSnapshot: Sendable {
    let investmentAccounts: [Account]
    let recordedAccountBalancesTotal: Decimal
    let recordedSnapshotDates: [UUID: Date]
    let currentEstimatedHoldingsTotal: Decimal
    let quotedPositionCount: Int
    let totalPositionCount: Int
    let latestQuoteDate: Date?
    let costBasisCoveredCount: Int
    let unrealizedGain: Decimal?
    let unrealizedGainRate: Double?
    let actualTradesGain: Decimal?
    let actualTradesXIRR: Double?
    let actualTradesThrough: Date?
    let actualTradesIssues: [String]
    let modeledPeriod: PerformancePeriod
    let modeledMaxDrawdown: Double?
    let modeledBeta: Double?
    let modeledVolatility: Double?
    let modeledRiskScore: Int?
    let modeledUnavailableReason: String?
    let modeledShortened: Bool
    let pendingTradesExcludedNote: String

    static func evaluate(
        snapshot: FinancialLedgerSnapshot,
        accountFilter: FinancialAccountFilter = .allActive,
        asOf now: Date = Date(),
        modeledPeriod: PerformancePeriod = .year,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> PortfolioMetricsSnapshot {
        let cal = policy.calendar
        let asOfDay = LedgerDay(from: now, in: cal)
        let investmentAccounts = snapshot.accounts.filter { account in
            (account.kind == .brokerage || account.kind == .retirement)
                && accountFilter.matchesKindAndID(account)
                && (accountFilter.includeInactive || snapshot.isAccountActive(account, on: asOfDay))
        }
        let accountIDs = Set(investmentAccounts.map(\.id))
        let scopedHoldings = snapshot.holdings.filter { accountIDs.contains($0.accountID) }
        let scopedRecords = snapshot.portfolio.records.filter { accountIDs.contains($0.accountID) }
        let scopedTrades = snapshot.portfolio.trades.filter { accountIDs.contains($0.key.accountID) }

        var scopedPortfolio = snapshot.portfolio
        scopedPortfolio.records = scopedRecords
        scopedPortfolio.trades = scopedTrades

        let analysis = PortfolioAnalysis(holdings: scopedHoldings, data: scopedPortfolio)
        let investmentPerf = InvestmentPerformance(
            positions: analysis.positions,
            trades: scopedTrades,
            records: scopedRecords
        )
        let modeled = PortfolioPerformance(
            analysis: analysis,
            securities: scopedPortfolio.securities,
            period: modeledPeriod
        )

        let recordedDates = Dictionary(scopedRecords.map { ($0.accountID, $0.importedAt) }, uniquingKeysWith: max)
        let quotedPositions = analysis.positions.filter { $0.quoteDate != nil }
        let latestQuote = quotedPositions.compactMap(\.quoteDate).max()

        return PortfolioMetricsSnapshot(
            investmentAccounts: investmentAccounts,
            recordedAccountBalancesTotal: investmentAccounts.reduce(Decimal.zero) { $0 + $1.balance },
            recordedSnapshotDates: recordedDates,
            currentEstimatedHoldingsTotal: analysis.total,
            quotedPositionCount: quotedPositions.count,
            totalPositionCount: analysis.positions.count,
            latestQuoteDate: latestQuote,
            costBasisCoveredCount: analysis.basisCount,
            unrealizedGain: analysis.gain,
            unrealizedGainRate: analysis.gainRate,
            actualTradesGain: investmentPerf.gain,
            actualTradesXIRR: investmentPerf.annualReturn,
            actualTradesThrough: investmentPerf.through,
            actualTradesIssues: investmentPerf.issues,
            modeledPeriod: modeledPeriod,
            modeledMaxDrawdown: modeled.maxDrawdown,
            modeledBeta: modeled.beta,
            modeledVolatility: modeled.volatility,
            modeledRiskScore: modeled.riskScore,
            modeledUnavailableReason: modeled.unavailable,
            modeledShortened: modeled.shortened,
            pendingTradesExcludedNote: "Pending cash items and unexecuted orders are never added onto already-updated position snapshots."
        )
    }
}

struct FinancialOverviewSnapshot: Sendable {
    let asOfDay: LedgerDay
    let recordedNetWorth: RecordedNetWorthResult
    let cashFlow: CashFlowResult
    let emergencyRunway: RunwayResult
    let portfolio: PortfolioMetricsSnapshot
    let policyDecisions: [PolicyDecision]
}

/// Authoritative shared pure-Swift financial calculation service for Dashboard, Tools, and Reports.
enum FinancialMetricsService {
    static func overview(
        snapshot: FinancialLedgerSnapshot,
        flowPreset: LedgerDatePreset = .currentMonthToDate,
        asOf now: Date = Date(),
        accountFilter: FinancialAccountFilter = .allActive,
        runwayAccountIDs: Set<UUID>? = nil,
        runwayMonthsOverride: [LedgerYearMonth]? = nil,
        modeledPortfolioPeriod: PerformancePeriod = .year,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> FinancialOverviewSnapshot {
        let cal = policy.calendar
        let asOfDay = LedgerDay(from: now, in: cal)
        let netWorth = NetWorthCalculator.recordedNetWorth(
            snapshot: snapshot,
            asOf: now,
            filter: accountFilter,
            policy: policy
        )
        let flowFilter = FinancialAccountFilter(
            accountIDs: accountFilter.accountIDs,
            accountKinds: accountFilter.accountKinds,
            includeInactive: true
        )
        let cashFlow = CashFlowCalculator.calculate(
            snapshot: snapshot,
            preset: flowPreset,
            asOf: now,
            filter: flowFilter,
            policy: policy,
            includeComparison: true
        )
        let runway = RunwayCalculator.calculate(
            snapshot: snapshot,
            asOf: now,
            eligibleAccountIDs: runwayAccountIDs ?? accountFilter.runwayAccountIDs(in: snapshot.accounts, policy: policy),
            monthsOverride: runwayMonthsOverride,
            policy: policy
        )
        let portfolio = PortfolioMetricsSnapshot.evaluate(
            snapshot: snapshot,
            accountFilter: accountFilter,
            asOf: now,
            modeledPeriod: modeledPortfolioPeriod,
            policy: policy
        )
        return FinancialOverviewSnapshot(
            asOfDay: asOfDay,
            recordedNetWorth: netWorth,
            cashFlow: cashFlow,
            emergencyRunway: runway,
            portfolio: portfolio,
            policyDecisions: FinancialCalculationPolicy.documentedChoices
        )
    }
}
