import Foundation

// MARK: - Units, Currencies & Decimal Display Rounding

enum CurrencyUnit: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    case code(String)
    case unknown

    init(raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        if trimmed.isEmpty || trimmed == "UNKNOWN" {
            self = .unknown
        } else {
            self = .code(trimmed)
        }
    }

    var description: String {
        switch self {
        case .code(let code): code
        case .unknown: "UNKNOWN"
        }
    }

    var isKnown: Bool {
        if case .code = self { return true }
        return false
    }

    static func < (lhs: CurrencyUnit, rhs: CurrencyUnit) -> Bool {
        lhs.description < rhs.description
    }
}

enum CurrencyResolution: Equatable, Codable, Sendable {
    case single(String)
    case mixed([String])
    case unknown
    case empty

    var singleKnownCode: String? {
        if case .single(let code) = self { return code }
        return nil
    }

    var explanation: String? {
        switch self {
        case .single, .empty:
            return nil
        case .mixed(let units):
            return "Combined value unavailable across mixed or unknown currencies (\(units.joined(separator: ", "))); no implicit exchange rate is applied."
        case .unknown:
            return "Combined value unavailable because currency is unknown."
        }
    }

    static func resolve(_ units: Set<CurrencyUnit>) -> CurrencyResolution {
        guard !units.isEmpty else { return .empty }
        let known = units.compactMap { unit -> String? in
            if case .code(let code) = unit { return code }
            return nil
        }.sorted()
        let hasUnknown = units.contains(.unknown)
        if !hasUnknown && known.count == 1 {
            return .single(known[0])
        }
        if hasUnknown && known.isEmpty {
            return .unknown
        }
        return .mixed(units.map(\.description).sorted())
    }
}

enum FinancialRounding {
    static func round(_ value: Decimal, scale: Int, mode: NSDecimalNumber.RoundingMode) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, mode)
        return output == 0 ? 0 : output
    }

    /// Currency display rounding: 2 decimal places, round half-to-even (bankers).
    /// Internal calculations always retain exact `Decimal` precision.
    static func currencyDisplay(_ value: Decimal, scale: Int = 2) -> Decimal {
        round(value, scale: scale, mode: .bankers)
    }

    /// Percentage display rounding: 2 decimal places, round half-up.
    static func percentageDisplay(_ value: Decimal, scale: Int = 2) -> Decimal {
        round(value, scale: scale, mode: .plain)
    }

    /// Runway months display rounding: 1 decimal place by default, round half-up.
    static func runwayMonthsDisplay(_ value: Decimal, scale: Int = 1) -> Decimal {
        round(value, scale: scale, mode: .plain)
    }

    static func normalizedZero(_ value: Decimal) -> Decimal {
        value == 0 ? 0 : value
    }
}

// MARK: - Signs, Coverage & Policy Decisions

enum BalanceSignStatus: Equatable, Codable, Sendable {
    case known(DebtSignConvention)
    case unknown
}

struct AccountStatusHistory: Equatable, Codable, Sendable {
    let accountID: UUID
    /// Inclusive first ledger day the account was open/active.
    let openedOn: LedgerDay?
    /// Exclusive ledger day the account closed/became inactive (active while `day < closedOn`).
    let closedOn: LedgerDay?

    func isActive(on day: LedgerDay) -> Bool {
        if let openedOn, day < openedOn { return false }
        if let closedOn, day >= closedOn { return false }
        return true
    }
}

struct AccountCoverageExpectation: Equatable, Codable, Sendable {
    let accountID: UUID
    let coveredFrom: LedgerDay?
    let coveredThrough: LedgerDay?
    let hasExplicitGap: Bool
    let note: String?

    init(
        accountID: UUID,
        coveredFrom: LedgerDay? = nil,
        coveredThrough: LedgerDay? = nil,
        hasExplicitGap: Bool = false,
        note: String? = nil
    ) {
        self.accountID = accountID
        self.coveredFrom = coveredFrom
        self.coveredThrough = coveredThrough
        self.hasExplicitGap = hasExplicitGap
        self.note = note
    }
}

enum TransactionFlowKind: String, Codable, CaseIterable, Sendable {
    case income
    case expense
    case refund
    case transfer
    case financing
    case assetTrade
    case unclassified
}

enum CategoryRole: Equatable, Codable, Sendable {
    case income
    case expense(essential: Bool)
    case refund(targetCategory: String?)
    case transfer
    case financing
    case assetTrade
}

enum UnclassifiedPolicy: String, Codable, CaseIterable, Sendable {
    /// Default per SPEC §2: count classified posted external income and household purchases,
    /// while surfacing unclassified inflows and outflows in dedicated totals and drill-downs.
    case excludeFromClassifiedTotals
    /// Optional surface policy: count uncategorized non-transfer non-investment outflows
    /// under an "Unclassified" expense bucket while keeping uncategorized inflows separate.
    case includeUncategorizedOutflowsAsExpenses
}

enum HistoricalMovementPolicy: String, Codable, CaseIterable, Sendable {
    /// Apply posted movements only inside a reconciled interval between two observations.
    /// After the latest observation, carry it forward so history ends on the recorded balance.
    case reconciledIntervalsOnly
    /// Between dated observations, apply posted movements when the interval has no known
    /// reconciliation discrepancy (or after the latest observation for non-investment accounts
    /// with an explicit unverified warning), and carry forward otherwise.
    case observationsAndDefensibleMovements
    /// Carry forward the latest dated observation without applying intervening transactions.
    case observationsCarryForwardOnly
}

struct PolicyDecision: Equatable, Codable, Sendable {
    let topic: String
    let choice: String
    let rationale: String
}

enum CalculationWarningSeverity: String, Codable, Sendable {
    case info
    case warning
    case blocking
}

struct CalculationWarning: Equatable, Codable, Sendable {
    let code: String
    let severity: CalculationWarningSeverity
    let message: String
    let accountID: UUID?

    init(code: String, severity: CalculationWarningSeverity, message: String, accountID: UUID? = nil) {
        self.code = code
        self.severity = severity
        self.message = message
        self.accountID = accountID
    }
}

enum CoverageCompleteness: String, Codable, Sendable {
    case complete
    case partial
    case missing
    case mixedCurrencies
}

struct AccountScopeStatus: Equatable, Codable, Sendable, Identifiable {
    var id: UUID { accountID }
    let accountID: UUID
    let name: String
    let kind: AccountKind
    let isActive: Bool
    let currency: CurrencyUnit
    let included: Bool
    let exclusionReason: String?
    let observationCount: Int
    let transactionCount: Int
    let pendingCount: Int
}

struct CoverageReport: Equatable, Codable, Sendable {
    let completeness: CoverageCompleteness
    let accountStatuses: [AccountScopeStatus]
    let missingAccountIDs: [UUID]
    let staleAccountIDs: [UUID]
    let unknownSignAccountIDs: [UUID]
    let excludedInactiveAccountIDs: [UUID]
    let currencyResolution: CurrencyResolution
    let warnings: [CalculationWarning]
}

struct FinancialCalculationPolicy: Equatable, Codable, Sendable {
    var timeZoneIdentifier: String
    var dateInterpretation: LedgerDateInterpretation
    var defaultCurrency: String
    var staleObservationDays: Int
    var pendingStaleDays: Int
    var allowCurrentAccountBalanceFallback: Bool
    var unclassifiedPolicy: UnclassifiedPolicy
    var historicalMovementPolicy: HistoricalMovementPolicy
    var categoryRoles: [String: CategoryRole]
    var essentialCategories: Set<String>
    var runwayEligibleAccountKinds: Set<AccountKind>
    var runwayWindowMonths: Int
    var runwayExcludedAccountIDs: Set<UUID>

    init(
        timeZoneIdentifier: String = Calendar.current.timeZone.identifier,
        dateInterpretation: LedgerDateInterpretation = .respectImportedLedgerDays,
        defaultCurrency: String = "USD",
        staleObservationDays: Int = 30,
        pendingStaleDays: Int = 14,
        allowCurrentAccountBalanceFallback: Bool = true,
        unclassifiedPolicy: UnclassifiedPolicy = .excludeFromClassifiedTotals,
        historicalMovementPolicy: HistoricalMovementPolicy = .reconciledIntervalsOnly,
        categoryRoles: [String: CategoryRole] = FinancialCalculationPolicy.defaultCategoryRoles,
        essentialCategories: Set<String> = FinancialCalculationPolicy.defaultEssentialCategories,
        runwayEligibleAccountKinds: Set<AccountKind> = [.checking, .savings],
        runwayWindowMonths: Int = 3,
        runwayExcludedAccountIDs: Set<UUID> = []
    ) {
        self.timeZoneIdentifier = timeZoneIdentifier
        self.dateInterpretation = dateInterpretation
        self.defaultCurrency = defaultCurrency
        self.staleObservationDays = staleObservationDays
        self.pendingStaleDays = pendingStaleDays
        self.allowCurrentAccountBalanceFallback = allowCurrentAccountBalanceFallback
        self.unclassifiedPolicy = unclassifiedPolicy
        self.historicalMovementPolicy = historicalMovementPolicy
        self.categoryRoles = categoryRoles
        self.essentialCategories = essentialCategories
        self.runwayEligibleAccountKinds = runwayEligibleAccountKinds
        self.runwayWindowMonths = max(1, runwayWindowMonths)
        self.runwayExcludedAccountIDs = runwayExcludedAccountIDs
    }

    var calendar: Calendar {
        LedgerCalendar.calendar(for: timeZoneIdentifier)
    }

    static let defaultEssentialCategories: Set<String> = [
        "rent", "mortgage", "housing", "groceries", "utilities",
        "healthcare", "medical", "insurance", "transport", "transit",
        "gas", "fuel", "internet", "phone", "childcare", "taxes",
        "essential", "essentials", "debt minimum"
    ]

    static let defaultCategoryRoles: [String: CategoryRole] = {
        var map: [String: CategoryRole] = [:]
        let incomeKeys = [
            "income", "external income", "salary", "payroll", "wages",
            "paycheck", "bonus", "freelance", "consulting", "interest",
            "interest income", "dividend income", "cashback", "other income",
            "direct deposit", "paychecks"
        ]
        for key in incomeKeys { map[key] = .income }

        let transferKeys = [
            "transfer", "transfers", "internal transfer", "account transfer",
            "card payment", "credit card payment", "credit card payments"
        ]
        for key in transferKeys { map[key] = .transfer }

        let financingKeys = [
            "loan proceeds", "loan principal", "principal", "mortgage principal",
            "financing", "borrowing", "debt principal"
        ]
        for key in financingKeys { map[key] = .financing }

        let tradeKeys = [
            "asset trade", "asset trades", "investment trade", "investments",
            "brokerage trade", "stock purchase", "stock sale", "security trade"
        ]
        for key in tradeKeys { map[key] = .assetTrade }

        let refundKeys = [
            "refund", "expense refund", "rebate", "reimbursement", "return"
        ]
        for key in refundKeys { map[key] = .refund(targetCategory: nil) }

        for key in defaultEssentialCategories {
            map[key] = .expense(essential: true)
        }

        let discretionaryKeys = [
            "dining", "restaurants", "coffee", "entertainment", "streaming",
            "subscriptions", "travel", "shopping", "books", "hobbies",
            "fees", "bank fee", "interest charge", "late fee", "gifts", "donations"
        ]
        for key in discretionaryKeys {
            map[key] = .expense(essential: false)
        }
        return map
    }()

    static let documentedChoices: [PolicyDecision] = [
        PolicyDecision(
            topic: "Decimal precision & rounding",
            choice: "All internal calculations use Decimal; display helpers round currency to 2dp (.bankers), percentages to 2dp (.plain), runway months to 1dp (.plain).",
            rationale: "Preserves exact ledger precision and matches reference fixtures (e.g. 63.75%) without SQLite REAL or Double drift."
        ),
        PolicyDecision(
            topic: "Currency handling",
            choice: "Separate amounts by explicit currency; omit combined values across mixed or unknown currencies without implicit FX.",
            rationale: "Prevents silent currency mixing while preserving per-currency totals."
        ),
        PolicyDecision(
            topic: "Dates & imported ledger days",
            choice: "Use inclusive local start and exclusive next-day end, resolving 00:00:00 UTC imported ledger days and 23:59:59 UTC observations by GMT calendar day.",
            rationale: "Prevents imported statement rows from shifting across days in non-UTC timezones while handling 23h/25h DST transitions and leap days accurately."
        ),
        PolicyDecision(
            topic: "Recorded vs historical balances",
            choice: "Prefer latest BalanceObservation <= asOf; allow Account.balance fallback only at current asOf with unverified warning; never project today's balance backward. After the latest observation, both views hold that balance and report later postings separately.",
            rationale: "Keeps historical net worth grounded strictly in dated observations and reconciled movement history."
        ),
        PolicyDecision(
            topic: "Unclassified transactions",
            choice: "Exclude unclassified flows from classified income/expenses by default and report them separately (opt-in policy available for uncategorized outflows). Unreviewed rows labeled as transfers and inflows with an unrecognized category are also unclassified.",
            rationale: "Avoids mistaking uncategorized transfers, loan proceeds, or repayments for ordinary income or spending."
        ),
        PolicyDecision(
            topic: "Emergency runway defaults",
            choice: "Eligible unrestricted liquid cash (.checking, .savings, active only) divided by 3-month average net essential expenses over complete prior calendar months.",
            rationale: "Excludes retirement/invested/inactive balances by default and blocks infinite or misleading results when history or essentials are missing."
        )
    ]
}
