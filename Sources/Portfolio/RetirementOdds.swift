import Foundation

extension AffordRequest {
    /// Spending after the chosen month instead of one cost. Yearly amounts are in today’s money.
    struct Retirement: Codable, Equatable, Hashable, Sendable {
        /// The last month the money has to pay for.
        var planThrough: LedgerYearMonth?
        var spending: Decimal?
        var income: Decimal = 0
    }

    /// The first withdrawal is due next month or already due, so nothing more is added.
    func isRetired(today: LedgerYearMonth) -> Bool { retirement != nil && date.map { today.months(to: $0) <= 1 } ?? false }

    func retirementProblems(_ plan: Retirement, today: LedgerYearMonth) -> [String] {
        var found: [String] = []
        if let spending = plan.spending, !spending.isNaN { if spending <= 0 || spending > 1_000_000_000_000 { found.append("Yearly spending must be more than zero and no more than a trillion.") } } else { found.append("Enter yearly spending in retirement.") }
        if plan.income.isNaN || plan.income < 0 || plan.income > 1_000_000_000_000 { found.append("Other yearly income must be zero or more.") }
        if date == nil { found.append("Choose a retirement month.") }
        if let last = plan.planThrough {
            if last <= max(today, date ?? today) { found.append("The plan must continue after the retirement month and after today.") }
            else if today.months(to: last) > FinancialGoal.maxMonths { found.append("Choose a last month within 80 years.") }
        } else { found.append("Choose the last month the money must cover.") }
        return found
    }
}

extension Affordability {
    /// What only a retirement has. Money is in today’s terms.
    struct Retirement: Equatable, Sendable {
        /// The balance on the way into retirement, one value for each of `GrowthRun.percentiles`.
        var atStart: [Double]
        /// The first month that can’t be paid in full, counted from now. Nil when the whole plan is paid.
        var runsOut: [Int?]
        /// Yearly spending, other income included, that lasts in each share of trials.
        var spending: [Spending]
    }

    struct Spending: Equatable, Sendable, Identifiable {
        var id: Int { percent }
        var percent: Int
        var yearly: Double
    }

    struct RetirementPlan: Sendable {
        var start, idle, monthly, raise, fee: Double
        /// The step whose start brings the first withdrawal. Money is added in every step before it.
        var first: Int
        var months: Int
        var waits: [Int]
        /// Monthly, in today’s money. The withdrawal is what other income leaves to pay.
        var withdrawal, income: Double
    }

    /// Withdrawals come from every investment in proportion to its size, so they shrink all of them alike.
    /// The balance is then the balance with no withdrawals, times one minus the sum of each withdrawal over that balance.
    /// The money lasts when that sum stays at or below one, which lets the monthly amount and the spending be solved for in every trial.
    static func simulate(holdings: GrowthReturns, options: [GrowthReturns], retirement plan: RetirementPlan, today: LedgerYearMonth, trials: Int, seed: Int) throws -> (results: [Result], without: Int) {
        let groups = GrowthRequest.histories, size = trials / groups
        let marks = Array(Set(GrowthRun.checkpoints(plan.months)).union([plan.first - 1])).sorted(), atStart = marks.firstIndex(of: plan.first - 1)!
        let streams = [holdings] + options, none = plan.months + 1
        // Groups share nothing and each has its own random numbers, so running them side by side can’t change a result.
        var parts = [RetirementGroup?](repeating: nil, count: groups)
        withUnsafeCurrentTask { task in
            nonisolated(unsafe) let task = task
            parts.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let buffer = buffer
                DispatchQueue.concurrentPerform(iterations: groups) { group in
                    buffer[group] = RetirementGroup(streams, plan: plan, marks: marks, shifts: shifts(streams, seed: seed, group: group), trials: group * size..<(group + 1) * size, seed: seed) { task?.isCancelled ?? false }
                }
            }
        }
        try Task.checkCancellation()
        let done = parts.compactMap { $0 }
        let balances = options.indices.map { index in marks.indices.map { mark in done.flatMap { $0.balances[index][mark] } } }, putIn = marks.indices.map { mark in done.flatMap { $0.putIn[mark] } }
        let runsOut = options.indices.map { index in done.flatMap { $0.runsOut[index] } }, spending = options.indices.map { index in done.flatMap { $0.spending[index] } }
        let waited = plan.waits.indices.map { place in done.flatMap { $0.waited[place] } }, waitedEnd = plan.waits.indices.map { place in done.flatMap { $0.waitedEnd[place] } }
        let needed = done.flatMap(\.needed).sorted(), without = done.reduce(0) { $0 + $1.without }

        func odds(_ succeeds: (Int) -> Bool) -> (count: Int, low: Double, high: Double) {
            let hits = (0..<groups).map { group in (group * size..<(group + 1) * size).count(where: succeeds) }
            let shares = hits.map { Double($0) / Double(size) }.sorted()
            return (hits.reduce(0, +), GoalProjection.percentile(shares, 0.1), GoalProjection.percentile(shares, 0.9))
        }
        let monthly = plan.first > 1 ? shares.map { Need(percent: $0, monthly: needed[(trials * $0 + 99) / 100 - 1]) } : []
        let waits = try plan.waits.indices.map { place in
            try Task.checkCancellation()
            let found = odds { waited[place][$0] }
            return Wait(years: plan.waits[place], month: today.addingMonths(plan.first + plan.waits[place] * 12), successes: found.count, low: found.low, high: found.high, middle: GoalProjection.percentile(waitedEnd[place].sorted(), 0.5))
        }
        let results = try options.indices.map { index in
            try Task.checkCancellation()
            let points = marks.indices.map { mark in
                let sorted = balances[index][mark].sorted()
                return GrowthRun.Point(step: marks[mark], bands: GrowthRun.percentiles.map { GoalProjection.percentile(sorted, $0) }, putIn: GoalProjection.percentile(putIn[mark].sorted(), 0.5))
            }
            let found = odds { runsOut[index][$0] == none }, ends = runsOut[index].sorted(), most = spending[index].sorted(by: >)
            let own = Retirement(atStart: points[atStart].bands, runsOut: GrowthRun.percentiles.map { share in let step = ends[Int(share * Double(trials - 1))]; return step == none ? nil : step },
                                 spending: shares.map { Spending(percent: $0, yearly: most[(trials * $0 + 99) / 100 - 1]) })
            return Result(trials: trials, successes: found.count, low: found.low, high: found.high, losses: 0, points: points, needed: index == 0 ? monthly : [], waits: index == 0 ? waits : [], retirement: own)
        }
        return (results, without)
    }
}

/// One group of trials, each stored in order.
private struct RetirementGroup: Sendable {
    /// By option, then by month kept.
    var balances: [[[Double]]]
    var putIn: [[Double]]
    var runsOut: [[Int]]
    var spending: [[Double]]
    var needed: [Double] = []
    var without = 0
    var waited: [[Bool]]
    var waitedEnd: [[Double]]

    /// Nil when stopped. The loops use plain buffers, because a long plan visits tens of millions of months.
    init?(_ streams: [GrowthReturns], plan: Affordability.RetirementPlan, marks: [Int], shifts: [Double], trials: Range<Int>, seed: Int, isStopped: () -> Bool) {
        let first = plan.first, months = plan.months, width = months + 1, options = streams.count - 1, count = streams[0].market.count, ownCount = streams[0].own.count, block = GrowthRun.blockLength
        let fee = pow(1 - plan.fee, 1.0 / 12), limit = 1 + 1e-9, withdrawal = plan.withdrawal, monthly = plan.monthly
        balances = [[[Double]]](repeating: [[Double]](repeating: [], count: marks.count), count: options); putIn = [[Double]](repeating: [], count: marks.count)
        runsOut = [[Int]](repeating: [], count: options); spending = [[Double]](repeating: [], count: options)
        waited = [[Bool]](repeating: [], count: plan.waits.count); waitedEnd = [[Double]](repeating: [], count: plan.waits.count)

        // One trial’s months: prices, the holdings, money added, and for each option its growth and the money added over that growth.
        let store = UnsafeMutablePointer<Double>.allocate(capacity: width * (4 + 2 * options)), returns = UnsafeMutablePointer<Double>.allocate(capacity: (count + ownCount) * streams.count + count)
        defer { store.deallocate(); returns.deallocate() }
        let level = store, kept = store + width, added = store + 2 * width, each = store + 3 * width
        let inflation = returns + (count + ownCount) * streams.count
        for (index, stream) in streams.enumerated() {
            let place = returns + (count + ownCount) * index
            for month in 0..<count { place[month] = 1 + stream.market[month] + shifts[index] }
            for month in 0..<ownCount { place[count + month] = stream.own[month] }
        }
        for month in 0..<count { inflation[month] = 1 + streams[0].inflation[month] }

        /// What one dollar a month into the chosen option is worth after a step, when it stops before `stop`.
        func dollar(_ step: Int, _ stop: Int) -> Double { store[4 * width + step] * store[5 * width + min(step, stop - 1)] }
        /// The sum of prices over balances from `from` on: one over the monthly spending that would just last.
        func strain(_ amount: Double, from: Int) -> Double {
            var sum = 0.0, step = from
            while step <= months { sum += level[step - 1] / (kept[step - 1] + amount * dollar(step - 1, from)); step += 1 }
            return sum
        }
        for trial in trials {
            if trial % 16 == 0, isStopped() { return nil }
            var random = GoalRandom(seed: seed, trial: trial), draws: [(Int, Int)] = []
            while draws.count * block < months { let start = random.index(below: count); draws.append((start, random.index(below: ownCount))) }
            level[0] = 1; kept[0] = plan.start + plan.idle; added[0] = 0
            var balance = plan.start, unit = 1.0, step = 1
            while step <= months {
                let offset = (step - 1) % block, (start, ownStart) = draws[(step - 1) / block], month = (start + offset) % count
                if step > 1, offset == 0 { unit *= 1 + plan.raise }
                level[step] = level[step - 1] * inflation[month]
                balance *= max(0.01, returns[month] + returns[count + (ownStart + offset) % ownCount]) * fee
                kept[step] = balance + plan.idle
                added[step] = added[step - 1] + (step < first ? monthly * unit / level[step] : 0)
                step += 1
            }
            for (mark, step) in marks.enumerated() { putIn[mark].append(plan.start + plan.idle + added[step]) }

            for index in 0..<options {
                let market = returns + (count + ownCount) * (index + 1), own = market + count, grown = store + (4 + 2 * index) * width, units = grown + width
                grown[0] = 1; units[0] = 0
                var used = 0.0, mark = 0, missed = months + 1
                unit = 1; step = 0
                while step <= months {
                    if step > 0 {
                        let offset = (step - 1) % block, (start, ownStart) = draws[(step - 1) / block]
                        if step > 1, offset == 0 { unit *= 1 + plan.raise }
                        grown[step] = grown[step - 1] * max(0.01, market[(start + offset) % count] + own[(ownStart + offset) % ownCount]) * fee
                        units[step] = units[step - 1] + unit / grown[step]
                    }
                    let whole = kept[step] + monthly * grown[step] * units[step < first ? step : first - 1]
                    if marks[mark] == step { balances[index][mark].append(whole * max(0, 1 - used * withdrawal) / level[step]); mark += 1 }
                    if step < months, step + 1 >= first {
                        used += level[step] / whole
                        if used * withdrawal > limit, missed > months { missed = step + 1 }
                    }
                    step += 1
                }
                runsOut[index].append(missed)
                spending[index].append(12 * (plan.income + 1 / used))
            }
            // The amount needed, by Newton’s method. The sum falls and curves upward as money is added, so each step stays below the answer.
            var amount = 0.0
            if strain(0, from: first) * withdrawal <= limit { without += 1 }
            else if first > 1 {
                for step in first...months { each[step] = dollar(step - 1, first) }
                for _ in 0..<200 {
                    var sum = 0.0, slope = 0.0, step = first
                    while step <= months {
                        let whole = kept[step - 1] + amount * each[step], part = level[step - 1] / whole
                        sum += part; slope += part * each[step] / whole; step += 1
                    }
                    let move = (sum * withdrawal - 1) / (slope * withdrawal)
                    amount += move
                    if move < 1e-6 * max(1, amount) { break }
                }
            }
            needed.append(amount)
            for (place, years) in plan.waits.enumerated() {
                let from = first + years * 12, used = strain(monthly, from: from) * withdrawal
                waited[place].append(used <= limit)
                waitedEnd[place].append((kept[months] + monthly * dollar(months, from)) * max(0, 1 - used) / level[months])
            }
        }
    }
}
