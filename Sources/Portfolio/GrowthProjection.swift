import Foundation

/// What the user wants to know the odds of.
struct GrowthRequest: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// Growth from returns alone, after contributions are taken out.
        case growth
        /// A total balance, which contributions help to reach.
        case balance
    }

    static let maxMonths = 480
    /// Separate resamplings of history. The spread between them is the uncertainty from a short record.
    static let histories = 40

    var accountIDs: Set<UUID>?
    var kind = Kind.growth
    var amount: Decimal?
    var date: LedgerYearMonth?
    var monthly: Decimal? = 0
    /// Whether the amount and every result are in today’s money.
    var todaysMoney = false
    var chosenOdds: Decimal? = 70
    var overrides = GrowthOverrides()
    var trials = 20_000
    var seed = 1

    func problems(today: LedgerYearMonth) -> [String] {
        var found: [String] = []
        if let amount, !amount.isNaN { if amount <= 0 || amount > 1_000_000_000_000 { found.append("The amount must be more than zero and no more than a trillion.") } }
        else { found.append(kind == .growth ? "Enter an amount to grow by." : "Enter a target value.") }
        if let date {
            if date <= today { found.append("Choose a month after \(today.label()).") }
            else if today.months(to: date) > Self.maxMonths { found.append("Choose a month within 40 years.") }
        } else { found.append("Choose a month.") }
        if let monthly, !monthly.isNaN { if monthly < 0 || monthly > 1_000_000_000 { found.append("The monthly contribution must be zero or more.") } }
        else { found.append("Enter a monthly contribution, or 0 for none.") }
        if let chosenOdds, !chosenOdds.isNaN { if !(1...99).contains(chosenOdds) { found.append("The odds you want must be from 1% to 99%.") } }
        else { found.append("Enter the odds you want.") }
        if !(400...40_000).contains(trials) || trials % Self.histories != 0 { found.append("Use 400 to 40,000 trials, in steps of 40.") }
        if !(0...999_999_999).contains(seed) { found.append("Use a seed from 0 to 999,999,999.") }
        return found + overrides.problems
    }
}

/// One simulated set of futures. Modeled values, so they use Double. Ledger money stays Decimal.
struct GrowthRun: Equatable, Sendable {
    static let percentiles = [0.1, 0.25, 0.5, 0.75, 0.9]
    static let blockLength = 12

    struct Plan: Equatable, Sendable {
        var start: Double
        var monthly: Double
        var months: Int
        var kind: GrowthRequest.Kind
        var amount: Double
        var todaysMoney: Bool
    }

    struct Point: Equatable, Sendable, Identifiable {
        var id: Int { step }
        var step: Int
        /// One value for each of `percentiles`.
        var bands: [Double]
        /// The starting value plus contributions so far, with no growth.
        var putIn: Double
    }

    var trials: Int
    var successes: Int
    /// The 10th and 90th percentile of the odds across resampled histories.
    var low: Double
    var high: Double
    var points: [Point]
    /// Trials that end with less than was put in.
    var losses: Int
    /// The deepest fall from a high point, before contributions. A typical trial, and one in ten.
    var typicalFall: Double
    var badFall: Double
    var middleGrowth: Double

    var odds: Double { Double(successes) / Double(trials) }
    var lossChance: Double { Double(losses) / Double(trials) }
    var end: Point { points[points.count - 1] }

    static func checkpoints(_ months: Int) -> [Int] {
        Array(Set(stride(from: 0, through: months, by: months <= 24 ? 1 : months <= 72 ? 3 : 12)).union([months])).sorted()
    }

    static func run(_ returns: GrowthReturns, plan: Plan, trials: Int, seed: Int) throws -> GrowthRun {
        let groups = GrowthRequest.histories, size = trials / groups, count = returns.market.count, ownCount = returns.own.count
        let marks = checkpoints(plan.months)
        var balances = [[Double]](repeating: [Double](repeating: 0, count: trials), count: marks.count), putIns = balances
        var falls = [Double](repeating: 0, count: trials), growths = falls, groupOdds: [Double] = []
        var successes = 0, losses = 0
        for group in 0..<groups {
            // Each group sees an average that history could just as well have produced.
            var past = GoalRandom(seed: seed, trial: 1_000_000 + group)
            let shift = resampledMean(returns.market, &past) - MonthlyMath.mean(returns.market) + resampledMean(returns.doubt, &past)
            var reached = 0
            for member in 0..<size {
                let trial = group * size + member
                if trial % 32 == 0 { try Task.checkCancellation() }
                var random = GoalRandom(seed: seed, trial: trial)
                var balance = plan.start, putIn = plan.start, prices = 1.0, level = 1.0, peak = 1.0, fall = 0.0, start = 0, ownStart = 0, mark = 1
                balances[0][trial] = balance; putIns[0][trial] = putIn
                for step in 1...plan.months {
                    let offset = (step - 1) % blockLength
                    // The same months for every holding, in runs of a year, so shared falls stay shared.
                    if offset == 0 { start = random.index(below: count); ownStart = random.index(below: ownCount) }
                    let month = (start + offset) % count
                    let growth = max(0.01, 1 + returns.market[month] + returns.own[(ownStart + offset) % ownCount] + shift)
                    prices *= 1 + returns.inflation[month]
                    balance = balance * growth + plan.monthly
                    putIn += plan.todaysMoney ? plan.monthly / prices : plan.monthly
                    level *= growth
                    peak = max(peak, level); fall = max(fall, 1 - level / peak)
                    if marks[mark] == step { balances[mark][trial] = plan.todaysMoney ? balance / prices : balance; putIns[mark][trial] = putIn; mark += 1 }
                }
                let end = balances[marks.count - 1][trial], growth = end - putIn
                // A hundredth of a cent absorbs floating-point noise.
                if (plan.kind == .growth ? growth : end) >= plan.amount - 0.0001 { reached += 1 }
                if growth < -0.0001 { losses += 1 }
                (falls[trial], growths[trial]) = (fall, growth)
            }
            successes += reached
            groupOdds.append(Double(reached) / Double(size))
        }
        groupOdds.sort()
        var points: [Point] = []
        for (index, step) in marks.enumerated() {
            try Task.checkCancellation()
            let sorted = balances[index].sorted()
            points.append(Point(step: step, bands: percentiles.map { GoalProjection.percentile(sorted, $0) }, putIn: GoalProjection.percentile(putIns[index].sorted(), 0.5)))
        }
        falls.sort(); growths.sort()
        return GrowthRun(trials: size * groups, successes: successes, low: GoalProjection.percentile(groupOdds, 0.1), high: GoalProjection.percentile(groupOdds, 0.9), points: points, losses: losses,
                         typicalFall: GoalProjection.percentile(falls, 0.5), badFall: GoalProjection.percentile(falls, 0.9), middleGrowth: GoalProjection.percentile(growths, 0.5))
    }

    /// The average of a history the same length, drawn in the same blocks.
    static func resampledMean(_ values: [Double], _ random: inout GoalRandom) -> Double {
        var sum = 0.0, start = 0
        for index in values.indices {
            if index % blockLength == 0 { start = random.index(below: values.count) }
            sum += values[(start + index % blockLength) % values.count]
        }
        return sum / Double(values.count)
    }
}

/// A named past period replayed on today’s holdings. It shows damage and says nothing about chance.
struct GrowthStress: Equatable, Sendable, Identifiable {
    var id: String { name }
    var name: String
    var months: String
    /// The deepest fall, and the money it would take from the covered part.
    var fall: Double
    var lost: Double
    /// Change over the whole period, before and after inflation.
    var change: Double
    var realChange: Double
    var stockSource: String

    private struct Era {
        var name: String, first: LedgerYearMonth, count: Int
        /// Rounded turning points for US stocks with dividends: months in, and value against the start.
        var turns: [(month: Int, level: Double)]
    }
    private static let eras = [
        Era(name: "2008-style fall", first: LedgerYearMonth(year: 2007, month: 11)!, count: 16, turns: [(16, 0.49)]),
        Era(name: "1970s-style inflation", first: LedgerYearMonth(year: 1973, month: 1)!, count: 108, turns: [(21, 0.57), (108, 1.57)]),
        Era(name: "Lost decade, 2000s-style", first: LedgerYearMonth(year: 2000, month: 1)!, count: 120, turns: [(8, 1.04), (33, 0.575), (94, 1.20), (110, 0.59), (120, 0.91)])
    ]

    static func all(_ estimate: GrowthEstimate, publicHistory: PublicMarketHistory = .bundled) -> [GrowthStress] {
        eras.compactMap { era in
            let months = (0..<era.count).map { era.first.index + $0 }
            let bonds = months.compactMap { publicHistory.bonds[$0] }, cash = months.compactMap { publicHistory.cash[$0] }, prices = months.compactMap { publicHistory.inflation[$0] }
            guard bonds.count == era.count, cash.count == era.count, prices.count == era.count else { return nil }
            var stocks = months.compactMap { estimate.stockFile?.returns[$0] }
            let recorded = stocks.count == era.count
            if !recorded {
                stocks = []
                var before = (month: 0, level: 1.0)
                for turn in era.turns {
                    let count = turn.month - before.month
                    stocks += [Double](repeating: pow(turn.level / before.level, 1 / Double(count)) - 1, count: count)
                    before = turn
                }
            }
            var level = 1.0, peak = 1.0, fall = 0.0
            for value in estimate.replay([.stocks: stocks, .bonds: bonds, .cash: cash]) {
                level *= 1 + value
                peak = max(peak, level); fall = max(fall, 1 - level / peak)
            }
            let inflation = prices.reduce(1) { $0 * (1 + $1) }
            return GrowthStress(name: era.name, months: "\(era.first.label()) to \(era.first.addingMonths(era.count - 1).label())", fall: fall, lost: fall * estimate.covered.number, change: level - 1, realChange: level / inflation - 1,
                                stockSource: recorded ? "stock returns from your file" : "a rounded stock path set by Shepherd")
        }
    }
}

/// The current mix beside calmer, riskier and target mixes, all meeting the same simulated markets.
struct GrowthComparison: Sendable {
    /// Points of the portfolio moved between stocks and safer assets.
    static let step = 2_000

    struct Mix: Sendable, Identifiable {
        enum Role: String, Sendable, CaseIterable { case current, calmer, riskier, target }
        var id: Role { role }
        var role: Role
        /// Hundredths of a percent, totaling 10,000. Empty when there is no such mix.
        var weights: [AssetClass: Int]
        var run: GrowthRun?
        var problem: String?
        var name: String {
            switch role {
            case .current: "Current mix"
            case .calmer: "More conservative"
            case .riskier: "More aggressive"
            case .target: "Your saved target"
            }
        }
        var summary: String {
            AssetClass.allCases.compactMap { asset in weights[asset].flatMap { $0 > 0 ? "\(FinancialRounding.round(Decimal($0) / 100, scale: 1, mode: .plain))% \(asset.rawValue.lowercased())" : nil } }.joined(separator: ", ")
        }
    }

    /// The Phase 12 method: independent months around the same average and spread.
    struct SecondMethod: Equatable, Sendable {
        var odds: Double
        var disagrees: Bool
    }

    var request: GrowthRequest
    var estimate: GrowthEstimate
    var averageReturn: Double
    var volatility: Double
    var contributed: Double
    var mixes: [Mix]
    var secondMethod: SecondMethod?
    var stresses: [GrowthStress]

    var current: GrowthRun { mixes[0].run! }
    /// Among mixes that reach the chosen odds, the one with the smallest typical fall.
    var calmestThatReaches: Mix? {
        let wanted = (request.chosenOdds ?? 0).number / 100
        return mixes.filter { ($0.run?.odds ?? -1) >= wanted }.min { $0.run!.typicalFall < $1.run!.typicalFall }
    }

    static func run(_ request: GrowthRequest, estimate: GrowthEstimate) throws -> GrowthComparison {
        let problems = request.problems(today: estimate.asOf)
        guard problems.isEmpty, let amount = request.amount, let date = request.date, let monthly = request.monthly else { throw GrowthError(problems.joined(separator: " ")) }
        let months = estimate.asOf.months(to: date)
        let plan = GrowthRun.Plan(start: estimate.covered.number, monthly: monthly.number, months: months, kind: request.kind, amount: amount.number, todaysMoney: request.todaysMoney)
        let now = estimate.weights, rounded = roundedWeights(now), returns = try estimate.returns(for: now)
        var mixes = [Mix(role: .current, weights: rounded, run: try GrowthRun.run(returns, plan: plan, trials: request.trials, seed: request.seed))]
        for (role, choice) in [(Mix.Role.calmer, shifted(rounded, calmer: true)), (.riskier, shifted(rounded, calmer: false)), (.target, target(estimate.targets))] {
            var mix = Mix(role: role, weights: choice ?? [:])
            if let choice {
                do { mix.run = try GrowthRun.run(estimate.returns(for: choice.mapValues { Double($0) / 10_000 }), plan: plan, trials: request.trials, seed: request.seed) }
                catch let error as GrowthError { mix.problem = error.errorDescription }
            } else {
                mix.problem = switch role {
                case .calmer: "Nothing here can move from stocks to bonds."
                case .riskier: "Nothing here can move into stocks."
                default: "No target is saved. Set one in Portfolio, under Allocation."
                }
            }
            mixes.append(mix)
        }
        return GrowthComparison(request: request, estimate: estimate, averageReturn: returns.yearlyReturn, volatility: returns.yearlyVolatility, contributed: monthly.number * Double(months), mixes: mixes,
                                secondMethod: try second(request, estimate: estimate, returns: returns, first: mixes[0].run!, amount: amount, monthly: monthly, months: months), stresses: GrowthStress.all(estimate))
    }

    // MARK: Mixes

    /// Whole hundredths of a percent that always total 100%.
    static func roundedWeights(_ weights: [AssetClass: Double]) -> [AssetClass: Int] {
        var output = weights.mapValues { Int(($0 * 10_000).rounded(.down)) }
        let order = AssetClass.allCases.filter { weights[$0] != nil }.sorted { one, two in
            let left = weights[one]! * 10_000 - Double(output[one]!), right = weights[two]! * 10_000 - Double(output[two]!)
            return left > right
        }
        for asset in order.prefix(max(0, 10_000 - output.values.reduce(0, +))) { output[asset]! += 1 }
        return output.filter { $0.value > 0 }
    }

    /// Moves up to 20 points between stocks and bonds, and out of cash once bonds run out. Nil when nothing can move.
    static func shifted(_ weights: [AssetClass: Int], calmer: Bool) -> [AssetClass: Int]? {
        var output = weights, left = step
        for source in calmer ? [AssetClass.equity, .mixed] : [.bonds, .cash, .mixed] {
            let moved = min(left, output[source] ?? 0)
            output[source, default: 0] -= moved
            output[calmer ? .bonds : .equity, default: 0] += moved
            left -= moved
        }
        return left == step ? nil : output.filter { $0.value > 0 }
    }

    private static func target(_ targets: [AssetClass: Int]) -> [AssetClass: Int]? {
        targets.isEmpty || targets.values.reduce(0, +) != 10_000 ? nil : targets.filter { $0.value > 0 }
    }

    // MARK: Second method

    private static func second(_ request: GrowthRequest, estimate: GrowthEstimate, returns: GrowthReturns, first: GrowthRun, amount: Decimal, monthly: Decimal, months: Int) throws -> SecondMethod? {
        func places(_ value: Double) -> Decimal { FinancialRounding.round(Decimal(value), scale: 6, mode: .plain) }
        var goal = FinancialGoal(name: "Growth", currency: estimate.currency, monthlyContribution: monthly, contributionGrowth: 0)
        (goal.annualReturn, goal.volatility, goal.inflation, goal.fee) = (places(returns.yearlyReturn * 100), places(returns.yearlyVolatility * 100), places(estimate.inflationAverage * 100), 0)
        (goal.date, goal.enteredStart, goal.targetBasis) = (request.date, estimate.covered, request.todaysMoney ? .todaysMoney : .fixed)
        let month = MonthlyMath.monthlyReturn(estimate.inflationAverage)
        let added = request.todaysMoney ? (1...months).reduce(0) { $0 + monthly.number / pow(1 + month, Double($1)) } : monthly.number * Double(months)
        goal.target = request.kind == .balance ? amount : estimate.covered + places(added) + amount
        guard let today = Optional(estimate.asOf.firstDay), goal.problems(today: today).isEmpty else { return nil }
        let odds = try GoalProjection.run(GoalPlan(goal, start: estimate.covered, today: today), trials: 5_000, seed: request.seed).successRate
        return SecondMethod(odds: odds, disagrees: abs(odds - first.odds) >= 0.05)
    }
}

/// Runs the method as if standing in the past, then checks what really happened next.
struct GrowthBacktest: Equatable, Sendable {
    var years: Int
    var tests: Int
    /// Results between the 10th and 90th percentile. About 80% is the aim.
    var inside: Int
    var below: Int
    var above: Int
    var firstStart: LedgerYearMonth
    var lastStart: LedgerYearMonth
    /// Starts whose result fell below the range.
    var misses: [LedgerYearMonth]

    var insideShare: Double { Double(inside) / Double(tests) }

    /// Uses only months before each start. Starts are a year apart, so most periods overlap and aren’t independent.
    static func run(_ history: [Int: Double], years: Int, training: Int = 240, trials: Int = 800, seed: Int = 1) throws -> GrowthBacktest? {
        let months = history.keys.sorted(), length = years * 12
        var output: GrowthBacktest?
        for start in stride(from: training, through: months.count - length, by: 12) {
            guard months[start + length - 1] - months[start] == length - 1 else { continue }
            let past = months[..<start].map { history[$0]! }
            let run = try GrowthRun.run(GrowthReturns(market: past, inflation: past.map { _ in 0 }, own: [0], doubt: [0]),
                                        plan: GrowthRun.Plan(start: 100, monthly: 0, months: length, kind: .growth, amount: 1, todaysMoney: false), trials: trials, seed: seed)
            let actual = months[start..<(start + length)].reduce(100) { $0 * (1 + history[$1]!) }, month = LedgerYearMonth(index: months[start])
            var next = output ?? GrowthBacktest(years: years, tests: 0, inside: 0, below: 0, above: 0, firstStart: month, lastStart: month, misses: [])
            next.tests += 1; next.lastStart = month
            if actual < run.end.bands[0] - 1e-6 { next.below += 1; next.misses.append(month) } else if actual > run.end.bands[4] + 1e-6 { next.above += 1 } else { next.inside += 1 }
            output = next
        }
        return output
    }
}
