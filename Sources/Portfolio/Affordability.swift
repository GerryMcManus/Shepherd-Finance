import Foundation

/// Where the monthly money goes. Current holdings stay as they are.
enum NewMoney: Codable, Equatable, Hashable, Sendable {
    case sameMix, stocks, bonds, cash
    /// A holding the user already owns, by symbol.
    case holding(String)

    var name: String {
        switch self {
        case .sameMix: "Same mix as now"
        case .stocks: "US stocks"
        case .bonds: "10-year Treasuries"
        case .cash: "Cash, at Treasury bill rates"
        case .holding(let symbol): symbol
        }
    }
    /// For the middle of a sentence.
    var phrase: String {
        switch self {
        case .sameMix: "the same mix as your current investments"
        case .stocks: "broad US stocks"
        case .bonds: "10-year Treasuries"
        case .cash: "cash at Treasury bill rates"
        case .holding(let symbol): symbol
        }
    }
}

/// Something to pay for, the money going toward it each month, and where that money is invested.
struct AffordRequest: Codable, Equatable, Hashable, Sendable {
    static let maxMonths = 480

    /// Nil for every active account with holdings.
    var accountIDs: Set<UUID>?
    var name = ""
    var target: Decimal?
    /// Whether the target, and every result, is in today’s money.
    var todaysMoney = false
    var date: LedgerYearMonth?
    var monthly: Decimal?
    /// Percent added to the monthly amount once a year, and the yearly fee.
    var contributionGrowth: Decimal = 0
    var fee: Decimal = 0
    var newMoney = NewMoney.sameMix
    /// Set when the money has to pay for a retirement that starts in `date`, instead of one cost.
    var retirement: Retirement?
    var trials = 10_000
    var seed = 1

    func problems(today: LedgerYearMonth) -> [String] {
        var found: [String] = retirement.map { retirementProblems($0, today: today) } ?? costProblems(today: today)
        if let monthly, !monthly.isNaN { if monthly < 0 || monthly > 1_000_000_000 { found.append("The monthly amount must be zero or more.") } } else { found.append("Enter a monthly amount, or 0 for none.") }
        if contributionGrowth.isNaN || !(-50...50).contains(contributionGrowth) { found.append("The yearly increase must be from -50% to 50%.") }
        if fee.isNaN || !(0...10).contains(fee) { found.append("The fee must be from 0% to 10%.") }
        if !(400...20_000).contains(trials) || trials % GrowthRequest.histories != 0 { found.append("Use 400 to 20,000 trials, in steps of 40.") }
        if !(0...999_999_999).contains(seed) { found.append("Use a seed from 0 to 999,999,999.") }
        return found
    }

    private func costProblems(today: LedgerYearMonth) -> [String] {
        var found: [String] = []
        if let target, !target.isNaN { if target <= 0 || target > 1_000_000_000_000 { found.append("The cost must be more than zero and no more than a trillion.") } } else { found.append("Enter what it costs.") }
        if let date {
            if date <= today { found.append("Choose a month after \(today.label()).") } else if today.months(to: date) > Self.maxMonths { found.append("Choose a month within 40 years.") }
        } else { found.append("Choose a month.") }
        return found
    }
}

extension AffordRequest {
    init(_ goal: FinancialGoal) {
        self.init(accountIDs: goal.accountIDs, name: goal.name, target: goal.target, todaysMoney: goal.targetBasis == .todaysMoney, date: goal.date, monthly: goal.monthlyContribution,
                  contributionGrowth: goal.contributionGrowth ?? 0, fee: goal.fee ?? 0, newMoney: goal.newMoney ?? .sameMix, seed: goal.seed)
        guard goal.kind == .retirement else { return }
        (target, todaysMoney) = (nil, true)
        retirement = Retirement(planThrough: goal.planThrough, spending: goal.yearlySpending, income: goal.yearlyIncome ?? 0)
    }
}

/// How often current holdings plus monthly money reach a cost, in markets redrawn from history. Reading this changes nothing.
struct Affordability: Sendable {
    /// One place the new money could go. Every choice meets the same markets.
    struct Option: Sendable, Identifiable {
        var id: NewMoney { choice }
        var choice: NewMoney
        var result: Result?
        var problem: String?
    }

    struct Result: Equatable, Sendable {
        var trials: Int
        var successes: Int
        /// The 10th and 90th percentile of the odds across resampled histories.
        var low: Double
        var high: Double
        /// Trials that end with less than was put in.
        var losses: Int
        var points: [GrowthRun.Point]
        /// The monthly amount that would reach the cost in each share of trials.
        var needed: [Need]
        var waits: [Wait]
        /// Set when the plan is a retirement. Its points are in today’s money.
        var retirement: Retirement?

        var odds: Double { Double(successes) / Double(trials) }
        var end: GrowthRun.Point { points[points.count - 1] }
    }

    struct Need: Equatable, Sendable, Identifiable {
        var id: Int { percent }
        var percent: Int
        var monthly: Double
    }

    struct Wait: Equatable, Sendable, Identifiable {
        var id: Int { years }
        var years: Int
        var month: LedgerYearMonth
        var successes: Int
        var low: Double
        var high: Double
        var middle: Double
    }

    static let shares = [50, 70, 80, 90]
    static let waitYears = [1, 2, 3, 5]

    var request: AffordRequest
    var estimate: GrowthEstimate
    /// Recorded balances of chosen accounts that have no holdings, kept flat.
    var idle: Decimal
    var idleAccounts: [String]
    /// The chosen place first.
    var options: [Option]
    /// Trials that reach the cost with no monthly money at all.
    var withoutNewMoney: Int

    var chosen: Result { options[0].result! }

    static func run(_ request: AffordRequest, snapshot: FinancialLedgerSnapshot, now: Date, policy: FinancialCalculationPolicy, publicHistory: PublicMarketHistory = .bundled) throws -> Affordability {
        let today = LedgerDay(from: now, in: policy.calendar).yearMonth, problems = request.problems(today: today)
        guard problems.isEmpty, let date = request.date, let monthly = request.monthly else { throw GrowthError(problems.joined(separator: " ")) }
        var invested: Set<UUID>?, idle = Decimal.zero, idleNames: [String] = []
        if let ids = request.accountIDs {
            guard !ids.isEmpty else { throw GrowthError("This goal starts from a typed amount. Edit it and choose your investment accounts, so this can use what you hold now.") }
            let holding = ids.filter { id in snapshot.holdings.contains { $0.accountID == id } }
            guard !holding.isEmpty else { throw GrowthError("None of this goal’s accounts has imported positions. Edit it and choose an investment account.") }
            invested = holding
            let rest = ids.subtracting(holding)
            if !rest.isEmpty {
                let standing = try GoalStanding.read(FinancialGoal(accountIDs: rest), snapshot: snapshot, now: now, policy: policy)
                guard standing.currency == "USD" else { throw GrowthError("Prices and market history here are in US dollars, so \(standing.currency) accounts can’t be included.") }
                (idle, idleNames) = (standing.amount, snapshot.accounts.filter { rest.contains($0.id) }.map(\.name).sorted())
            }
        }
        let estimate: GrowthEstimate
        do { estimate = try GrowthEstimate.read(snapshot, accountIDs: invested, now: now, policy: policy, publicHistory: publicHistory) }
        catch let error as GrowthError where error.needsStockHistory { throw GrowthError("This needs decades of stock returns, and none are imported yet. Go to Portfolio, then Growth odds, and choose Import file.", needsStockHistory: true) }

        // Someone already retired adds nothing, so there is no place to compare.
        let chosen = request.isRetired(today: today) ? NewMoney.sameMix : request.newMoney
        var choices = [chosen]
        if !request.isRetired(today: today) { for other in [NewMoney.sameMix, .stocks, .bonds, .cash] where other != chosen { choices.append(other) } }
        var options: [Option] = [], streams: [GrowthReturns] = []
        for choice in choices {
            do { streams.append(try estimate.returns(for: choice)); options.append(Option(choice: choice)) }
            catch let error as GrowthError {
                guard choice != chosen else { throw error }
                options.append(Option(choice: choice, problem: error.errorDescription))
            }
        }
        let months = today.months(to: date), now = try estimate.returns(for: estimate.weights)
        let raise = request.contributionGrowth.number / 100, fee = request.fee.number / 100
        let found: (results: [Result], without: Int)
        if let retirement = request.retirement, let last = retirement.planThrough, let spending = retirement.spending {
            let first = max(1, months), length = today.months(to: last)
            let plan = RetirementPlan(start: estimate.covered.number, idle: idle.number, monthly: monthly.number, raise: raise, fee: fee, first: first, months: length,
                                      waits: first == 1 ? [] : waitYears.filter { first + $0 * 12 <= length }, withdrawal: max(0, spending.number - retirement.income.number) / 12, income: retirement.income.number / 12)
            found = try simulate(holdings: now, options: streams, retirement: plan, today: today, trials: request.trials, seed: request.seed)
        } else {
            let waits = waitYears.filter { months + $0 * 12 <= AffordRequest.maxMonths }
            let plan = Plan(start: estimate.covered.number, idle: idle.number, monthly: monthly.number, raise: raise, fee: fee, months: months, waits: waits, target: (request.target ?? 0).number, todaysMoney: request.todaysMoney)
            found = try simulate(holdings: now, options: streams, plan: plan, today: today, trials: request.trials, seed: request.seed)
        }
        var next = found.results.makeIterator()
        for index in options.indices where options[index].problem == nil { options[index].result = next.next() }
        return Affordability(request: request, estimate: estimate, idle: idle, idleAccounts: idleNames, options: options, withoutNewMoney: found.without)
    }

    struct Plan: Sendable {
        var start, idle, monthly, raise, fee: Double
        var months: Int
        var waits: [Int]
        var target: Double
        var todaysMoney: Bool
    }

    /// Each group of trials sees averages that history could just as well have produced. The same draws are used for every stream.
    static func shifts(_ streams: [GrowthReturns], seed: Int, group: Int) -> [Double] {
        let past = GoalRandom(seed: seed, trial: 1_000_000 + group)
        return streams.map { stream in
            var draws = past
            return GrowthRun.resampledMean(stream.market, &draws) - MonthlyMath.mean(stream.market) + GrowthRun.resampledMean(stream.doubt, &draws)
        }
    }

    /// Follows the holdings and one dollar a month in each option through the same months.
    /// The balance is the holdings plus the monthly amount times that dollar, so the amount needed can be solved for exactly in every trial.
    static func simulate(holdings: GrowthReturns, options: [GrowthReturns], plan: Plan, today: LedgerYearMonth, trials: Int, seed: Int) throws -> (results: [Result], without: Int) {
        let groups = GrowthRequest.histories, size = trials / groups, count = holdings.market.count, ownCount = holdings.own.count, block = GrowthRun.blockLength
        let shown = GrowthRun.checkpoints(plan.months), late = plan.waits.map { plan.months + $0 * 12 }, marks = shown + late, atDate = shown.count - 1
        let empty = [[Double]](repeating: [Double](repeating: 0, count: trials), count: marks.count)
        var kept = empty, prices = empty, putIn = empty, dollars = [[[Double]]](repeating: empty, count: options.count)
        let streams = [holdings] + options, fee = pow(1 - plan.fee, 1.0 / 12)
        for group in 0..<groups {
            let shifts = shifts(streams, seed: seed, group: group)
            for trial in group * size..<(group + 1) * size {
                if trial % 32 == 0 { try Task.checkCancellation() }
                var random = GoalRandom(seed: seed, trial: trial)
                var balance = plan.start, level = 1.0, added = 0.0, unit = 1.0, start = 0, ownStart = 0, mark = 0
                var built = [Double](repeating: 0, count: options.count)
                func record() {
                    let base = plan.todaysMoney ? level : 1
                    (kept[mark][trial], prices[mark][trial], putIn[mark][trial]) = ((balance + plan.idle) / base, level, plan.start + plan.idle + added)
                    for index in built.indices { dollars[index][mark][trial] = built[index] / base }
                    mark += 1
                }
                record()
                for step in 1...marks[marks.count - 1] {
                    let offset = (step - 1) % block
                    if offset == 0 { start = random.index(below: count); ownStart = random.index(below: ownCount) }
                    if step > 1, offset == 0 { unit *= 1 + plan.raise }
                    let month = (start + offset) % count, own = (ownStart + offset) % ownCount
                    func growth(_ index: Int) -> Double { max(0.01, 1 + streams[index].market[month] + streams[index].own[own] + shifts[index]) * fee }
                    level *= 1 + holdings.inflation[month]
                    balance *= growth(0)
                    for index in built.indices { built[index] = built[index] * growth(index + 1) + unit }
                    added += plan.monthly * unit / (plan.todaysMoney ? level : 1)
                    if marks[mark] == step { record() }
                    if mark == marks.count { break }
                }
            }
        }

        /// Trials that reach the cost, with the spread across histories.
        func reach(_ value: (Int) -> Double) -> (count: Int, low: Double, high: Double) {
            var total = 0, shares: [Double] = []
            for group in 0..<groups {
                let hits = (group * size..<(group + 1) * size).count { value($0) >= plan.target - 0.0001 }
                total += hits; shares.append(Double(hits) / Double(size))
            }
            shares.sort()
            return (total, GoalProjection.percentile(shares, 0.1), GoalProjection.percentile(shares, 0.9))
        }
        var results: [Result] = []
        for index in options.indices {
            try Task.checkCancellation()
            func value(_ mark: Int, _ trial: Int) -> Double { kept[mark][trial] + plan.monthly * dollars[index][mark][trial] }
            let points = shown.indices.map { mark in
                let sorted = (0..<trials).map { value(mark, $0) }.sorted()
                return GrowthRun.Point(step: shown[mark], bands: GrowthRun.percentiles.map { GoalProjection.percentile(sorted, $0) }, putIn: GoalProjection.percentile(putIn[mark].sorted(), 0.5))
            }
            let end = reach { value(atDate, $0) }
            let needs = (0..<trials).map { max(0, (plan.target - kept[atDate][$0]) / dollars[index][atDate][$0]) }.sorted()
            let waits = plan.waits.indices.map { place in
                let mark = shown.count + place, found = reach { value(mark, $0) }
                return Wait(years: plan.waits[place], month: today.addingMonths(marks[mark]), successes: found.count, low: found.low, high: found.high, middle: GoalProjection.percentile((0..<trials).map { value(mark, $0) }.sorted(), 0.5))
            }
            results.append(Result(trials: trials, successes: end.count, low: end.low, high: end.high, losses: (0..<trials).count { value(atDate, $0) < putIn[atDate][$0] - 0.0001 }, points: points,
                                  needed: shares.map { Need(percent: $0, monthly: needs[(trials * $0 + 99) / 100 - 1]) }, waits: waits))
        }
        return (results, reach { kept[atDate][$0] }.count)
    }
}
