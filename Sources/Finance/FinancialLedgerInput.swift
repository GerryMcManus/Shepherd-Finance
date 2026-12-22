import Foundation

/// Stored in `categories.parent_group`; `LedgerCategoryRecord.role` interprets it.
enum CategoryGroup: String, CaseIterable, Sendable {
    case income = "Income"
    case essential = "Essential"
    case discretionary = "Discretionary"
    case transfer = "Transfer"
    case financing = "Financing"
    case investment = "Investment"

    var label: String {
        switch self {
        case .income: "Income"
        case .essential: "Essential spending"
        case .discretionary: "Other spending"
        case .transfer: "Transfer or card payment"
        case .financing: "Loan proceeds or principal"
        case .investment: "Investment trade"
        }
    }

    /// What a category most likely counts as. A known name keeps its meaning. Otherwise money
    /// coming in is income, because filing it as spending would make it a refund.
    static func suggested(for name: String, moneyIn: Bool, roles: [String: (label: String, role: CategoryRole)]) -> CategoryGroup {
        let key = TransactionClassifier.normalizedKey(name)
        let builtIn = FinancialCalculationPolicy.defaultCategoryRoles[key]
        // For deposits, a custom category filed as spending may be an earlier mistake. Built-in
        // names such as Rent keep their meaning.
        let role = moneyIn ? builtIn ?? roles[key]?.role : roles[key]?.role ?? builtIn
        switch role {
        case .income: return .income
        case .expense where moneyIn && builtIn == nil: return .income
        case .expense(let essential): return essential ? .essential : .discretionary
        case .transfer: return .transfer
        case .financing: return .financing
        case .assetTrade: return .investment
        case .refund, nil: return moneyIn ? .income : .discretionary
        }
    }
}

struct LedgerCategoryRecord: Equatable, Codable, Sendable {
    let id: Int64?
    let name: String
    let parentGroup: String
    let monthlyBudget: Decimal?

    init(id: Int64? = nil, name: String, parentGroup: String, monthlyBudget: Decimal? = nil) {
        self.id = id
        self.name = name
        self.parentGroup = parentGroup
        self.monthlyBudget = monthlyBudget
    }

    var role: CategoryRole {
        let group = parentGroup.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch group {
        case "income", "external income":
            return .income
        case "essential", "essentials", "needs":
            return .expense(essential: true)
        case "refund", "refunds":
            return .refund(targetCategory: nil)
        case "transfer", "transfers":
            return .transfer
        case "financing", "loan", "debt":
            return .financing
        case "investment", "investments", "asset trade", "asset trades":
            return .assetTrade
        default:
            let key = TransactionClassifier.normalizedKey(name)
            let isEssential = FinancialCalculationPolicy.defaultEssentialCategories.contains(key)
            return .expense(essential: isEssential)
        }
    }
}

struct FinancialAccountFilter: Equatable, Codable, Sendable {
    var accountIDs: Set<UUID>?
    var accountKinds: Set<AccountKind>?
    var includeInactive: Bool

    init(
        accountIDs: Set<UUID>? = nil,
        accountKinds: Set<AccountKind>? = nil,
        includeInactive: Bool = false
    ) {
        self.accountIDs = accountIDs
        self.accountKinds = accountKinds
        self.includeInactive = includeInactive
    }

    static let allActive = FinancialAccountFilter(includeInactive: false)
    static let allIncludingInactive = FinancialAccountFilter(includeInactive: true)

    /// Account IDs whose cash may count toward runway under this filter, or nil when unfiltered.
    /// Filtering a view never turns invested or borrowed money into emergency cash.
    func runwayAccountIDs(in accounts: [Account], policy: FinancialCalculationPolicy) -> Set<UUID>? {
        guard accountIDs != nil || accountKinds != nil else { return nil }
        return Set(accounts.filter {
            matchesKindAndID($0) && policy.runwayEligibleAccountKinds.contains($0.kind)
        }.map(\.id))
    }

    func matchesKindAndID(_ account: Account) -> Bool {
        if let accountIDs, !accountIDs.contains(account.id) { return false }
        if let accountKinds, !accountKinds.contains(account.kind) { return false }
        return true
    }
}

struct FinancialLedgerSnapshot: Sendable {
    var accounts: [Account]
    var transactions: [Transaction]
    var pendingTransactions: [PendingTransaction]
    var balanceObservations: [BalanceObservation]
    var transferCandidates: [TransferCandidate]
    var holdings: [Holding]
    var portfolio: PortfolioData
    var categories: [LedgerCategoryRecord]
    var accountCurrencies: [UUID: String?]
    var transactionCurrencies: [UUID: String?]
    var pendingCurrencies: [UUID: String?]
    var accountSignStatuses: [UUID: BalanceSignStatus]
    var accountStatusHistories: [UUID: AccountStatusHistory]
    var transactionOverrides: [UUID: TransactionFlowKind]
    var accountCoverage: [UUID: AccountCoverageExpectation]
    var matchedPendingIDs: Set<UUID>
    /// Goals the user approved, and a number that moves whenever one of them changes.
    var goals: [FinancialGoal]
    var goalsRevision: Int64

    init(
        accounts: [Account] = [],
        transactions: [Transaction] = [],
        pendingTransactions: [PendingTransaction] = [],
        balanceObservations: [BalanceObservation] = [],
        transferCandidates: [TransferCandidate] = [],
        holdings: [Holding] = [],
        portfolio: PortfolioData = PortfolioData(),
        categories: [LedgerCategoryRecord] = [],
        accountCurrencies: [UUID: String?] = [:],
        transactionCurrencies: [UUID: String?] = [:],
        pendingCurrencies: [UUID: String?] = [:],
        accountSignStatuses: [UUID: BalanceSignStatus] = [:],
        accountStatusHistories: [UUID: AccountStatusHistory] = [:],
        transactionOverrides: [UUID: TransactionFlowKind] = [:],
        accountCoverage: [UUID: AccountCoverageExpectation] = [:],
        matchedPendingIDs: Set<UUID> = [],
        goals: [FinancialGoal] = [],
        goalsRevision: Int64 = 1
    ) {
        self.accounts = accounts
        self.transactions = transactions
        self.pendingTransactions = pendingTransactions
        self.balanceObservations = balanceObservations
        self.transferCandidates = transferCandidates
        self.holdings = holdings
        self.portfolio = portfolio
        self.categories = categories
        self.accountCurrencies = accountCurrencies
        self.transactionCurrencies = transactionCurrencies
        self.pendingCurrencies = pendingCurrencies
        self.accountSignStatuses = accountSignStatuses
        self.accountStatusHistories = accountStatusHistories
        self.transactionOverrides = transactionOverrides
        self.accountCoverage = accountCoverage
        self.matchedPendingIDs = matchedPendingIDs
        self.goals = goals
        self.goalsRevision = goalsRevision
    }

    func isAccountActive(_ account: Account, on day: LedgerDay) -> Bool {
        if let history = accountStatusHistories[account.id] {
            return history.isActive(on: day)
        }
        return account.isActive
    }

    func resolvedAccountCurrency(for accountID: UUID, policy: FinancialCalculationPolicy) -> (unit: CurrencyUnit, hasObservationMismatch: Bool) {
        if let override = accountCurrencies[accountID] {
            return (CurrencyUnit(raw: override), false)
        }
        let obsUnits = Set(
            balanceObservations
                .filter { $0.accountID == accountID }
                .map { CurrencyUnit(raw: $0.currency) }
        )
        if obsUnits.count > 1 {
            return (.unknown, true)
        }
        if let sole = obsUnits.first {
            return (sole, false)
        }
        return (CurrencyUnit(raw: policy.defaultCurrency), false)
    }

    func resolvedTransactionCurrency(for transaction: Transaction, policy: FinancialCalculationPolicy) -> CurrencyUnit {
        if let override = transactionCurrencies[transaction.id] {
            return CurrencyUnit(raw: override)
        }
        return resolvedAccountCurrency(for: transaction.accountID, policy: policy).unit
    }

    func resolvedPendingCurrency(for pending: PendingTransaction, policy: FinancialCalculationPolicy) -> CurrencyUnit {
        if let override = pendingCurrencies[pending.id] {
            return CurrencyUnit(raw: override)
        }
        return resolvedAccountCurrency(for: pending.accountID, policy: policy).unit
    }

    func confirmedTransferTransactionIDs() -> Set<UUID> {
        var ids = Set(transactions.filter(\.isTransfer).map(\.id))
        for candidate in transferCandidates where candidate.status == .approved {
            if let oid = candidate.outflowID { ids.insert(oid) }
            if let sid = candidate.secondaryOutflowID { ids.insert(sid) }
            if let iid = candidate.inflowID { ids.insert(iid) }
        }
        return ids
    }

    func dataDayBounds(policy: FinancialCalculationPolicy) -> (earliest: LedgerDay?, latest: LedgerDay?) {
        let cal = policy.calendar
        var days: [LedgerDay] = []
        days.reserveCapacity(transactions.count + pendingTransactions.count + balanceObservations.count)
        for tx in transactions {
            days.append(LedgerCalendar.ledgerDay(for: tx.postedAt, interpretation: policy.dateInterpretation, calendar: cal))
        }
        for p in pendingTransactions {
            days.append(LedgerCalendar.ledgerDay(for: p.day, interpretation: policy.dateInterpretation, calendar: cal))
        }
        for obs in balanceObservations {
            days.append(LedgerCalendar.ledgerDay(for: obs.effectiveDate, interpretation: policy.dateInterpretation, calendar: cal))
        }
        return (days.min(), days.max())
    }
}

// MARK: - Deterministic Transaction Classification

struct ClassifiedTransaction: Equatable, Sendable {
    let transaction: Transaction
    let accountKind: AccountKind?
    let currency: CurrencyUnit
    let flowKind: TransactionFlowKind
    let canonicalCategory: String?
    let isEssential: Bool
    let postedDay: LedgerDay
}

enum TransactionClassifier {
    static func normalizedKey(_ category: String) -> String {
        category
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    static func canonicalLabel(_ category: String) -> String {
        category
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func mergedCategoryRoles(
        policy: FinancialCalculationPolicy,
        records: [LedgerCategoryRecord]
    ) -> [String: (label: String, role: CategoryRole)] {
        var merged: [String: (label: String, role: CategoryRole)] = [:]
        let essentialKeys = Set(policy.essentialCategories.map(normalizedKey))
        for (rawKey, role) in policy.categoryRoles {
            let key = normalizedKey(rawKey)
            switch role {
            case .expense:
                merged[key] = (canonicalLabel(rawKey), .expense(essential: essentialKeys.contains(key)))
            default:
                merged[key] = (canonicalLabel(rawKey), role)
            }
        }
        for key in policy.essentialCategories {
            let norm = normalizedKey(key)
            if merged[norm] == nil {
                merged[norm] = (canonicalLabel(key), .expense(essential: true))
            }
        }
        for record in records {
            let key = normalizedKey(record.name)
            guard !key.isEmpty else { continue }
            let group = record.parentGroup.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let role: CategoryRole
            switch record.role {
            case .expense:
                if ["essential", "essentials", "needs"].contains(group) {
                    role = .expense(essential: true)
                } else if ["discretionary", "wants", "non-essential", "nonessential"].contains(group) {
                    role = .expense(essential: false)
                } else {
                    role = .expense(essential: essentialKeys.contains(key))
                }
            default:
                role = record.role
            }
            merged[key] = (canonicalLabel(record.name), role)
        }
        return merged
    }

    /// Posted rows in one period and account filter, newest first, as every surface classifies them.
    static func classified(
        snapshot: FinancialLedgerSnapshot,
        scope: LedgerDateScope,
        filter: FinancialAccountFilter,
        policy: FinancialCalculationPolicy
    ) -> [ClassifiedTransaction] {
        let calendar = policy.calendar
        let accountMap = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0) })
        let confirmed = snapshot.confirmedTransferTransactionIDs()
        let roles = mergedCategoryRoles(policy: policy, records: snapshot.categories)
        let accountIDs = Set(snapshot.accounts.filter { filter.matchesKindAndID($0) }.map(\.id))
        return snapshot.transactions
            .filter {
                accountIDs.contains($0.accountID)
                    && LedgerCalendar.contains(date: $0.postedAt, in: scope, interpretation: policy.dateInterpretation, calendar: calendar)
            }
            .sorted {
                if $0.postedAt != $1.postedAt { return $0.postedAt > $1.postedAt }
                return $0.merchant < $1.merchant
            }
            .map {
                classify($0, snapshot: snapshot, accountMap: accountMap, confirmedTransferIDs: confirmed,
                         mergedRoles: roles, policy: policy)
            }
    }

    static func classify(
        _ transaction: Transaction,
        snapshot: FinancialLedgerSnapshot,
        accountMap: [UUID: Account],
        confirmedTransferIDs: Set<UUID>,
        mergedRoles: [String: (label: String, role: CategoryRole)],
        policy: FinancialCalculationPolicy
    ) -> ClassifiedTransaction {
        let cal = policy.calendar
        let postedDay = LedgerCalendar.ledgerDay(
            for: transaction.postedAt,
            interpretation: policy.dateInterpretation,
            calendar: cal
        )
        let currency = snapshot.resolvedTransactionCurrency(for: transaction, policy: policy)
        let accountKind = accountMap[transaction.accountID]?.kind
        let essentialKeys = Set(policy.essentialCategories.map(normalizedKey))

        let rawCategory = transaction.category.map(canonicalLabel)
        let cleanedCategory = (rawCategory?.isEmpty == false) ? rawCategory : nil
        let categoryKey = cleanedCategory.map(normalizedKey)

        // 1. Confirmed transfers and card payments take precedence.
        if confirmedTransferIDs.contains(transaction.id) || snapshot.transactionOverrides[transaction.id] == .transfer {
            return ClassifiedTransaction(
                transaction: transaction,
                accountKind: accountKind,
                currency: currency,
                flowKind: .transfer,
                canonicalCategory: cleanedCategory ?? "Transfer",
                isEssential: false,
                postedDay: postedDay
            )
        }

        // 2. Explicit per-transaction override if supplied.
        if let override = snapshot.transactionOverrides[transaction.id] {
            let essential = categoryKey.map { essentialKeys.contains($0) } ?? false
            return ClassifiedTransaction(
                transaction: transaction,
                accountKind: accountKind,
                currency: currency,
                flowKind: override,
                canonicalCategory: cleanedCategory,
                isEssential: override == .expense ? essential : false,
                postedDay: postedDay
            )
        }

        // 3. Explicit category mapping.
        if let categoryKey, let cleanedCategory {
            if let mapped = mergedRoles[categoryKey] {
                switch mapped.role {
                case .income:
                    return ClassifiedTransaction(
                        transaction: transaction,
                        accountKind: accountKind,
                        currency: currency,
                        flowKind: transaction.amount >= 0 ? .income : .expense,
                        canonicalCategory: cleanedCategory,
                        isEssential: false,
                        postedDay: postedDay
                    )
                case .expense(let isMappedEssential):
                    let essential = isMappedEssential || essentialKeys.contains(categoryKey)
                    if transaction.amount < 0 {
                        return ClassifiedTransaction(
                            transaction: transaction,
                            accountKind: accountKind,
                            currency: currency,
                            flowKind: .expense,
                            canonicalCategory: cleanedCategory,
                            isEssential: essential,
                            postedDay: postedDay
                        )
                    } else if transaction.amount > 0 {
                        // A positive posting in an expense category is an expense refund.
                        return ClassifiedTransaction(
                            transaction: transaction,
                            accountKind: accountKind,
                            currency: currency,
                            flowKind: .refund,
                            canonicalCategory: cleanedCategory,
                            isEssential: essential,
                            postedDay: postedDay
                        )
                    } else {
                        return ClassifiedTransaction(
                            transaction: transaction,
                            accountKind: accountKind,
                            currency: currency,
                            flowKind: .expense,
                            canonicalCategory: cleanedCategory,
                            isEssential: essential,
                            postedDay: postedDay
                        )
                    }
                case .refund(let targetCategory):
                    let target = targetCategory ?? cleanedCategory
                    let targetEssential = targetCategory.map { essentialKeys.contains(normalizedKey($0)) } ?? false
                    if transaction.amount >= 0 {
                        return ClassifiedTransaction(
                            transaction: transaction,
                            accountKind: accountKind,
                            currency: currency,
                            flowKind: .refund,
                            canonicalCategory: target,
                            isEssential: targetEssential,
                            postedDay: postedDay
                        )
                    } else {
                        return ClassifiedTransaction(
                            transaction: transaction,
                            accountKind: accountKind,
                            currency: currency,
                            flowKind: .expense,
                            canonicalCategory: cleanedCategory,
                            isEssential: targetEssential,
                            postedDay: postedDay
                        )
                    }
                case .transfer:
                    // An imported label is not confirmation. Keep the row visible until the
                    // user sets its category or approves a matching transfer.
                    return ClassifiedTransaction(
                        transaction: transaction,
                        accountKind: accountKind,
                        currency: currency,
                        flowKind: transaction.needsReview ? .unclassified : .transfer,
                        canonicalCategory: cleanedCategory,
                        isEssential: false,
                        postedDay: postedDay
                    )
                case .financing:
                    return ClassifiedTransaction(
                        transaction: transaction,
                        accountKind: accountKind,
                        currency: currency,
                        flowKind: .financing,
                        canonicalCategory: cleanedCategory,
                        isEssential: false,
                        postedDay: postedDay
                    )
                case .assetTrade:
                    return ClassifiedTransaction(
                        transaction: transaction,
                        accountKind: accountKind,
                        currency: currency,
                        flowKind: .assetTrade,
                        canonicalCategory: cleanedCategory,
                        isEssential: false,
                        postedDay: postedDay
                    )
                }
            }

            // Custom category name not in defaults/table: treat negative as household expense.
            // An inflow could be income or a refund, so leave it unclassified instead of guessing.
            let isEssential = essentialKeys.contains(categoryKey)
            if transaction.amount < 0 {
                return ClassifiedTransaction(
                    transaction: transaction,
                    accountKind: accountKind,
                    currency: currency,
                    flowKind: .expense,
                    canonicalCategory: cleanedCategory,
                    isEssential: isEssential,
                    postedDay: postedDay
                )
            } else if transaction.amount > 0 {
                return ClassifiedTransaction(
                    transaction: transaction,
                    accountKind: accountKind,
                    currency: currency,
                    flowKind: .unclassified,
                    canonicalCategory: cleanedCategory,
                    isEssential: false,
                    postedDay: postedDay
                )
            }
        }

        // 4. Uncategorized brokerage/retirement activity is separated as investment/asset trades.
        if accountKind == .brokerage || accountKind == .retirement {
            return ClassifiedTransaction(
                transaction: transaction,
                accountKind: accountKind,
                currency: currency,
                flowKind: .assetTrade,
                canonicalCategory: nil,
                isEssential: false,
                postedDay: postedDay
            )
        }

        // 5. Unclassified ordinary account row.
        return ClassifiedTransaction(
            transaction: transaction,
            accountKind: accountKind,
            currency: currency,
            flowKind: .unclassified,
            canonicalCategory: nil,
            isEssential: false,
            postedDay: postedDay
        )
    }
}
