import Foundation
import CryptoKit

// MARK: - Debt Sign & Balance Observations

enum DebtSignConvention: String, Codable, CaseIterable, Sendable {
    case signed
    case positiveMeansDebt

    var label: String {
        switch self {
        case .signed: "Signed balance (negative = owed)"
        case .positiveMeansDebt: "Statement debt positive (positive = owed)"
        }
    }

    /// Normalizes a raw observation amount for the account kind without ever
    /// double-negating an already signed balance. Overpayments on liability
    /// statements (negative under `positiveMeansDebt`) become positive signed balances.
    func normalizedSignedBalance(raw: Decimal, accountKind: AccountKind) -> Decimal {
        switch self {
        case .signed:
            return raw
        case .positiveMeansDebt:
            switch accountKind {
            case .creditCard, .loan:
                return raw == 0 ? 0 : -raw
            case .checking, .savings, .brokerage, .retirement:
                return raw
            }
        }
    }
}

enum CutoffBoundary: String, Codable, CaseIterable, Sendable {
    case endOfDay
    case startOfDay
}

enum ObservationSource: String, Codable, Sendable {
    case manual
    case gmailSummary
    case brokerageSnapshot
    case statementImport
}

struct BalanceObservation: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var accountID: UUID
    var effectiveDate: Date
    var cutoffBoundary: CutoffBoundary
    var recordedAt: Date
    var rawAmount: Decimal
    var signedBalance: Decimal
    var debtConvention: DebtSignConvention
    var currency: String
    var sourceKind: ObservationSource
    var provenance: String
    var importBatchID: UUID?

    init(
        id: UUID = UUID(),
        accountID: UUID,
        effectiveDate: Date,
        cutoffBoundary: CutoffBoundary = .endOfDay,
        recordedAt: Date = Date(),
        rawAmount: Decimal,
        accountKind: AccountKind,
        debtConvention: DebtSignConvention = .signed,
        currency: String = "USD",
        sourceKind: ObservationSource,
        provenance: String,
        importBatchID: UUID? = nil
    ) {
        self.id = id
        self.accountID = accountID
        self.effectiveDate = effectiveDate
        self.cutoffBoundary = cutoffBoundary
        self.recordedAt = recordedAt
        self.rawAmount = rawAmount
        self.signedBalance = debtConvention.normalizedSignedBalance(raw: rawAmount, accountKind: accountKind)
        self.debtConvention = debtConvention
        self.currency = currency
        self.sourceKind = sourceKind
        self.provenance = provenance
        self.importBatchID = importBatchID
    }

    init(
        id: UUID,
        accountID: UUID,
        effectiveDate: Date,
        cutoffBoundary: CutoffBoundary,
        recordedAt: Date,
        rawAmount: Decimal,
        signedBalance: Decimal,
        debtConvention: DebtSignConvention,
        currency: String,
        sourceKind: ObservationSource,
        provenance: String,
        importBatchID: UUID?
    ) {
        self.id = id
        self.accountID = accountID
        self.effectiveDate = effectiveDate
        self.cutoffBoundary = cutoffBoundary
        self.recordedAt = recordedAt
        self.rawAmount = rawAmount
        self.signedBalance = signedBalance
        self.debtConvention = debtConvention
        self.currency = currency
        self.sourceKind = sourceKind
        self.provenance = provenance
        self.importBatchID = importBatchID
    }
}

struct IntervalReconciliation: Identifiable, Equatable, Sendable {
    var id: String { "\(opening.id.uuidString)->\(closing.id.uuidString)" }
    var opening: BalanceObservation
    var closing: BalanceObservation
    var currency: String
    var postedTransactionCount: Int
    var postedMovementsSum: Decimal
    var transferLegCount: Int
    var expectedClosingBalance: Decimal
    var discrepancy: Decimal
    var excludedPendingCount: Int
    var excludedPendingSum: Decimal
    var valuationChange: Decimal?
    var warnings: [String]
    var candidateCauses: [String]

    var isExact: Bool { discrepancy == 0 }
}

struct BalanceReconciliationReport: Equatable, Sendable {
    var account: Account
    var observations: [BalanceObservation]
    var intervals: [IntervalReconciliation]
    var unreconciledBeforeOpeningCount: Int
    var unreconciledBeforeOpeningSum: Decimal
    var unreconciledAfterClosingCount: Int
    var unreconciledAfterClosingSum: Decimal
    var excludedPendingCount: Int
    var excludedPendingSum: Decimal
    var statusNotes: [String]
}

enum BalanceReconciliationEngine {
    static func reconcile(
        account: Account,
        observations: [BalanceObservation],
        postedTransactions: [Transaction],
        pendingTransactions: [PendingTransaction],
        calendar: Calendar = .current
    ) -> BalanceReconciliationReport {
        // Compare ledger days, not instants. Imported rows sit at midnight UTC, so a balance
        // saved in the evening would otherwise absorb the next day's postings.
        func day(_ date: Date) -> LedgerDay { LedgerCalendar.ledgerDay(for: date, calendar: calendar) }
        func isAfter(_ tx: Transaction, _ observation: BalanceObservation) -> Bool {
            observation.cutoffBoundary == .endOfDay
                ? day(tx.postedAt) > day(observation.effectiveDate)
                : day(tx.postedAt) >= day(observation.effectiveDate)
        }
        let sortedObs = observations
            .filter { $0.accountID == account.id }
            .sorted {
                if $0.effectiveDate != $1.effectiveDate { return $0.effectiveDate < $1.effectiveDate }
                return $0.recordedAt < $1.recordedAt
            }
        let accountTx = postedTransactions.filter { $0.accountID == account.id }
        let accountPending = pendingTransactions.filter { $0.accountID == account.id }
        let pendingSum = accountPending.reduce(Decimal.zero) { $0 + $1.amount }

        var notes: [String] = []
        if sortedObs.count < 2 {
            notes.append(sortedObs.isEmpty
                ? "No dated balance observations recorded yet for \(account.name)."
                : "One balance observation recorded; add a closing observation to reconcile an interval.")
        }

        let isInvestmentAccount = account.kind == .brokerage || account.kind == .retirement
        var intervals: [IntervalReconciliation] = []

        if sortedObs.count >= 2 {
            for index in 0..<(sortedObs.count - 1) {
                let opening = sortedObs[index]
                let closing = sortedObs[index + 1]
                var warnings: [String] = []
                var causes: [String] = []

                let currency = opening.currency == closing.currency ? opening.currency : "\(opening.currency)/\(closing.currency)"
                if opening.currency != closing.currency {
                    warnings.append("Currency mismatch between observations (\(opening.currency) vs \(closing.currency)).")
                }

                let inInterval = accountTx.filter { isAfter($0, opening) && !isAfter($0, closing) }

                let intervalPending = accountPending.filter { p in
                    p.day >= opening.effectiveDate && p.day <= closing.effectiveDate
                }
                let intervalPendingSum = intervalPending.reduce(Decimal.zero) { $0 + $1.amount }

                let postedSum = inInterval.reduce(Decimal.zero) { $0 + $1.amount }
                let transferCount = inInterval.filter(\.isTransfer).count
                let expectedClosing = opening.signedBalance + postedSum
                let rawDiscrepancy = closing.signedBalance - expectedClosing

                let spanDays = closing.effectiveDate.timeIntervalSince(opening.effectiveDate) / 86_400
                if spanDays > 45 {
                    warnings.append("Interval spans \(Int(spanDays.rounded())) days without an intermediate balance observation (possible missing statement period).")
                }
                if inInterval.isEmpty && closing.signedBalance != opening.signedBalance && !isInvestmentAccount {
                    warnings.append("No posted transactions recorded in this interval despite a balance change.")
                }

                var valuationChange: Decimal? = nil
                var reportedDiscrepancy = rawDiscrepancy
                if isInvestmentAccount {
                    // For brokerage/retirement accounts, separate market valuation changes from cash movements.
                    valuationChange = rawDiscrepancy
                    if rawDiscrepancy != 0 {
                        warnings.append("Brokerage market valuation change of \(rawDiscrepancy.currency) is separated from cash movements.")
                    }
                    reportedDiscrepancy = 0
                } else if rawDiscrepancy != 0 {
                    if !intervalPending.isEmpty {
                        if intervalPendingSum == rawDiscrepancy || -intervalPendingSum == rawDiscrepancy {
                            causes.append("Pending transactions in this window total \(intervalPendingSum.currency), matching the discrepancy.")
                        } else if intervalPending.contains(where: { $0.amount == rawDiscrepancy || -$0.amount == rawDiscrepancy }) {
                            causes.append("A pending transaction in this window matches the discrepancy amount.")
                        }
                    }
                    let nearbyOutside = accountTx.filter { tx in
                        !inInterval.contains(where: { $0.id == tx.id }) &&
                        (abs(tx.postedAt.timeIntervalSince(opening.effectiveDate)) <= 172_800
                         || abs(tx.postedAt.timeIntervalSince(closing.effectiveDate)) <= 172_800)
                    }
                    if nearbyOutside.contains(where: { $0.amount == rawDiscrepancy || -$0.amount == rawDiscrepancy }) {
                        causes.append("A posted transaction near the statement cutoff date matches the discrepancy amount.")
                    }
                    let unreviewedCount = inInterval.filter(\.needsReview).count
                    if unreviewedCount > 0 {
                        causes.append("\(unreviewedCount) posted item(s) in this interval still need review.")
                    }
                    if causes.isEmpty {
                        causes.append("Check for missing transactions, unrecorded fees/interest, or an incorrect statement sign.")
                    }
                }

                intervals.append(IntervalReconciliation(
                    opening: opening,
                    closing: closing,
                    currency: currency,
                    postedTransactionCount: inInterval.count,
                    postedMovementsSum: postedSum,
                    transferLegCount: transferCount,
                    expectedClosingBalance: expectedClosing,
                    discrepancy: reportedDiscrepancy,
                    excludedPendingCount: intervalPending.count,
                    excludedPendingSum: intervalPendingSum,
                    valuationChange: valuationChange,
                    warnings: warnings,
                    candidateCauses: causes
                ))
            }
        }

        let beforeOpening: [Transaction]
        let afterClosing: [Transaction]
        if let first = sortedObs.first, let last = sortedObs.last {
            beforeOpening = accountTx.filter { !isAfter($0, first) }
            afterClosing = accountTx.filter { isAfter($0, last) }
            if !beforeOpening.isEmpty {
                notes.append("\(beforeOpening.count) posted transaction(s) precede the earliest balance observation.")
            }
            if !afterClosing.isEmpty {
                notes.append("\(afterClosing.count) posted transaction(s) follow the latest balance observation.")
            }
        } else {
            beforeOpening = []
            afterClosing = accountTx
        }

        return BalanceReconciliationReport(
            account: account,
            observations: sortedObs,
            intervals: intervals,
            unreconciledBeforeOpeningCount: beforeOpening.count,
            unreconciledBeforeOpeningSum: beforeOpening.reduce(Decimal.zero) { $0 + $1.amount },
            unreconciledAfterClosingCount: afterClosing.count,
            unreconciledAfterClosingSum: afterClosing.reduce(Decimal.zero) { $0 + $1.amount },
            excludedPendingCount: accountPending.count,
            excludedPendingSum: pendingSum,
            statusNotes: notes
        )
    }
}

// MARK: - Transfer & Card Payment Candidates

enum TransferCandidateKind: String, Codable, Sendable {
    case internalTransfer
    case cardPayment
    case loanPayment
    case missingLeg

    var label: String {
        switch self {
        case .internalTransfer: "Internal transfer"
        case .cardPayment: "Credit card payment"
        case .loanPayment: "Loan payment"
        case .missingLeg: "One-sided transfer / payment"
        }
    }
}

enum TransferCandidateStatus: String, Codable, Sendable {
    case pendingReview
    case approved
    case rejected
}

enum TransferUncertaintyReason: Equatable, Sendable {
    case competingMatches
    case missingCounterpart
    case feeDifference(Decimal)
    case splitPayment
    case crossMonthSettlement

    var label: String {
        switch self {
        case .competingMatches: "Competing opposite-side matches exist; verify the exact pair."
        case .missingCounterpart: "Only one side was found; counterpart account may not be imported yet."
        case .feeDifference(let fee): "Amounts differ by \(fee.currency) (possible transfer fee)."
        case .splitPayment: "Multiple outflows sum to this payment."
        case .crossMonthSettlement: "Legs posted across a month boundary."
        }
    }
}

struct TransferCandidate: Identifiable, Equatable, Sendable {
    var id: UUID
    var kind: TransferCandidateKind
    var outflowID: UUID?
    var secondaryOutflowID: UUID?
    var inflowID: UUID?
    var amount: Decimal
    var feeDifference: Decimal?
    var crossesMonth: Bool
    var requiresReview: Bool
    var uncertaintyReason: TransferUncertaintyReason?
    var evidence: String
    var status: TransferCandidateStatus
    var previousOutflowIsTransfer: Bool?
    var previousSecondaryOutflowIsTransfer: Bool?
    var previousInflowIsTransfer: Bool?
    var decidedAt: Date?
    var createdAt: Date

    /// Still needs a decision. Pairs already flagged on both legs do not.
    var isOpen: Bool { status == .pendingReview && requiresReview }
    var legIDs: [UUID] { [outflowID, secondaryOutflowID, inflowID].compactMap { $0 } }
}

struct TransferDetectionReport: Equatable, Sendable {
    var candidates: [TransferCandidate]
    var unresolvedOutflowImpact: Decimal
    var unresolvedInflowImpact: Decimal
    var pendingReviewCount: Int
}

enum TransferCandidateDetector {
    private static let maxWindowSeconds: TimeInterval = 5 * 86_400

    static func detect(
        accounts: [Account],
        transactions: [Transaction],
        existingDecisions: [TransferCandidate] = []
    ) -> [TransferCandidate] {
        let accountMap = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let txMap = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })

        // Key existing decisions by (outflowID, secondaryOutflowID, inflowID) so approved/rejected choices persist across rescans.
        var existingByPair: [String: TransferCandidate] = [:]
        for decision in existingDecisions {
            let key = pairKey(outflowID: decision.outflowID, secondaryOutflowID: decision.secondaryOutflowID, inflowID: decision.inflowID)
            existingByPair[key] = decision
        }

        let outflows = transactions.filter { $0.amount < 0 }.sorted { $0.postedAt < $1.postedAt }
        let inflows = transactions.filter { $0.amount > 0 }.sorted { $0.postedAt < $1.postedAt }

        var outflowMatches: [UUID: [Transaction]] = [:]
        var inflowMatches: [UUID: [Transaction]] = [:]

        for out in outflows {
            for inc in inflows {
                guard out.accountID != inc.accountID else { continue }
                guard abs(inc.postedAt.timeIntervalSince(out.postedAt)) <= maxWindowSeconds else { continue }
                if out.amount + inc.amount == 0 {
                    outflowMatches[out.id, default: []].append(inc)
                    inflowMatches[inc.id, default: []].append(out)
                }
            }
        }

        var results: [TransferCandidate] = []
        var matchedOutflows: Set<UUID> = []
        var matchedInflows: Set<UUID> = []

        // 1. Exact opposite-amount pairs across owned accounts.
        for out in outflows {
            for inc in outflowMatches[out.id, default: []] {
                let competing = (outflowMatches[out.id]?.count ?? 0) > 1 || (inflowMatches[inc.id]?.count ?? 0) > 1
                let outAccount = accountMap[out.accountID]
                let inAccount = accountMap[inc.accountID]
                let kind: TransferCandidateKind
                if outAccount?.kind == .creditCard || inAccount?.kind == .creditCard {
                    kind = .cardPayment
                } else if outAccount?.kind == .loan || inAccount?.kind == .loan {
                    kind = .loanPayment
                } else {
                    kind = .internalTransfer
                }

                let crosses = crossesMonthBoundary(out.postedAt, inc.postedAt)
                let uncertainty: TransferUncertaintyReason? = competing ? .competingMatches : (crosses ? .crossMonthSettlement : nil)
                let requiresReview = competing || !(out.isTransfer && inc.isTransfer)

                let outLabel = "\(outAccount?.name ?? "Account") (\(out.merchant))"
                let inLabel = "\(inAccount?.name ?? "Account") (\(inc.merchant))"
                let evidence = "\(outLabel) \(out.amount.currency) on \(shortDate(out.postedAt)) ↔ \(inLabel) \(inc.amount.currency) on \(shortDate(inc.postedAt))"

                let key = pairKey(outflowID: out.id, secondaryOutflowID: nil, inflowID: inc.id)
                if var preserved = existingByPair[key] {
                    preserved.kind = kind
                    preserved.crossesMonth = crosses
                    preserved.evidence = evidence
                    preserved.uncertaintyReason = uncertainty
                    results.append(preserved)
                } else {
                    results.append(TransferCandidate(
                        id: UUID(),
                        kind: kind,
                        outflowID: out.id,
                        secondaryOutflowID: nil,
                        inflowID: inc.id,
                        amount: inc.amount,
                        feeDifference: nil,
                        crossesMonth: crosses,
                        requiresReview: requiresReview,
                        uncertaintyReason: uncertainty,
                        evidence: evidence,
                        status: .pendingReview,
                        previousOutflowIsTransfer: out.isTransfer,
                        previousSecondaryOutflowIsTransfer: nil,
                        previousInflowIsTransfer: inc.isTransfer,
                        decidedAt: nil,
                        createdAt: Date()
                    ))
                }
                matchedOutflows.insert(out.id)
                matchedInflows.insert(inc.id)
            }
        }

        // 2. Fee-adjusted pairs where one leg differs by a small fee (<= $35 and <= 5%).
        let unmatchedOutflows = outflows.filter { !matchedOutflows.contains($0.id) }
        let unmatchedInflows = inflows.filter { !matchedInflows.contains($0.id) }

        for out in unmatchedOutflows {
            guard looksLikeTransferOrPayment(out, account: accountMap[out.accountID]) else { continue }
            let feeMatches = unmatchedInflows.filter { inc in
                guard inc.accountID != out.accountID,
                      abs(inc.postedAt.timeIntervalSince(out.postedAt)) <= maxWindowSeconds else { return false }
                let diff = abs(out.amount + inc.amount)
                let maxFee = min(Decimal(35), inc.amount * Decimal(string: "0.05")!)
                return diff > 0 && diff <= maxFee
            }
            for inc in feeMatches {
                let fee = abs(out.amount + inc.amount)
                let crosses = crossesMonthBoundary(out.postedAt, inc.postedAt)
                let evidence = "\(accountMap[out.accountID]?.name ?? "Account") \(out.amount.currency) ↔ \(accountMap[inc.accountID]?.name ?? "Account") \(inc.amount.currency) (fee diff \(fee.currency))"
                let key = pairKey(outflowID: out.id, secondaryOutflowID: nil, inflowID: inc.id)
                if var preserved = existingByPair[key] {
                    preserved.evidence = evidence
                    preserved.feeDifference = fee
                    preserved.crossesMonth = crosses
                    results.append(preserved)
                } else {
                    results.append(TransferCandidate(
                        id: UUID(),
                        kind: (accountMap[inc.accountID]?.kind == .creditCard) ? .cardPayment : .internalTransfer,
                        outflowID: out.id,
                        secondaryOutflowID: nil,
                        inflowID: inc.id,
                        amount: inc.amount,
                        feeDifference: fee,
                        crossesMonth: crosses,
                        requiresReview: true,
                        uncertaintyReason: .feeDifference(fee),
                        evidence: evidence,
                        status: .pendingReview,
                        previousOutflowIsTransfer: out.isTransfer,
                        previousSecondaryOutflowIsTransfer: nil,
                        previousInflowIsTransfer: inc.isTransfer,
                        decidedAt: nil,
                        createdAt: Date()
                    ))
                }
                matchedOutflows.insert(out.id)
                matchedInflows.insert(inc.id)
            }
        }

        // 2b. Split payments: two unmatched outflows from owned accounts within 5 days summing to an unmatched inflow.
        let splitInflows = inflows.filter { !matchedInflows.contains($0.id) }
        let splitOutflows = outflows.filter { !matchedOutflows.contains($0.id) }
        for inc in splitInflows {
            let inAccount = accountMap[inc.accountID]
            guard inAccount?.kind == .creditCard || inAccount?.kind == .loan || looksLikeTransferOrPayment(inc, account: inAccount) else { continue }
            let eligible = splitOutflows.filter {
                !matchedOutflows.contains($0.id)
                    && $0.accountID != inc.accountID
                    && abs(inc.postedAt.timeIntervalSince($0.postedAt)) <= maxWindowSeconds
            }
            var foundSplit = false
            for i in eligible.indices where !foundSplit {
                for j in eligible.indices where j > i && !foundSplit {
                    let first = eligible[i]
                    let second = eligible[j]
                    if first.amount + second.amount + inc.amount == 0 {
                        let crosses = crossesMonthBoundary(first.postedAt, inc.postedAt) || crossesMonthBoundary(second.postedAt, inc.postedAt)
                        let evidence = "\(accountMap[first.accountID]?.name ?? "Account") \(first.amount.currency) + \(accountMap[second.accountID]?.name ?? "Account") \(second.amount.currency) ↔ \(inAccount?.name ?? "Account") \(inc.amount.currency)"
                        let key = pairKey(outflowID: first.id, secondaryOutflowID: second.id, inflowID: inc.id)
                        let kind: TransferCandidateKind = inAccount?.kind == .creditCard ? .cardPayment : (inAccount?.kind == .loan ? .loanPayment : .internalTransfer)
                        if var preserved = existingByPair[key] {
                            preserved.evidence = evidence
                            preserved.crossesMonth = crosses
                            results.append(preserved)
                        } else {
                            results.append(TransferCandidate(
                                id: UUID(),
                                kind: kind,
                                outflowID: first.id,
                                secondaryOutflowID: second.id,
                                inflowID: inc.id,
                                amount: inc.amount,
                                feeDifference: nil,
                                crossesMonth: crosses,
                                requiresReview: true,
                                uncertaintyReason: .splitPayment,
                                evidence: evidence,
                                status: .pendingReview,
                                previousOutflowIsTransfer: first.isTransfer,
                                previousSecondaryOutflowIsTransfer: second.isTransfer,
                                previousInflowIsTransfer: inc.isTransfer,
                                decidedAt: nil,
                                createdAt: Date()
                            ))
                        }
                        matchedOutflows.insert(first.id)
                        matchedOutflows.insert(second.id)
                        matchedInflows.insert(inc.id)
                        foundSplit = true
                    }
                }
            }
        }

        // 3. One-sided / missing-leg transfers or card payments.
        for tx in transactions where !matchedOutflows.contains(tx.id) && !matchedInflows.contains(tx.id) {
            let account = accountMap[tx.accountID]
            guard tx.isTransfer || looksLikeTransferOrPayment(tx, account: account) else { continue }
            let isOutflow = tx.amount < 0
            let outID = isOutflow ? tx.id : nil
            let inID = isOutflow ? nil : tx.id
            let key = pairKey(outflowID: outID, secondaryOutflowID: nil, inflowID: inID)
            let evidence = "\(account?.name ?? "Account"): \(tx.merchant) \(tx.amount.currency) on \(shortDate(tx.postedAt)) has no matching leg on another owned account."
            if var preserved = existingByPair[key] {
                preserved.evidence = evidence
                results.append(preserved)
            } else {
                results.append(TransferCandidate(
                    id: UUID(),
                    kind: .missingLeg,
                    outflowID: outID,
                    secondaryOutflowID: nil,
                    inflowID: inID,
                    amount: tx.amount.magnitude,
                    feeDifference: nil,
                    crossesMonth: false,
                    requiresReview: true,
                    uncertaintyReason: .missingCounterpart,
                    evidence: evidence,
                    status: .pendingReview,
                    previousOutflowIsTransfer: isOutflow ? tx.isTransfer : nil,
                    previousSecondaryOutflowIsTransfer: nil,
                    previousInflowIsTransfer: isOutflow ? nil : tx.isTransfer,
                    decidedAt: nil,
                    createdAt: Date()
                ))
            }
        }

        // Preserve any orphaned historical decisions whose transactions still exist.
        let activeKeys = Set(results.map { pairKey(outflowID: $0.outflowID, secondaryOutflowID: $0.secondaryOutflowID, inflowID: $0.inflowID) })
        for (key, candidate) in existingByPair where !activeKeys.contains(key) && candidate.status != .pendingReview {
            let outOk = candidate.outflowID.map { txMap[$0] != nil } ?? true
            let secOk = candidate.secondaryOutflowID.map { txMap[$0] != nil } ?? true
            let inOk = candidate.inflowID.map { txMap[$0] != nil } ?? true
            if outOk && secOk && inOk { results.append(candidate) }
        }

        // A leg belongs to one approved transfer. Competing pairs return if that approval is undone.
        let settled = Set(results.filter { $0.status == .approved }.flatMap(\.legIDs))
        return results
            .filter { $0.status != .pendingReview || settled.isDisjoint(with: $0.legIDs) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Open pairs clear enough to approve together. Equal amounts alone are not enough, since a
    /// purchase and an unrelated deposit can match. Both sides must also read like a transfer or
    /// payment, with one possible match, in the same month, and no category that says otherwise.
    static func obviousMatches(
        in candidates: [TransferCandidate], accounts: [Account], transactions: [Transaction]
    ) -> [TransferCandidate] {
        let accountMap = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let txMap = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        let roles = FinancialCalculationPolicy.defaultCategoryRoles

        func readsLikeTransfer(_ tx: Transaction) -> Bool {
            let merchant = tx.merchant.lowercased()
            // Person-to-person apps move money to and from other people too.
            guard !merchant.contains("zelle"), !merchant.contains("venmo"),
                  looksLikeTransferOrPayment(tx, account: accountMap[tx.accountID]) else { return false }
            guard !tx.needsReview, let category = tx.category else { return true }
            return roles[TransactionClassifier.normalizedKey(category)] == .transfer
        }

        return candidates.filter { candidate in
            guard candidate.isOpen, candidate.kind != .missingLeg, candidate.uncertaintyReason == nil,
                  candidate.secondaryOutflowID == nil, !candidate.crossesMonth,
                  let out = candidate.outflowID.flatMap({ txMap[$0] }), let into = candidate.inflowID.flatMap({ txMap[$0] }),
                  out.amount + into.amount == 0, let source = accountMap[out.accountID],
                  ![.creditCard, .loan].contains(source.kind) else { return false }
            return readsLikeTransfer(out) && readsLikeTransfer(into)
        }
    }

    static func summarizeUnresolved(candidates: [TransferCandidate], transactions: [Transaction]) -> TransferDetectionReport {
        let txMap = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        let pending = candidates.filter(\.isOpen)
        var seenOut: Set<UUID> = []
        var seenIn: Set<UUID> = []
        var outImpact: Decimal = 0
        var inImpact: Decimal = 0
        for item in pending {
            for oid in [item.outflowID, item.secondaryOutflowID].compactMap({ $0 }) {
                if seenOut.insert(oid).inserted, let tx = txMap[oid], !tx.isTransfer {
                    outImpact += tx.amount.magnitude
                }
            }
            if let iid = item.inflowID, seenIn.insert(iid).inserted, let tx = txMap[iid], !tx.isTransfer {
                inImpact += tx.amount.magnitude
            }
        }
        return TransferDetectionReport(
            candidates: candidates,
            unresolvedOutflowImpact: outImpact,
            unresolvedInflowImpact: inImpact,
            pendingReviewCount: pending.count
        )
    }

    private static func pairKey(outflowID: UUID?, secondaryOutflowID: UUID?, inflowID: UUID?) -> String {
        "\(outflowID?.uuidString ?? "none")+\(secondaryOutflowID?.uuidString ?? "none")->\(inflowID?.uuidString ?? "none")"
    }

    private static func crossesMonthBoundary(_ first: Date, _ second: Date) -> Bool {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let c1 = utc.dateComponents([.year, .month], from: first)
        let c2 = utc.dateComponents([.year, .month], from: second)
        return c1.year != c2.year || c1.month != c2.month
    }

    private static func shortDate(_ date: Date) -> String {
        // Ledger days are midnight UTC. Local formatting would show the day before west of Greenwich.
        var style = Date.FormatStyle.dateTime.year().month(.abbreviated).day().locale(Locale(identifier: "en_US_POSIX"))
        style.timeZone = .gmt
        return date.formatted(style)
    }

    private static func looksLikeTransferOrPayment(_ tx: Transaction, account: Account?) -> Bool {
        let lower = tx.merchant.lowercased()
        let keywords = ["transfer", "xfer", "card payment", "payment thank you", "autopay", "online payment", "credit crd", "ach transfer", "zelle", "venmo"]
        if keywords.contains(where: { lower.contains($0) }) { return true }
        if account?.kind == .creditCard && tx.amount > 0 && (lower.contains("payment") || lower.contains("thank you")) {
            return true
        }
        return false
    }
}

// MARK: - Import Staging & Provenance

enum ImportConflictReason: String, Codable, Sendable {
    case sameSourceDifferentContent
    case possibleOverlap

    var label: String {
        switch self {
        case .sameSourceDifferentContent: "Matching source ID has different date, merchant, or amount"
        case .possibleOverlap: "Matches an existing transaction on the same day, amount, and merchant"
        }
    }
}

enum ImportConflictResolution: String, Codable, CaseIterable, Sendable {
    case skip
    case replaceExisting
    case importAsNew

    var label: String {
        switch self {
        case .skip: "Skip (keep existing)"
        case .replaceExisting: "Replace existing"
        case .importAsNew: "Import as separate"
        }
    }
}

struct StagedImportConflict: Identifiable, Equatable, Sendable {
    var id: UUID { incoming.id }
    var incoming: Transaction
    var existing: Transaction
    var reason: ImportConflictReason
    var resolution: ImportConflictResolution = .skip
}

struct StagedTransactionImport: Identifiable, Equatable, Sendable {
    var id = UUID()
    var account: Account
    var isNewAccount: Bool
    var sourceType: String
    var sourceName: String
    var fileFingerprint: String
    var parsedCount: Int
    var newTransactions: [Transaction]
    var duplicateTransactions: [Transaction]
    var conflicts: [StagedImportConflict]
    var dateRange: ClosedRange<Date>?
    var signInterpretation: String
    var balanceEffect: String

    var newCount: Int {
        newTransactions.count + conflicts.filter { $0.resolution == .importAsNew }.count
    }

    var replacedCount: Int {
        conflicts.filter { $0.resolution == .replaceExisting }.count
    }

    var duplicateCount: Int {
        duplicateTransactions.count
    }

    var conflictCount: Int {
        conflicts.count
    }

    var skippedCount: Int {
        duplicateTransactions.count + conflicts.filter { $0.resolution == .skip }.count
    }

    var netMovement: Decimal {
        let inserted = newTransactions.reduce(Decimal.zero) { $0 + $1.amount }
        let extra = conflicts.filter { $0.resolution == .importAsNew }.reduce(Decimal.zero) { $0 + $1.incoming.amount }
        let replacedDelta = conflicts.filter { $0.resolution == .replaceExisting }.reduce(Decimal.zero) { $0 + ($1.incoming.amount - $1.existing.amount) }
        return inserted + extra + replacedDelta
    }
}

struct ImportBatchRecord: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var accountID: UUID
    var sourceType: String
    var sourceName: String
    var fileFingerprint: String
    var status: String
    var parsedCount: Int
    var newCount: Int
    var duplicateCount: Int
    var conflictCount: Int
    var skippedCount: Int
    var dateStart: Date?
    var dateEnd: Date?
    var signSummary: String
    var balanceEffect: String
    var createdAt: Date
    var rolledBackAt: Date?
}

enum ImportStagingEngine {
    static func fileFingerprint(for url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func stage(
        account: Account,
        isNewAccount: Bool,
        parsed: [Transaction],
        existing: [Transaction],
        sourceType: String,
        sourceName: String,
        fileFingerprint: String,
        signInterpretation: String
    ) -> StagedTransactionImport {
        let accountExisting = existing.filter { $0.accountID == account.id }
        var existingBySourceID: [String: Transaction] = [:]
        for tx in accountExisting {
            if let sid = tx.sourceID { existingBySourceID[sid] = tx }
        }

        var matchedExistingIDs: Set<UUID> = []
        var newRows: [Transaction] = []
        var duplicateRows: [Transaction] = []
        var conflicts: [StagedImportConflict] = []
        var unmatchedIncoming: [Transaction] = []

        // Pass 1: Exact sourceID matches (authoritative replay/duplicate check).
        for tx in parsed {
            if let sid = tx.sourceID, let existingTx = existingBySourceID[sid] {
                matchedExistingIDs.insert(existingTx.id)
                if sameContent(tx, existingTx) {
                    duplicateRows.append(tx)
                } else {
                    conflicts.append(StagedImportConflict(
                        incoming: tx,
                        existing: existingTx,
                        reason: .sameSourceDifferentContent,
                        resolution: .skip
                    ))
                }
            } else {
                unmatchedIncoming.append(tx)
            }
        }

        // Pass 2: Content-overlap check against remaining unmatched existing rows
        // (preserves distinct identical purchases while catching overlapping re-exports).
        var availablePool: [String: [Transaction]] = [:]
        for tx in accountExisting where !matchedExistingIDs.contains(tx.id) {
            availablePool[contentKey(tx), default: []].append(tx)
        }

        for tx in unmatchedIncoming {
            let key = contentKey(tx)
            if var bucket = availablePool[key], !bucket.isEmpty {
                let candidateExisting = bucket.removeFirst()
                availablePool[key] = bucket
                conflicts.append(StagedImportConflict(
                    incoming: tx,
                    existing: candidateExisting,
                    reason: .possibleOverlap,
                    resolution: .skip
                ))
            } else {
                newRows.append(tx)
            }
        }

        let dates = parsed.map(\.postedAt)
        let range: ClosedRange<Date>? = if let minDate = dates.min(), let maxDate = dates.max() {
            minDate...maxDate
        } else {
            nil
        }

        let balanceEffect = "Account balance stays at \(account.balance.currency) (imports add posted transactions only)."

        return StagedTransactionImport(
            account: account,
            isNewAccount: isNewAccount,
            sourceType: sourceType,
            sourceName: sourceName,
            fileFingerprint: fileFingerprint,
            parsedCount: parsed.count,
            newTransactions: newRows,
            duplicateTransactions: duplicateRows,
            conflicts: conflicts,
            dateRange: range,
            signInterpretation: signInterpretation,
            balanceEffect: balanceEffect
        )
    }

    private static func sameContent(_ lhs: Transaction, _ rhs: Transaction) -> Bool {
        abs(lhs.postedAt.timeIntervalSince(rhs.postedAt)) < 1
            && lhs.amount == rhs.amount
            && normalizeMerchant(lhs.merchant) == normalizeMerchant(rhs.merchant)
    }

    private static func contentKey(_ tx: Transaction) -> String {
        let day = Int(PendingTransaction.ledgerDay(tx.postedAt, calendar: utcCalendar).timeIntervalSince1970)
        return "\(day)|\(tx.amount)|\(normalizeMerchant(tx.merchant))"
    }

    private static func normalizeMerchant(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()
}
