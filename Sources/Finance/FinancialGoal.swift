import Foundation

/// A target the user approved. Nothing they left out is filled in for them:
/// it stays nil, and `problems` reports whatever a projection can’t work out itself.
struct FinancialGoal: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case savings, retirement }
    enum Status: String, Codable, Sendable { case suggested, approved, declined }
    /// Whether a savings target grows with inflation.
    enum TargetBasis: String, Codable, CaseIterable, Sendable { case fixed, todaysMoney }

    /// Points added to the saved return and inflation, such as −2 for a worse case.
    struct Shift: Codable, Equatable, Sendable {
        var annualReturn: Decimal
        var inflation: Decimal
    }

    static let trialChoices = [1_000, 5_000, 10_000]
    static let maxMonths = 960

    var id = UUID()
    var name = ""
    var kind = Kind.savings

    var target: Decimal?
    var targetBasis = TargetBasis.fixed
    /// The month to reach a savings target, or the first month of retirement.
    var date: LedgerYearMonth?
    /// The last month a retirement has to pay for.
    var planThrough: LedgerYearMonth?
    /// Yearly amounts in retirement, in today’s money.
    var yearlySpending: Decimal?
    var yearlyIncome: Decimal?

    /// Accounts whose recorded balances are the starting amount. Empty when an amount was entered.
    var accountIDs: Set<UUID> = []
    var enteredStart: Decimal?
    var currency = "USD"

    var monthlyContribution: Decimal?
    /// Percent added to the contribution once a year.
    var contributionGrowth: Decimal?

    /// Where the monthly money is invested. Nil means the same mix as now.
    var newMoney: NewMoney?

    // Percent a year. Optional, because the main result works these out from holdings and market history.
    var annualReturn: Decimal?
    var volatility: Decimal?
    var inflation: Decimal?
    var fee: Decimal?

    // Shown and editable on the goal, and never presented as a forecast.
    var better = Shift(annualReturn: 2, inflation: -1)
    var worse = Shift(annualReturn: -2, inflation: 1)
    var trials = 5_000
    var seed = 1

    /// The amount recorded on the day the goal was approved, for measuring progress.
    var startedOn: LedgerDay?
    var startedWith: Decimal?

    var status = Status.suggested
    var revision = 1
    /// Set on a suggested edit: the goal and the version of it that this would replace.
    var replaces: UUID?
    var replacesRevision: Int?
    var source = "Goals"
    var threadID: UUID?
    var createdAt = Date()
    var decidedAt: Date?
    var editedAt: Date?

    /// Whether the user typed a return, volatility or inflation instead of leaving them to market history.
    var hasOwnAssumptions: Bool { annualReturn != nil || volatility != nil || inflation != nil }

    /// Everything that stops this goal being saved, in plain words.
    func problems(today: LedgerDay) -> [String] {
        var found: [String] = []
        func amount(_ value: Decimal?, _ name: String, positive: Bool = false) {
            guard let value else { return found.append("Enter \(name)\(positive ? "" : ", or 0 for none").") }
            if value.isNaN || value < 0 || value > 1_000_000_000_000 || (positive && value == 0) {
                found.append("\(name.prefix(1).uppercased() + name.dropFirst()) must be \(positive ? "more than zero" : "zero or more") and no more than a trillion.")
            }
        }
        func percent(_ value: Decimal?, _ name: String, _ range: ClosedRange<Decimal>) {
            guard let value else { return found.append("Enter \(name). Use 0 if you want none.") }
            if value.isNaN || !range.contains(value) { found.append("\(name.prefix(1).uppercased() + name.dropFirst()) must be from \(range.lowerBound)% to \(range.upperBound)%.") }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { found.append("Enter a name.") } else if trimmed.count > 80 { found.append("Use a name of 80 characters or fewer.") }

        let now = today.yearMonth
        switch kind {
        case .savings:
            amount(target, "the target amount", positive: true)
            if let date {
                if date <= now { found.append("Choose a target month after \(now.label()).") }
                else if now.months(to: date) > Self.maxMonths { found.append("Choose a target month within 80 years.") }
            } else { found.append("Choose a target month.") }
        case .retirement:
            amount(yearlySpending, "yearly spending in retirement", positive: true)
            amount(yearlyIncome, "other yearly income in retirement")
            if date == nil { found.append("Choose a retirement month.") }
            if let planThrough {
                if planThrough <= max(now, date ?? now) { found.append("The plan must continue after the retirement month and after today.") }
                else if now.months(to: planThrough) > Self.maxMonths { found.append("Choose a last month within 80 years.") }
            } else { found.append("Choose the last month the money must cover.") }
        }
        if accountIDs.isEmpty { amount(enteredStart, "the starting amount") }
        amount(monthlyContribution, "the monthly contribution")
        percent(contributionGrowth ?? 0, "the yearly contribution increase", -50...50)
        if hasOwnAssumptions {
            percent(annualReturn, "the average yearly return", -50...50)
            percent(volatility, "the volatility", 0...100)
            percent(inflation, "the inflation rate", -10...50)
        }
        percent(fee ?? 0, "the yearly fee", 0...10)
        for shift in [better, worse] where !(-30...30).contains(shift.annualReturn) || !(-30...30).contains(shift.inflation) {
            found.append("Better and worse cases can move return and inflation by up to 30 points.")
            break
        }
        for shift in [better, worse] {
            if let annualReturn, (-50...50).contains(annualReturn), !(-50...50).contains(annualReturn + shift.annualReturn) {
                found.append("The better or worse case moves the return outside -50% to 50%."); break
            }
            if let inflation, (-10...50).contains(inflation), !(-10...50).contains(inflation + shift.inflation) {
                found.append("The better or worse case moves inflation outside -10% to 50%."); break
            }
        }
        if !(100...20_000).contains(trials) { found.append("Use 100 to 20,000 trials.") }
        if !(0...999_999_999).contains(seed) { found.append("Use a seed from 0 to 999,999,999.") }
        return found
    }

    /// The parts that change a projection. A new name alone doesn’t.
    func isSamePlan(as other: FinancialGoal) -> Bool {
        var copy = other
        copy.id = id; copy.name = name; copy.status = status; copy.revision = revision; copy.replaces = replaces; copy.replacesRevision = replacesRevision
        copy.source = source; copy.threadID = threadID; copy.createdAt = createdAt; copy.decidedAt = decidedAt; copy.editedAt = editedAt
        copy.startedOn = startedOn; copy.startedWith = startedWith
        return self == copy
    }

    func applying(_ changes: GoalChanges) -> FinancialGoal {
        var copy = self
        if let value = changes.target { copy.target = value }
        if let value = changes.date { copy.date = value }
        if let value = changes.planThrough { copy.planThrough = value }
        if let value = changes.monthlyContribution { copy.monthlyContribution = value }
        if let value = changes.yearlySpending { copy.yearlySpending = value }
        if let value = changes.annualReturn { copy.annualReturn = value }
        if let value = changes.inflation { copy.inflation = value }
        if let value = changes.volatility { copy.volatility = value }
        if let value = changes.fee { copy.fee = value }
        return copy
    }

    func shifted(_ shift: Shift) -> FinancialGoal {
        var copy = self
        copy.annualReturn = annualReturn.map { $0 + shift.annualReturn }
        copy.inflation = inflation.map { $0 + shift.inflation }
        return copy
    }

    var dateLabel: String { date?.label() ?? "no date" }
}

/// Values tried in place of the saved ones. Nothing here is saved.
struct GoalChanges: Codable, Equatable, Hashable, Sendable {
    var target: Decimal?
    var date: LedgerYearMonth?
    var planThrough: LedgerYearMonth?
    var monthlyContribution: Decimal?
    var yearlySpending: Decimal?
    var annualReturn: Decimal?
    var inflation: Decimal?
    var volatility: Decimal?
    var fee: Decimal?

    var isEmpty: Bool { self == GoalChanges() }

    func describe(_ code: String, kind: FinancialGoal.Kind) -> [String] {
        var parts: [String] = []
        if let target { parts.append("a target of \(ToolFormat.modeled(target, code))") }
        if let monthlyContribution { parts.append("\(ToolFormat.modeled(monthlyContribution, code)) a month") }
        if let date { parts.append(kind == .retirement ? "retiring in \(date.label())" : "a target month of \(date.label())") }
        if let planThrough { parts.append("a plan lasting through \(planThrough.label())") }
        if let yearlySpending { parts.append("\(ToolFormat.modeled(yearlySpending, code)) a year of retirement spending") }
        if let annualReturn { parts.append("a \(annualReturn)% average return") }
        if let volatility { parts.append("\(volatility)% volatility") }
        if let inflation { parts.append("\(inflation)% inflation") }
        if let fee { parts.append("a \(fee)% yearly fee") }
        return parts
    }
}

extension LedgerYearMonth {
    func months(to other: LedgerYearMonth) -> Int { (other.year - year) * 12 + other.month - month }
}

enum GoalError: LocalizedError, Equatable {
    case invalid([String]), stale, gone, alreadyDecided, unavailableStart(String), dateReached

    var errorDescription: String? {
        switch self {
        case .invalid(let problems): problems.joined(separator: " ")
        case .stale: "This goal changed after the suggestion was made, so nothing was saved. Open the goal and edit it there."
        case .gone: "This goal is no longer there, so nothing was saved."
        case .alreadyDecided: "This suggestion was already decided. Nothing more was saved."
        case .unavailableStart(let reason): reason
        case .dateReached: "This goal’s month has arrived, so there is nothing left to project. Choose a later month to keep planning."
        }
    }
}

/// What a goal has today, read from recorded balances. Nothing here writes.
struct GoalStanding: Equatable, Sendable {
    var amount: Decimal
    var currency: String
    var accounts: String
    var isStale = false
    var notes: [String] = []

    static func read(_ goal: FinancialGoal, snapshot: FinancialLedgerSnapshot, now: Date, policy: FinancialCalculationPolicy = FinancialCalculationPolicy()) throws -> GoalStanding {
        guard !goal.accountIDs.isEmpty else {
            guard let amount = goal.enteredStart else { throw GoalError.unavailableStart("This goal has no starting amount.") }
            return GoalStanding(amount: amount, currency: goal.currency, accounts: "Amount you entered",
                                notes: ["The starting amount was typed in, so it changes only when you edit the goal."])
        }
        let known = snapshot.accounts.filter { goal.accountIDs.contains($0.id) }
        guard known.count == goal.accountIDs.count else { throw GoalError.unavailableStart("An account linked to this goal is no longer in your ledger. Edit the goal and choose its accounts again.") }
        guard !known.contains(where: { $0.kind == .creditCard || $0.kind == .loan }) else { throw GoalError.unavailableStart("Cards and loans can’t pay for a goal. Edit the goal and choose other accounts.") }
        let result = NetWorthCalculator.recordedNetWorth(snapshot: snapshot, asOf: now, filter: FinancialAccountFilter(accountIDs: goal.accountIDs, includeInactive: true), policy: policy)
        let missing = result.accountSnapshots.filter { $0.signedBalance == nil }.map(\.accountName)
        guard missing.isEmpty, result.accountSnapshots.count == known.count else {
            throw GoalError.unavailableStart(missing.isEmpty ? "A linked account has no usable balance." : "No usable balance is recorded for \(ToolFormat.list(missing)).")
        }
        guard let code = result.currencyResolution.singleKnownCode else { throw GoalError.unavailableStart("The linked accounts don’t share one known currency, so they can’t be added together.") }
        let amount = result.accountSnapshots.reduce(Decimal.zero) { $0 + ($1.signedBalance ?? 0) }
        guard amount >= 0 else { throw GoalError.unavailableStart("The linked accounts come to less than zero, so there is no starting amount to project.") }
        var standing = GoalStanding(amount: amount, currency: code, accounts: ToolFormat.list(known.map(\.name).sorted()))
        let old = result.accountSnapshots.filter { $0.isStale || $0.source == .accountFallback }
        standing.isStale = !old.isEmpty
        standing.notes = old.map { "\($0.accountName)’s balance is \($0.observationDate.map { "from \($0.isoString)" } ?? "undated"), so the starting amount may be out of date." }
        let shared = snapshot.goals.filter { $0.id != goal.id && $0.status == .approved && !$0.accountIDs.isDisjoint(with: goal.accountIDs) }.map(\.name).sorted()
        if !shared.isEmpty { standing.notes.append("The same accounts also count toward \(ToolFormat.list(shared)), so that money can’t pay for both.") }
        return standing
    }
}
