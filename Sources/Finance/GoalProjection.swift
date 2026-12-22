import Foundation

/// Monthly inputs in plain numbers. These are modeled values, so they use Double. Ledger money stays Decimal.
struct GoalPlan: Equatable, Sendable {
    var firstMonth: LedgerYearMonth
    var months: Int
    var start: Double
    var contribution: Double
    var contributionGrowth: Double
    /// Contributions stop and withdrawals begin in this step. Nil for savings goals.
    var withdrawalStep: Int?
    /// Monthly, in today’s money, after other income.
    var withdrawal = 0.0
    var target: Double?
    var targetGrowsWithInflation = false
    var annualReturn: Double
    var volatility: Double
    var inflation: Double
    var fee: Double

    /// The whole plan is checked before any number is worked out.
    init(_ goal: FinancialGoal, start: Decimal, today: LedgerDay) throws {
        let now = today.yearMonth
        if goal.kind == .savings, let date = goal.date, date <= now { throw GoalError.dateReached }
        if goal.kind == .retirement, let last = goal.planThrough, last <= now { throw GoalError.dateReached }
        let problems = goal.problems(today: today)
        guard problems.isEmpty else { throw GoalError.invalid(problems) }
        guard let last = goal.kind == .savings ? goal.date : goal.planThrough, let date = goal.date,
              let contribution = goal.monthlyContribution,
              let annualReturn = goal.annualReturn, let volatility = goal.volatility, let inflation = goal.inflation else {
            throw GoalError.invalid(["Fill in every assumption."])
        }
        guard start >= 0 else { throw GoalError.invalid(["The starting amount can’t be less than zero."]) }
        firstMonth = now
        months = now.months(to: last)
        self.start = start.number
        self.contribution = contribution.number
        contributionGrowth = (goal.contributionGrowth ?? 0).number / 100
        self.annualReturn = annualReturn.number / 100
        self.volatility = volatility.number / 100
        self.inflation = inflation.number / 100
        fee = (goal.fee ?? 0).number / 100
        if goal.kind == .retirement {
            withdrawalStep = max(1, now.months(to: date))
            withdrawal = max(0, (goal.yearlySpending ?? 0).number - (goal.yearlyIncome ?? 0).number) / 12
        } else {
            target = goal.target?.number
            targetGrowsWithInflation = goal.targetBasis == .todaysMoney
        }
    }

    func inflationFactor(after months: Int) -> Double { pow(1 + inflation, Double(months) / 12) }
    var targetAtEnd: Double? { target.map { targetGrowsWithInflation ? $0 * inflationFactor(after: months) : $0 } }

    /// The contribution in each step, ending before the first withdrawal.
    fileprivate func contributions(_ monthly: Double) -> [Double] {
        (1...months).map { step in withdrawalStep.map { step >= $0 } ?? false ? 0 : monthly * pow(1 + contributionGrowth, Double((step - 1) / 12)) }
    }

    fileprivate var withdrawals: [Double] {
        (1...months).map { step in withdrawalStep.map { step >= $0 } ?? false ? withdrawal * inflationFactor(after: step - 1) : 0 }
    }
}

/// The result of one set of assumptions.
struct GoalProjection: Equatable, Sendable {
    static let percentiles = [10, 25, 50, 75, 90]

    struct Point: Equatable, Sendable, Identifiable {
        var id: Int { step }
        var step: Int
        var month: LedgerYearMonth
        /// The balance if every month earned the average return.
        var steady: Double
        /// One value for each of `percentiles`, in future money.
        var bands: [Double]
        var inflation: Double

        func value(_ amount: Double, real: Bool) -> Double { real ? amount / inflation : amount }
    }

    var plan: GoalPlan
    var trials: Int
    var seed: Int
    var successes: Int
    var points: [Point]
    var steadySucceeds: Bool
    /// The first month a steady return can’t pay a planned withdrawal.
    var steadyRunsOut: LedgerYearMonth?
    /// The monthly contribution that would just succeed at a steady return. Nil when no contribution could.
    var steadyContributionNeeded: Double?
    var contributed: Double
    var withdrawn: Double

    var successRate: Double { Double(successes) / Double(trials) }
    var end: Point { points[points.count - 1] }
    var atRetirement: Point? { plan.withdrawalStep.flatMap { step in points.last { $0.step == step - 1 } } }
    /// How far the success rate could move with another seed, in points, at about 95% confidence.
    var samplingMargin: Double { 1.96 * (successRate * (1 - successRate) / Double(trials)).squareRoot() * 100 }

    static func run(_ plan: GoalPlan, trials: Int, seed: Int) throws -> GoalProjection {
        let contributions = plan.contributions(plan.contribution), withdrawals = plan.withdrawals
        let marks = checkpoints(plan)
        let fee = pow(1 - plan.fee, 1.0 / 12), target = plan.targetAtEnd ?? 0
        let steadyGrowth = pow(1 + plan.annualReturn, 1.0 / 12)

        var steady = [Double](repeating: 0, count: plan.months + 1)
        steady[0] = plan.start
        var ranOut: Int?
        for step in 1...plan.months {
            let next = advance(steady[step - 1], growth: steadyGrowth * fee, contribution: contributions[step - 1], withdrawal: withdrawals[step - 1])
            steady[step] = next.balance
            if !next.paid, ranOut == nil { ranOut = step }
        }

        // Lognormal months whose yearly average is the entered return and whose yearly spread is the entered volatility.
        let spread = plan.volatility / (1 + plan.annualReturn)
        let variance = log(1 + spread * spread)
        let drift = (log(1 + plan.annualReturn) - variance / 2) / 12, sigma = (variance / 12).squareRoot()

        var samples = [[Double]](repeating: [Double](repeating: 0, count: trials), count: marks.count)
        var successes = 0
        for trial in 0..<trials {
            if trial % 64 == 0 { try Task.checkCancellation() }
            var random = GoalRandom(seed: seed, trial: trial)
            var balance = plan.start, paid = true, mark = 0
            if marks[0] == 0 { samples[0][trial] = balance; mark = 1 }
            for step in 1...plan.months {
                // Zero volatility takes the same path as the steady line, exactly.
                let growth = sigma == 0 ? steadyGrowth : exp(drift + sigma * random.normal())
                let next = advance(balance, growth: growth * fee, contribution: contributions[step - 1], withdrawal: withdrawals[step - 1])
                balance = next.balance
                if !next.paid { paid = false }
                if mark < marks.count, marks[mark] == step { samples[mark][trial] = balance; mark += 1 }
            }
            if succeeds(plan, end: balance, paid: paid, target: target) { successes += 1 }
        }
        var points: [Point] = []
        for (index, step) in marks.enumerated() {
            try Task.checkCancellation()
            let sorted = samples[index].sorted()
            points.append(Point(step: step, month: plan.firstMonth.addingMonths(step), steady: steady[step],
                                bands: percentiles.map { percentile(sorted, Double($0) / 100) }, inflation: plan.inflationFactor(after: step)))
        }
        return GoalProjection(
            plan: plan, trials: trials, seed: seed, successes: successes, points: points,
            steadySucceeds: succeeds(plan, end: steady[plan.months], paid: ranOut == nil, target: target),
            steadyRunsOut: ranOut.map { plan.firstMonth.addingMonths($0) }, steadyContributionNeeded: contributionNeeded(plan),
            contributed: contributions.reduce(0, +), withdrawn: withdrawals.reduce(0, +))
    }

    // MARK: Steps

    /// Withdrawals leave at the start of a month. Contributions arrive at the end.
    private static func advance(_ balance: Double, growth: Double, contribution: Double, withdrawal: Double) -> (balance: Double, paid: Bool) {
        let paid = balance >= withdrawal
        return ((paid ? balance - withdrawal : 0) * growth + contribution, paid)
    }

    /// The event that counts as success. A hundredth of a cent absorbs floating-point noise.
    private static func succeeds(_ plan: GoalPlan, end: Double, paid: Bool, target: Double) -> Bool {
        plan.withdrawalStep == nil ? end >= target - 0.0001 : paid
    }

    private static func contributionNeeded(_ plan: GoalPlan) -> Double? {
        let withdrawals = plan.withdrawals, unit = plan.contributions(1), target = plan.targetAtEnd ?? 0
        let growth = pow(1 + plan.annualReturn, 1.0 / 12) * pow(1 - plan.fee, 1.0 / 12)
        func works(_ monthly: Double) -> Bool {
            var balance = plan.start, paid = true
            for step in 0..<plan.months {
                let next = advance(balance, growth: growth, contribution: unit[step] * monthly, withdrawal: withdrawals[step])
                balance = next.balance
                paid = paid && next.paid
            }
            return succeeds(plan, end: balance, paid: paid, target: target)
        }
        if works(0) { return 0 }
        guard unit.contains(where: { $0 > 0 }) else { return nil }
        var low = 0.0, high = 1.0
        while !works(high) {
            low = high; high *= 2
            if high > 1e12 { return nil }
        }
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if works(middle) { high = middle } else { low = middle }
        }
        return high
    }

    /// Monthly for two years, quarterly for six, otherwise yearly. Retirement and the end are always kept.
    static func checkpoints(_ plan: GoalPlan) -> [Int] {
        let stride = plan.months <= 24 ? 1 : plan.months <= 72 ? 3 : 12
        var marks = Set(Swift.stride(from: 0, through: plan.months, by: stride))
        marks.insert(plan.months)
        if let step = plan.withdrawalStep { marks.insert(step - 1) }
        return marks.sorted()
    }

    /// Linear interpolation between the two nearest trials.
    static func percentile(_ sorted: [Double], _ share: Double) -> Double {
        let position = share * Double(sorted.count - 1), below = Int(position)
        guard below + 1 < sorted.count else { return sorted[sorted.count - 1] }
        return sorted[below] + (sorted[below + 1] - sorted[below]) * (position - Double(below))
    }
}

/// Repeatable random numbers. Each trial has its own stream, so scenarios with one seed meet the same markets.
struct GoalRandom {
    private var state: UInt64
    private var spare: Double?

    init(seed: Int, trial: Int) {
        state = Self.mix(Self.mix(UInt64(bitPattern: Int64(seed))) &+ UInt64(trial) &* 0x9E37_79B9_7F4A_7C15)
    }

    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Above zero and at most one.
    private mutating func uniform() -> Double {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (Double((z ^ (z >> 31)) >> 11) + 1) * 0x1.0p-53
    }

    /// A whole number from zero up to, but not including, `count`.
    mutating func index(below count: Int) -> Int { min(count - 1, Int((1 - uniform()) * Double(count))) }

    mutating func normal() -> Double {
        if let value = spare { spare = nil; return value }
        let radius = (-2 * log(uniform())).squareRoot(), angle = 2 * Double.pi * uniform()
        spare = radius * sin(angle)
        return radius * cos(angle)
    }
}

/// A goal’s saved plan beside other sets of assumptions, all from the same starting amount and seed.
struct GoalComparison: Equatable, Sendable {
    struct Item: Equatable, Sendable, Identifiable {
        enum Role: String, Sendable { case saved, better, worse, changed }
        var id: Role { role }
        var role: Role
        var goal: FinancialGoal
        var projection: GoalProjection
        var name: String {
            switch role {
            case .saved: "Your plan"
            case .better: "Better case"
            case .worse: "Worse case"
            case .changed: "Your change"
            }
        }
    }

    var standing: GoalStanding
    var items: [Item]
    var saved: GoalProjection { items[0].projection }
    subscript(_ role: Item.Role) -> Item? { items.first { $0.role == role } }

    static func run(_ goal: FinancialGoal, standing: GoalStanding, today: LedgerDay, changes: GoalChanges? = nil, cases: Bool = true) throws -> GoalComparison {
        var versions: [(Item.Role, FinancialGoal)] = [(.saved, goal)]
        if cases { versions += [(.better, goal.shifted(goal.better)), (.worse, goal.shifted(goal.worse))] }
        if let changes, !changes.isEmpty { versions.append((.changed, goal.applying(changes))) }
        return GoalComparison(standing: standing, items: try versions.map { role, version in
            Item(role: role, goal: version, projection: try GoalProjection.run(GoalPlan(version, start: standing.amount, today: today), trials: goal.trials, seed: goal.seed))
        })
    }

    static func definition(_ goal: FinancialGoal, _ projection: GoalProjection) -> String {
        switch goal.kind {
        case .savings:
            let target = ToolFormat.modeled(goal.target ?? 0, goal.currency)
            return goal.targetBasis == .fixed ? "A trial succeeds if the balance at the end of \(goal.dateLabel) is at least \(target)."
                : "A trial succeeds if the balance at the end of \(goal.dateLabel) buys what \(target) buys today."
        case .retirement:
            return "A trial succeeds if every planned withdrawal is paid in full from \(goal.dateLabel) through \(goal.planThrough?.label() ?? "the end")."
        }
    }

    static let leftOut = "Not modeled: taxes, account limits and penalties, Social Security rules, changing inflation, big one-time costs, and long runs of bad years beyond the volatility you entered."
}
