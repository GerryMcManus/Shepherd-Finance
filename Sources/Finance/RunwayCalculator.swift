import Foundation

struct RunwayMonthBreakdown: Equatable, Codable, Sendable, Identifiable {
    var id: LedgerYearMonth { month }
    let month: LedgerYearMonth
    let essentialGrossExpenses: Decimal
    let essentialRefunds: Decimal
    let essentialNetExpenses: Decimal
    let nonEssentialNetExpenses: Decimal
    let unclassifiedOutflows: Decimal
    let transactionCount: Int
    let hasCoverage: Bool
}

enum RunwayUnavailableReason: Equatable, Codable, Sendable {
    case missingEligibleAccounts
    case missingOrUnknownBalances(accountIDs: [UUID])
    case mixedOrUnknownCurrencies(detail: String)
    case negativeLiquidCash(balance: Decimal)
    case missingHistory(missingMonths: [LedgerYearMonth], requiredMonths: Int)
    case unknownEssentials(detail: String)
    case nonPositiveMonthlyEssentials(average: Decimal)

    var explanation: String {
        switch self {
        case .missingEligibleAccounts:
            return "Emergency runway is unavailable because there are no eligible unrestricted liquid accounts."
        case .missingOrUnknownBalances(let accountIDs):
            return "Emergency runway is unavailable because \(accountIDs.count) eligible account(s) lack a valid balance or sign convention."
        case .mixedOrUnknownCurrencies(let detail):
            return detail
        case .negativeLiquidCash(let balance):
            return "Emergency runway is unavailable because eligible liquid cash is negative (\(balance))."
        case .missingHistory(let missing, let required):
            let labels = missing.map(\.description).joined(separator: ", ")
            return "Emergency runway requires \(required) complete month(s) of ledger history; missing coverage for: \(labels)."
        case .unknownEssentials(let detail):
            return "Emergency runway cannot identify essential expenses: \(detail)"
        case .nonPositiveMonthlyEssentials(let average):
            return "Emergency runway cannot divide by average monthly essential expenses of \(average)."
        }
    }
}

struct RunwayResult: Equatable, Codable, Sendable {
    let asOfDay: LedgerDay
    let runwayMonths: Decimal?
    let runwayMonthsRounded: Decimal?
    let currency: CurrencyUnit?
    let eligibleLiquidCash: Decimal?
    let averageMonthlyEssentialExpenses: Decimal?
    let windowMonths: [LedgerYearMonth]
    let eligibleAccounts: [AccountBalanceSnapshot]
    let excludedAccounts: [Account]
    let essentialCategories: [String]
    let monthlyBreakdowns: [RunwayMonthBreakdown]
    let unavailableReason: RunwayUnavailableReason?
    let warnings: [CalculationWarning]

    var isAvailable: Bool { runwayMonths != nil }
}

enum RunwayCalculator {
    static func calculate(
        snapshot: FinancialLedgerSnapshot,
        asOf now: Date = Date(),
        eligibleAccountIDs: Set<UUID>? = nil,
        monthsOverride: [LedgerYearMonth]? = nil,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> RunwayResult {
        let cal = policy.calendar
        let asOfDay = LedgerDay(from: now, in: cal)
        let eligibleKinds = policy.runwayEligibleAccountKinds

        var liquidAccountIDs = Set<UUID>()
        var excludedAccounts: [Account] = []
        for account in snapshot.accounts {
            let active = snapshot.isAccountActive(account, on: asOfDay)
            let explicitlyExcluded = policy.runwayExcludedAccountIDs.contains(account.id)
            let matchesID = eligibleAccountIDs.map { $0.contains(account.id) } ?? true
            let matchesKind = eligibleAccountIDs != nil || eligibleKinds.contains(account.kind)
            if active && !explicitlyExcluded && matchesID && matchesKind {
                liquidAccountIDs.insert(account.id)
            } else {
                excludedAccounts.append(account)
            }
        }

        let windowMonths: [LedgerYearMonth]
        if let monthsOverride, !monthsOverride.isEmpty {
            windowMonths = Array(Set(monthsOverride)).sorted()
        } else {
            let currentMonth = asOfDay.yearMonth
            windowMonths = (1...policy.runwayWindowMonths)
                .reversed()
                .map { currentMonth.addingMonths(-$0) }
        }

        let essentialCategoryLabels = policy.essentialCategories.sorted()

        let netWorthFilter = FinancialAccountFilter(
            accountIDs: liquidAccountIDs,
            accountKinds: nil,
            includeInactive: false
        )
        let liquidSnapshot = NetWorthCalculator.recordedNetWorth(
            snapshot: snapshot,
            asOf: now,
            filter: netWorthFilter,
            policy: policy
        )
        var warnings = liquidSnapshot.coverage.warnings

        guard !liquidSnapshot.accountSnapshots.isEmpty else {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: nil,
                eligibleLiquidCash: nil,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: [],
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: [],
                unavailableReason: .missingEligibleAccounts,
                warnings: warnings
            )
        }

        let unresolvedBalances = liquidSnapshot.accountSnapshots.filter { $0.signedBalance == nil }.map(\.accountID)
        if !unresolvedBalances.isEmpty {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidSnapshot.currencyResolution.singleKnownCode.map { CurrencyUnit(raw: $0) },
                eligibleLiquidCash: nil,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: [],
                unavailableReason: .missingOrUnknownBalances(accountIDs: unresolvedBalances),
                warnings: warnings
            )
        }

        if let currencyError = liquidSnapshot.currencyResolution.explanation {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: nil,
                eligibleLiquidCash: nil,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: [],
                unavailableReason: .mixedOrUnknownCurrencies(detail: currencyError),
                warnings: warnings
            )
        }

        let liquidCurrency = CurrencyUnit(raw: liquidSnapshot.currencyResolution.singleKnownCode)
        let eligibleCash = liquidSnapshot.accountSnapshots.reduce(Decimal.zero) { $0 + ($1.signedBalance ?? 0) }

        if eligibleCash < 0 {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidCurrency,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: [],
                unavailableReason: .negativeLiquidCash(balance: eligibleCash),
                warnings: warnings
            )
        }

        // Compute essential expenses per complete month across all household accounts (including inactive
        // accounts that may have posted expenses during those historical months).
        var monthlyBreakdowns: [RunwayMonthBreakdown] = []
        var missingMonths: [LedgerYearMonth] = []
        var totalEssentials: Decimal = 0
        var totalUnclassifiedOutflows: Decimal = 0
        var monthCurrencies: Set<CurrencyUnit> = [liquidCurrency]

        for month in windowMonths {
            let monthFlow = CashFlowCalculator.calculate(
                snapshot: snapshot,
                preset: .month(year: month.year, month: month.month),
                asOf: now,
                filter: .allIncludingInactive,
                policy: policy,
                includeComparison: false
            )
            monthCurrencies.formUnion(monthFlow.byCurrency.map(\.currency))

            // A month has coverage if it has posted transactions OR an observation/explicit coverage
            // covering that month (so an intentional zero-spend month with an observation isn't flagged missing),
            // AND no active account declared an explicit coverage gap in that month.
            let hasExplicitMonthCoverage = snapshot.accountCoverage.values.contains { exp in
                !exp.hasExplicitGap
                    && (exp.coveredFrom.map { $0 <= month.firstDay } ?? false)
                    && (exp.coveredThrough.map { $0 >= month.lastDay } ?? false)
            }
            let hasTransactionsInMonth = monthFlow.byCurrency.contains { $0.postedMovement.transactionCount > 0 }
            let hasAccountCoverageGap = !monthFlow.coverage.missingAccountIDs.isEmpty
            let hasCoverage = (hasTransactionsInMonth || hasExplicitMonthCoverage) && !hasAccountCoverageGap

            if !hasCoverage {
                missingMonths.append(month)
            }

            let matchingCurrencyFlow = monthFlow.byCurrency.first { $0.currency == liquidCurrency }
            let essentialCats = matchingCurrencyFlow?.categoryTotals.filter(\.isEssential) ?? []
            let nonEssentialCats = matchingCurrencyFlow?.categoryTotals.filter { !$0.isEssential } ?? []

            let essGross = essentialCats.reduce(Decimal.zero) { $0 + $1.grossExpenses }
            let essRefund = essentialCats.reduce(Decimal.zero) { $0 + $1.refunds }
            let essNet = essentialCats.reduce(Decimal.zero) { $0 + $1.netExpenses }
            let nonEssNet = nonEssentialCats.reduce(Decimal.zero) { $0 + $1.netExpenses }
            let unclassOut = matchingCurrencyFlow?.unclassified.outflows ?? 0
            let txCount = matchingCurrencyFlow?.postedMovement.transactionCount ?? 0

            totalEssentials += essNet
            totalUnclassifiedOutflows += unclassOut

            monthlyBreakdowns.append(RunwayMonthBreakdown(
                month: month,
                essentialGrossExpenses: FinancialRounding.normalizedZero(essGross),
                essentialRefunds: FinancialRounding.normalizedZero(essRefund),
                essentialNetExpenses: FinancialRounding.normalizedZero(essNet),
                nonEssentialNetExpenses: FinancialRounding.normalizedZero(nonEssNet),
                unclassifiedOutflows: FinancialRounding.normalizedZero(unclassOut),
                transactionCount: txCount,
                hasCoverage: hasCoverage
            ))
        }

        let combinedCurrencyRes = CurrencyResolution.resolve(monthCurrencies)
        if let mixedError = combinedCurrencyRes.explanation {
            warnings.append(CalculationWarning(
                code: "runway_mixed_currencies",
                severity: .blocking,
                message: mixedError
            ))
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: nil,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: monthlyBreakdowns,
                unavailableReason: .mixedOrUnknownCurrencies(detail: mixedError),
                warnings: warnings
            )
        }

        if policy.essentialCategories.isEmpty {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidCurrency,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: monthlyBreakdowns,
                unavailableReason: .unknownEssentials(detail: "No essential expense categories are configured."),
                warnings: warnings
            )
        }

        if !missingMonths.isEmpty {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidCurrency,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: monthlyBreakdowns,
                unavailableReason: .missingHistory(missingMonths: missingMonths, requiredMonths: windowMonths.count),
                warnings: warnings
            )
        }

        if totalEssentials == 0 && totalUnclassifiedOutflows > 0 {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidCurrency,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: nil,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: monthlyBreakdowns,
                unavailableReason: .unknownEssentials(
                    detail: "All \(totalUnclassifiedOutflows) of outflows in the \(windowMonths.count)-month window are unclassified; classify essential expenses first."
                ),
                warnings: warnings
            )
        }

        let avgMonthlyEssentials = FinancialRounding.normalizedZero(totalEssentials / Decimal(windowMonths.count))
        guard avgMonthlyEssentials > 0 else {
            return RunwayResult(
                asOfDay: asOfDay,
                runwayMonths: nil,
                runwayMonthsRounded: nil,
                currency: liquidCurrency,
                eligibleLiquidCash: eligibleCash,
                averageMonthlyEssentialExpenses: avgMonthlyEssentials,
                windowMonths: windowMonths,
                eligibleAccounts: liquidSnapshot.accountSnapshots,
                excludedAccounts: excludedAccounts,
                essentialCategories: essentialCategoryLabels,
                monthlyBreakdowns: monthlyBreakdowns,
                unavailableReason: .nonPositiveMonthlyEssentials(average: avgMonthlyEssentials),
                warnings: warnings
            )
        }

        if totalUnclassifiedOutflows > 0 {
            warnings.append(CalculationWarning(
                code: "runway_unclassified_outflows",
                severity: .warning,
                message: "Runway window includes \(totalUnclassifiedOutflows) of unclassified outflows that are excluded from essential expenses."
            ))
        }

        let months = FinancialRounding.normalizedZero(eligibleCash / avgMonthlyEssentials)
        return RunwayResult(
            asOfDay: asOfDay,
            runwayMonths: months,
            runwayMonthsRounded: FinancialRounding.runwayMonthsDisplay(months),
            currency: liquidCurrency,
            eligibleLiquidCash: FinancialRounding.normalizedZero(eligibleCash),
            averageMonthlyEssentialExpenses: avgMonthlyEssentials,
            windowMonths: windowMonths,
            eligibleAccounts: liquidSnapshot.accountSnapshots,
            excludedAccounts: excludedAccounts,
            essentialCategories: essentialCategoryLabels,
            monthlyBreakdowns: monthlyBreakdowns,
            unavailableReason: nil,
            warnings: warnings
        )
    }
}
