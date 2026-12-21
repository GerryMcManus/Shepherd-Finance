import Foundation

enum AccountBalanceSource: String, Codable, Sendable {
    case observed
    case derivedFromMovements
    case carriedForward
    case accountFallback
    case missing
    case unknownSign
}

struct AccountBalanceSnapshot: Equatable, Codable, Sendable, Identifiable {
    var id: UUID { accountID }
    let accountID: UUID
    let accountName: String
    let accountKind: AccountKind
    let isActiveOnDate: Bool
    let currency: CurrencyUnit
    let signedBalance: Decimal?
    let source: AccountBalanceSource
    let observationDate: LedgerDay?
    let observationProvenance: String?
    let debtConvention: DebtSignConvention?
    let isOverpayment: Bool
    let isStale: Bool
    let ageDays: Int?
    let unverifiedMovementsAfterObservationCount: Int
    let warnings: [CalculationWarning]
}

struct CurrencyNetWorthSummary: Equatable, Codable, Sendable, Identifiable {
    var id: String { currency.description }
    let currency: CurrencyUnit
    let assetsTotal: Decimal
    let liabilitiesOwed: Decimal
    let overpaymentTotal: Decimal
    let netWorth: Decimal
    let accountBalances: [AccountBalanceSnapshot]
}

struct RecordedNetWorthResult: Equatable, Codable, Sendable {
    let asOfDay: LedgerDay
    let currencyResolution: CurrencyResolution
    let combinedNetWorth: Decimal?
    let combinedAssetsTotal: Decimal?
    let combinedLiabilitiesOwed: Decimal?
    let combinedOverpaymentTotal: Decimal?
    let byCurrency: [CurrencyNetWorthSummary]
    let accountSnapshots: [AccountBalanceSnapshot]
    let excludedInactiveAccounts: [Account]
    let holdingsNotAddedValueByCurrency: [String: Decimal]
    let coverage: CoverageReport
}

struct HistoricalNetWorthPoint: Equatable, Codable, Sendable, Identifiable {
    var id: LedgerDay { day }
    let day: LedgerDay
    let currencyResolution: CurrencyResolution
    let combinedNetWorth: Decimal?
    let combinedAssetsTotal: Decimal?
    let combinedLiabilitiesOwed: Decimal?
    let byCurrency: [CurrencyNetWorthSummary]
    let accountSnapshots: [AccountBalanceSnapshot]
    let missingAccountIDs: [UUID]
    let carriedForwardAccountIDs: [UUID]
    let derivedAccountIDs: [UUID]
    let observedAccountIDs: [UUID]
    let staleAccountIDs: [UUID]
    let unknownSignAccountIDs: [UUID]
    let isComplete: Bool
    let warnings: [CalculationWarning]
}

struct HistoricalNetWorthResult: Equatable, Codable, Sendable {
    let points: [HistoricalNetWorthPoint]
    let allRequestedPointsComplete: Bool
    let policyNote: String
}

enum HistoricalSeriesCadence: String, Codable, Sendable {
    case daily
    case monthEnds
    case observationDays
}

enum NetWorthCalculator {
    static func recordedNetWorth(
        snapshot: FinancialLedgerSnapshot,
        asOf now: Date = Date(),
        referenceNow: Date? = nil,
        filter: FinancialAccountFilter = .allActive,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> RecordedNetWorthResult {
        let cal = policy.calendar
        let asOfDay = LedgerDay(from: now, in: cal)
        let todayDay = LedgerDay(from: referenceNow ?? now, in: cal)
        let candidateAccounts = snapshot.accounts.filter { filter.matchesKindAndID($0) }

        var includedAccounts: [Account] = []
        var excludedInactive: [Account] = []
        var warnings: [CalculationWarning] = []

        for account in candidateAccounts {
            let active = snapshot.isAccountActive(account, on: asOfDay)
            if !filter.includeInactive && !active {
                excludedInactive.append(account)
                if account.balance != 0 {
                    warnings.append(CalculationWarning(
                        code: "inactive_nonzero_balance",
                        severity: .warning,
                        message: "Inactive account \(account.name) has a nonzero stored balance (\(account.balance)) and is excluded from current net worth.",
                        accountID: account.id
                    ))
                }
            } else {
                includedAccounts.append(account)
            }
        }

        let obsByAccount = groupedSortedObservations(snapshot.balanceObservations, policy: policy)
        let txByAccount = Dictionary(grouping: snapshot.transactions, by: \.accountID)

        var accountSnapshots: [AccountBalanceSnapshot] = []
        var missingIDs: [UUID] = []
        var staleIDs: [UUID] = []
        var unknownSignIDs: [UUID] = []
        var accountStatuses: [AccountScopeStatus] = []

        for account in includedAccounts {
            let active = snapshot.isAccountActive(account, on: asOfDay)
            let resolved = resolveRecordedBalance(
                for: account,
                isActiveOnDate: active,
                asOfDay: asOfDay,
                todayDay: todayDay,
                observations: obsByAccount[account.id] ?? [],
                transactions: txByAccount[account.id] ?? [],
                snapshot: snapshot,
                policy: policy
            )
            accountSnapshots.append(resolved)
            warnings.append(contentsOf: resolved.warnings)
            if resolved.source == .missing { missingIDs.append(account.id) }
            if resolved.source == .unknownSign { unknownSignIDs.append(account.id) }
            if resolved.isStale { staleIDs.append(account.id) }

            accountStatuses.append(AccountScopeStatus(
                accountID: account.id,
                name: account.name,
                kind: account.kind,
                isActive: active,
                currency: resolved.currency,
                included: true,
                exclusionReason: nil,
                observationCount: (obsByAccount[account.id] ?? []).filter { $0.day <= asOfDay }.count,
                transactionCount: (txByAccount[account.id] ?? []).count,
                pendingCount: snapshot.pendingTransactions.filter { $0.accountID == account.id }.count
            ))
        }

        for inactive in excludedInactive {
            let (currency, _) = snapshot.resolvedAccountCurrency(for: inactive.id, policy: policy)
            accountStatuses.append(AccountScopeStatus(
                accountID: inactive.id,
                name: inactive.name,
                kind: inactive.kind,
                isActive: false,
                currency: currency,
                included: false,
                exclusionReason: "Account is inactive on \(asOfDay.isoString).",
                observationCount: (obsByAccount[inactive.id] ?? []).count,
                transactionCount: (txByAccount[inactive.id] ?? []).count,
                pendingCount: snapshot.pendingTransactions.filter { $0.accountID == inactive.id }.count
            ))
        }

        // Report holdings separately without ever adding them on top of account balances.
        var holdingsByCurrency: [String: Decimal] = [:]
        let includedIDs = Set(includedAccounts.map(\.id))
        for holding in snapshot.holdings where includedIDs.contains(holding.accountID) {
            let value = holding.currentValue ?? holding.quantity.flatMap { q in holding.marketPrice.map { $0 * q } }
            if let value {
                let currency = snapshot.resolvedAccountCurrency(for: holding.accountID, policy: policy).unit
                holdingsByCurrency[currency.description, default: 0] += value
            }
        }

        let summaries = summarizeByCurrency(accountSnapshots)
        let units = Set(accountSnapshots.map(\.currency))
        let currencyResolution = CurrencyResolution.resolve(units)
        if let explanation = currencyResolution.explanation {
            warnings.append(CalculationWarning(
                code: "mixed_or_unknown_currencies",
                severity: .blocking,
                message: explanation
            ))
        }

        let canCombineSingleCurrency = currencyResolution.singleKnownCode != nil
            && unknownSignIDs.isEmpty
            && missingIDs.count < accountSnapshots.count
        let soleSummary = canCombineSingleCurrency ? summaries.first : nil

        let completeness: CoverageCompleteness
        if case .mixed = currencyResolution {
            completeness = .mixedCurrencies
        } else if case .unknown = currencyResolution {
            completeness = .mixedCurrencies
        } else if includedAccounts.isEmpty || missingIDs.count == includedAccounts.count {
            completeness = .missing
        } else if !missingIDs.isEmpty || !unknownSignIDs.isEmpty || !staleIDs.isEmpty
            || accountSnapshots.contains(where: { $0.source == .accountFallback }) {
            completeness = .partial
        } else {
            completeness = .complete
        }

        let coverage = CoverageReport(
            completeness: completeness,
            accountStatuses: accountStatuses,
            missingAccountIDs: missingIDs,
            staleAccountIDs: staleIDs,
            unknownSignAccountIDs: unknownSignIDs,
            excludedInactiveAccountIDs: excludedInactive.map(\.id),
            currencyResolution: currencyResolution,
            warnings: warnings
        )

        return RecordedNetWorthResult(
            asOfDay: asOfDay,
            currencyResolution: currencyResolution,
            combinedNetWorth: soleSummary?.netWorth,
            combinedAssetsTotal: soleSummary?.assetsTotal,
            combinedLiabilitiesOwed: soleSummary?.liabilitiesOwed,
            combinedOverpaymentTotal: soleSummary?.overpaymentTotal,
            byCurrency: summaries,
            accountSnapshots: accountSnapshots,
            excludedInactiveAccounts: excludedInactive,
            holdingsNotAddedValueByCurrency: holdingsByCurrency,
            coverage: coverage
        )
    }

    static func historicalNetWorth(
        snapshot: FinancialLedgerSnapshot,
        dates: [LedgerDay],
        filter: FinancialAccountFilter = .allActive,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> HistoricalNetWorthResult {
        let sortedDates = Array(Set(dates)).sorted()
        let candidateAccounts = snapshot.accounts.filter { filter.matchesKindAndID($0) }
        let obsByAccount = groupedSortedObservations(snapshot.balanceObservations, policy: policy)
        let txByAccount = Dictionary(grouping: snapshot.transactions, by: \.accountID)

        // Precompute reconciliation intervals for each non-investment account so any
        // discrepancy between observations stops speculative movement interpolation.
        var intervalDiscrepancies: [UUID: [IntervalKey: Decimal]] = [:]
        for account in candidateAccounts {
            let obsList = (obsByAccount[account.id] ?? []).map(\.observation)
            guard obsList.count >= 2 else { continue }
            let report = BalanceReconciliationEngine.reconcile(
                account: account,
                observations: obsList,
                postedTransactions: txByAccount[account.id] ?? [],
                pendingTransactions: [],
                calendar: policy.calendar
            )
            var map: [IntervalKey: Decimal] = [:]
            for interval in report.intervals {
                map[IntervalKey(openingID: interval.opening.id, closingID: interval.closing.id)] = interval.discrepancy
            }
            intervalDiscrepancies[account.id] = map
        }

        let points: [HistoricalNetWorthPoint] = sortedDates.map { pointDay in
            var snapshots: [AccountBalanceSnapshot] = []
            var missingIDs: [UUID] = []
            var carriedIDs: [UUID] = []
            var derivedIDs: [UUID] = []
            var observedIDs: [UUID] = []
            var staleIDs: [UUID] = []
            var unknownSignIDs: [UUID] = []
            var pointWarnings: [CalculationWarning] = []

            for account in candidateAccounts {
                let active = snapshot.isAccountActive(account, on: pointDay)
                if !filter.includeInactive && !active {
                    continue
                }
                let resolved = resolveHistoricalBalance(
                    for: account,
                    isActiveOnDate: active,
                    pointDay: pointDay,
                    observations: obsByAccount[account.id] ?? [],
                    transactions: txByAccount[account.id] ?? [],
                    discrepancies: intervalDiscrepancies[account.id] ?? [:],
                    snapshot: snapshot,
                    policy: policy
                )
                snapshots.append(resolved)
                pointWarnings.append(contentsOf: resolved.warnings)
                switch resolved.source {
                case .observed: observedIDs.append(account.id)
                case .derivedFromMovements: derivedIDs.append(account.id)
                case .carriedForward: carriedIDs.append(account.id)
                case .missing: missingIDs.append(account.id)
                case .unknownSign: unknownSignIDs.append(account.id)
                case .accountFallback: missingIDs.append(account.id)
                }
                if resolved.isStale { staleIDs.append(account.id) }
            }

            let knownSnapshots = snapshots.filter { $0.signedBalance != nil }
            let summaries = summarizeByCurrency(snapshots)
            let units = Set(snapshots.map(\.currency))
            let currencyResolution = CurrencyResolution.resolve(units)
            if let explanation = currencyResolution.explanation {
                pointWarnings.append(CalculationWarning(
                    code: "mixed_or_unknown_currencies",
                    severity: .blocking,
                    message: explanation
                ))
            }

            let canCombine = currencyResolution.singleKnownCode != nil
                && !knownSnapshots.isEmpty
                && unknownSignIDs.isEmpty
            let soleSummary = canCombine ? summaries.first : nil
            let isComplete = !snapshots.isEmpty
                && missingIDs.isEmpty
                && unknownSignIDs.isEmpty
                && currencyResolution.singleKnownCode != nil

            return HistoricalNetWorthPoint(
                day: pointDay,
                currencyResolution: currencyResolution,
                combinedNetWorth: soleSummary?.netWorth,
                combinedAssetsTotal: soleSummary?.assetsTotal,
                combinedLiabilitiesOwed: soleSummary?.liabilitiesOwed,
                byCurrency: summaries,
                accountSnapshots: snapshots,
                missingAccountIDs: missingIDs,
                carriedForwardAccountIDs: carriedIDs,
                derivedAccountIDs: derivedIDs,
                observedAccountIDs: observedIDs,
                staleAccountIDs: staleIDs,
                unknownSignAccountIDs: unknownSignIDs,
                isComplete: isComplete,
                warnings: pointWarnings
            )
        }

        let allComplete = !points.isEmpty && points.allSatisfy(\.isComplete)
        return HistoricalNetWorthResult(
            points: points,
            allRequestedPointsComplete: allComplete,
            policyNote: "Historical points use dated observations and reconciled movement history only; current balances are never projected backward."
        )
    }

    static func historicalNetWorthSeries(
        snapshot: FinancialLedgerSnapshot,
        from startDay: LedgerDay,
        through endDay: LedgerDay,
        cadence: HistoricalSeriesCadence = .monthEnds,
        filter: FinancialAccountFilter = .allActive,
        policy: FinancialCalculationPolicy = FinancialCalculationPolicy()
    ) -> HistoricalNetWorthResult {
        guard startDay <= endDay else {
            return HistoricalNetWorthResult(
                points: [],
                allRequestedPointsComplete: false,
                policyNote: "Start date must be on or before end date."
            )
        }
        let dates: [LedgerDay]
        switch cadence {
        case .daily:
            var list: [LedgerDay] = []
            var cursor = startDay
            while cursor <= endDay {
                list.append(cursor)
                cursor = cursor.addingDays(1)
            }
            dates = list
        case .monthEnds:
            var list: [LedgerDay] = []
            var ym = startDay.yearMonth
            let endYM = endDay.yearMonth
            while ym <= endYM {
                let candidate = min(ym.lastDay, endDay)
                if candidate >= startDay {
                    list.append(candidate)
                }
                ym = ym.addingMonths(1)
            }
            dates = list
        case .observationDays:
            let cal = policy.calendar
            let obsDays = snapshot.balanceObservations.map {
                LedgerCalendar.ledgerDay(for: $0.effectiveDate, interpretation: policy.dateInterpretation, calendar: cal)
            }.filter { $0 >= startDay && $0 <= endDay }
            dates = Array(Set(obsDays)).sorted()
        }
        return historicalNetWorth(snapshot: snapshot, dates: dates, filter: filter, policy: policy)
    }

    // MARK: - Internal Helpers

    private struct DatedObservation {
        let observation: BalanceObservation
        let day: LedgerDay
    }

    private struct IntervalKey: Hashable {
        let openingID: UUID
        let closingID: UUID
    }

    private static func groupedSortedObservations(
        _ observations: [BalanceObservation],
        policy: FinancialCalculationPolicy
    ) -> [UUID: [DatedObservation]] {
        let cal = policy.calendar
        let dated = observations.map { obs in
            DatedObservation(
                observation: obs,
                day: LedgerCalendar.ledgerDay(for: obs.effectiveDate, interpretation: policy.dateInterpretation, calendar: cal)
            )
        }
        return Dictionary(grouping: dated, by: { $0.observation.accountID }).mapValues { list in
            list.sorted {
                if $0.day != $1.day { return $0.day < $1.day }
                if $0.observation.effectiveDate != $1.observation.effectiveDate {
                    return $0.observation.effectiveDate < $1.observation.effectiveDate
                }
                return $0.observation.recordedAt < $1.observation.recordedAt
            }
        }
    }

    private static func resolveRecordedBalance(
        for account: Account,
        isActiveOnDate: Bool,
        asOfDay: LedgerDay,
        todayDay: LedgerDay,
        observations: [DatedObservation],
        transactions: [Transaction],
        snapshot: FinancialLedgerSnapshot,
        policy: FinancialCalculationPolicy
    ) -> AccountBalanceSnapshot {
        let (accountCurrency, obsCurrencyMismatch) = snapshot.resolvedAccountCurrency(for: account.id, policy: policy)
        var warnings: [CalculationWarning] = []
        if obsCurrencyMismatch {
            warnings.append(CalculationWarning(
                code: "currency_mismatch_observations",
                severity: .blocking,
                message: "Account \(account.name) has balance observations in multiple currencies.",
                accountID: account.id
            ))
        }

        if snapshot.accountSignStatuses[account.id] == .unknown {
            warnings.append(CalculationWarning(
                code: "unknown_debt_sign",
                severity: .blocking,
                message: "Balance sign convention for \(account.name) is unknown and cannot be assumed.",
                accountID: account.id
            ))
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: accountCurrency,
                signedBalance: nil,
                source: .unknownSign,
                observationDate: nil,
                observationProvenance: nil,
                debtConvention: nil,
                isOverpayment: false,
                isStale: false,
                ageDays: nil,
                unverifiedMovementsAfterObservationCount: 0,
                warnings: warnings
            )
        }

        let eligibleObs = observations.filter { $0.day <= asOfDay }
        if let latest = eligibleObs.last {
            let signed = FinancialRounding.normalizedZero(
                latest.observation.debtConvention.normalizedSignedBalance(
                    raw: latest.observation.rawAmount,
                    accountKind: account.kind
                )
            )
            let ageDays = max(0, latest.day.daysCount(through: asOfDay) - 1)
            let isStale = ageDays > policy.staleObservationDays
            if isStale {
                warnings.append(CalculationWarning(
                    code: "stale_observation",
                    severity: .warning,
                    message: "Latest balance observation for \(account.name) is \(ageDays) days old (from \(latest.day.isoString)).",
                    accountID: account.id
                ))
            }
            let cal = policy.calendar
            let postObsCount = transactions.filter { tx in
                let txDay = LedgerCalendar.ledgerDay(for: tx.postedAt, interpretation: policy.dateInterpretation, calendar: cal)
                guard txDay <= asOfDay else { return false }
                return latest.observation.cutoffBoundary == .endOfDay ? txDay > latest.day : txDay >= latest.day
            }.count
            if postObsCount > 0 {
                warnings.append(CalculationWarning(
                    code: "movements_after_observation",
                    severity: .info,
                    message: "\(postObsCount) posted transaction(s) on \(account.name) occurred after the latest balance observation (\(latest.day.isoString)).",
                    accountID: account.id
                ))
            }
            let isOverpayment = (account.kind == .creditCard || account.kind == .loan) && signed > 0
            if isOverpayment {
                warnings.append(CalculationWarning(
                    code: "liability_overpayment",
                    severity: .info,
                    message: "\(account.name) carries a credit/overpayment balance of \(signed).",
                    accountID: account.id
                ))
            }
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: CurrencyUnit(raw: latest.observation.currency),
                signedBalance: signed,
                source: .observed,
                observationDate: latest.day,
                observationProvenance: latest.observation.provenance,
                debtConvention: latest.observation.debtConvention,
                isOverpayment: isOverpayment,
                isStale: isStale,
                ageDays: ageDays,
                unverifiedMovementsAfterObservationCount: postObsCount,
                warnings: warnings
            )
        }

        // No observation <= asOfDay. Never fall back to current Account.balance for past dates
        // or when future observations already exist after asOfDay.
        let hasFutureObservations = observations.contains { $0.day > asOfDay }
        if policy.allowCurrentAccountBalanceFallback && asOfDay >= todayDay && !hasFutureObservations {
            let signed = FinancialRounding.normalizedZero(account.balance)
            let isLiability = account.kind == .creditCard || account.kind == .loan
            let isOverpayment = isLiability && signed > 0
            warnings.append(CalculationWarning(
                code: "missing_observation_fallback",
                severity: .warning,
                message: "No dated balance observation recorded for \(account.name); using stored account balance.",
                accountID: account.id
            ))
            if isOverpayment {
                warnings.append(CalculationWarning(
                    code: "unconfirmed_positive_liability",
                    severity: .warning,
                    message: "\(account.name) has a positive balance (\(signed)) without a dated observation; confirm whether this is an overpayment or unnegated debt.",
                    accountID: account.id
                ))
            }
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: accountCurrency,
                signedBalance: signed,
                source: .accountFallback,
                observationDate: nil,
                observationProvenance: nil,
                debtConvention: .signed,
                isOverpayment: isOverpayment,
                isStale: true,
                ageDays: nil,
                unverifiedMovementsAfterObservationCount: transactions.count,
                warnings: warnings
            )
        }

        warnings.append(CalculationWarning(
            code: "missing_balance",
            severity: .warning,
            message: "No dated balance observation exists for \(account.name) on or before \(asOfDay.isoString).",
            accountID: account.id
        ))
        return AccountBalanceSnapshot(
            accountID: account.id,
            accountName: account.name,
            accountKind: account.kind,
            isActiveOnDate: isActiveOnDate,
            currency: accountCurrency,
            signedBalance: nil,
            source: .missing,
            observationDate: nil,
            observationProvenance: nil,
            debtConvention: nil,
            isOverpayment: false,
            isStale: false,
            ageDays: nil,
            unverifiedMovementsAfterObservationCount: 0,
            warnings: warnings
        )
    }

    private static func resolveHistoricalBalance(
        for account: Account,
        isActiveOnDate: Bool,
        pointDay: LedgerDay,
        observations: [DatedObservation],
        transactions: [Transaction],
        discrepancies: [IntervalKey: Decimal],
        snapshot: FinancialLedgerSnapshot,
        policy: FinancialCalculationPolicy
    ) -> AccountBalanceSnapshot {
        let (accountCurrency, obsCurrencyMismatch) = snapshot.resolvedAccountCurrency(for: account.id, policy: policy)
        var warnings: [CalculationWarning] = []
        if obsCurrencyMismatch {
            warnings.append(CalculationWarning(
                code: "currency_mismatch_observations",
                severity: .blocking,
                message: "Account \(account.name) has balance observations in multiple currencies.",
                accountID: account.id
            ))
        }

        if snapshot.accountSignStatuses[account.id] == .unknown {
            warnings.append(CalculationWarning(
                code: "unknown_debt_sign",
                severity: .blocking,
                message: "Balance sign convention for \(account.name) is unknown on \(pointDay.isoString).",
                accountID: account.id
            ))
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: accountCurrency,
                signedBalance: nil,
                source: .unknownSign,
                observationDate: nil,
                observationProvenance: nil,
                debtConvention: nil,
                isOverpayment: false,
                isStale: false,
                ageDays: nil,
                unverifiedMovementsAfterObservationCount: 0,
                warnings: warnings
            )
        }

        guard let obsIndex = observations.lastIndex(where: { $0.day <= pointDay }) else {
            warnings.append(CalculationWarning(
                code: "missing_historical_observation",
                severity: .warning,
                message: "\(account.name) has no balance observation on or before \(pointDay.isoString).",
                accountID: account.id
            ))
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: accountCurrency,
                signedBalance: nil,
                source: .missing,
                observationDate: nil,
                observationProvenance: nil,
                debtConvention: nil,
                isOverpayment: false,
                isStale: false,
                ageDays: nil,
                unverifiedMovementsAfterObservationCount: 0,
                warnings: warnings
            )
        }

        let obs = observations[obsIndex]
        let nextObs = (obsIndex + 1 < observations.count) ? observations[obsIndex + 1] : nil
        let obsSigned = FinancialRounding.normalizedZero(
            obs.observation.debtConvention.normalizedSignedBalance(
                raw: obs.observation.rawAmount,
                accountKind: account.kind
            )
        )
        let obsCurrency = CurrencyUnit(raw: obs.observation.currency)
        let ageDays = max(0, obs.day.daysCount(through: pointDay) - 1)
        let isStale = ageDays > policy.staleObservationDays
        if isStale {
            warnings.append(CalculationWarning(
                code: "stale_historical_observation",
                severity: .warning,
                message: "\(account.name) relies on observation from \(obs.day.isoString) (\(ageDays) days before \(pointDay.isoString)).",
                accountID: account.id
            ))
        }

        // Exact end-of-day observation on the point date itself.
        if obs.day == pointDay && obs.observation.cutoffBoundary == .endOfDay {
            let isOverpayment = (account.kind == .creditCard || account.kind == .loan) && obsSigned > 0
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: obsCurrency,
                signedBalance: obsSigned,
                source: .observed,
                observationDate: obs.day,
                observationProvenance: obs.observation.provenance,
                debtConvention: obs.observation.debtConvention,
                isOverpayment: isOverpayment,
                isStale: isStale,
                ageDays: ageDays,
                unverifiedMovementsAfterObservationCount: 0,
                warnings: warnings
            )
        }

        let isInvestmentAccount = account.kind == .brokerage || account.kind == .retirement
        let cal = policy.calendar
        let intervening = transactions.filter { tx in
            let txDay = LedgerCalendar.ledgerDay(for: tx.postedAt, interpretation: policy.dateInterpretation, calendar: cal)
            guard txDay <= pointDay else { return false }
            return obs.observation.cutoffBoundary == .endOfDay ? txDay > obs.day : txDay >= obs.day
        }

        let hasIntervalDiscrepancy: Bool
        if let nextObs {
            let key = IntervalKey(openingID: obs.observation.id, closingID: nextObs.observation.id)
            let discrepancy = discrepancies[key] ?? 0
            hasIntervalDiscrepancy = discrepancy != 0
            if hasIntervalDiscrepancy {
                warnings.append(CalculationWarning(
                    code: "interval_discrepancy_carry_forward",
                    severity: .warning,
                    message: "\(account.name) interval \(obs.day.isoString)–\(nextObs.day.isoString) has reconciliation discrepancy \(discrepancy); carrying forward prior observation.",
                    accountID: account.id
                ))
            }
        } else {
            hasIntervalDiscrepancy = false
        }

        let mayApplyMovements = switch policy.historicalMovementPolicy {
        case .reconciledIntervalsOnly: nextObs != nil
        case .observationsAndDefensibleMovements: true
        case .observationsCarryForwardOnly: false
        }
        if mayApplyMovements
            && !isInvestmentAccount
            && !hasIntervalDiscrepancy
            && !intervening.isEmpty {
            let movementSum = intervening.reduce(Decimal.zero) { $0 + $1.amount }
            let derived = FinancialRounding.normalizedZero(obsSigned + movementSum)
            let isOverpayment = (account.kind == .creditCard || account.kind == .loan) && derived > 0
            let unverifiedCount = nextObs == nil ? intervening.count : 0
            if unverifiedCount > 0 {
                warnings.append(CalculationWarning(
                    code: "derived_without_closing_observation",
                    severity: .info,
                    message: "\(account.name) on \(pointDay.isoString) derives from \(obs.day.isoString) plus \(unverifiedCount) posted movement(s) without a closing observation.",
                    accountID: account.id
                ))
            }
            return AccountBalanceSnapshot(
                accountID: account.id,
                accountName: account.name,
                accountKind: account.kind,
                isActiveOnDate: isActiveOnDate,
                currency: obsCurrency,
                signedBalance: derived,
                source: .derivedFromMovements,
                observationDate: obs.day,
                observationProvenance: obs.observation.provenance,
                debtConvention: obs.observation.debtConvention,
                isOverpayment: isOverpayment,
                isStale: isStale,
                ageDays: ageDays,
                unverifiedMovementsAfterObservationCount: unverifiedCount,
                warnings: warnings
            )
        }

        // Exact start-of-day observation on pointDay with no same-day transactions counts as observed.
        let source: AccountBalanceSource = (obs.day == pointDay && intervening.isEmpty) ? .observed : .carriedForward
        if source == .carriedForward && !hasIntervalDiscrepancy {
            warnings.append(CalculationWarning(
                code: "carried_forward_balance",
                severity: .info,
                message: "\(account.name) on \(pointDay.isoString) carries forward observation from \(obs.day.isoString).",
                accountID: account.id
            ))
        }
        let isOverpayment = (account.kind == .creditCard || account.kind == .loan) && obsSigned > 0
        return AccountBalanceSnapshot(
            accountID: account.id,
            accountName: account.name,
            accountKind: account.kind,
            isActiveOnDate: isActiveOnDate,
            currency: obsCurrency,
            signedBalance: obsSigned,
            source: source,
            observationDate: obs.day,
            observationProvenance: obs.observation.provenance,
            debtConvention: obs.observation.debtConvention,
            isOverpayment: isOverpayment,
            isStale: isStale,
            ageDays: ageDays,
            unverifiedMovementsAfterObservationCount: 0,
            warnings: warnings
        )
    }

    private static func summarizeByCurrency(_ snapshots: [AccountBalanceSnapshot]) -> [CurrencyNetWorthSummary] {
        let grouped = Dictionary(grouping: snapshots, by: \.currency)
        return grouped.keys.sorted().map { currency in
            let rows = grouped[currency] ?? []
            var assets: Decimal = 0
            var liabilitiesOwed: Decimal = 0
            var overpayments: Decimal = 0
            var net: Decimal = 0
            for row in rows {
                guard let bal = row.signedBalance else { continue }
                net += bal
                if bal >= 0 {
                    assets += bal
                } else {
                    liabilitiesOwed += -bal
                }
                if row.isOverpayment && bal > 0 {
                    overpayments += bal
                }
            }
            return CurrencyNetWorthSummary(
                currency: currency,
                assetsTotal: FinancialRounding.normalizedZero(assets),
                liabilitiesOwed: FinancialRounding.normalizedZero(liabilitiesOwed),
                overpaymentTotal: FinancialRounding.normalizedZero(overpayments),
                netWorth: FinancialRounding.normalizedZero(net),
                accountBalances: rows
            )
        }
    }
}
