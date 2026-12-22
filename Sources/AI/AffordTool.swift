import Foundation

/// Reads “if I put this much a month into this, can I afford that?” Every value comes from the user’s words or a saved goal, never from the model.
enum AffordIntent: Equatable {
    case read(FinancialToolRequest)
    case clarify(String)

    private static let contributes = #"\b(invest(s|ed|ing)?|put(ting)?|sav(e|ed|ing)|contribut(e|ed|ing)|add(ed|ing)?|set(ting)? aside|buy(ing)?)\b"#
    private static let affords = #"\b(afford\w*|pay for|enough for|buy)\b"#
    private static let everyday = #"\b(rent|payments?|mortgage|loan|lease|subscription|bills?|spend|spent|spending)\b"#
    private static let whatIf = #"\bwhat (if|about)\b"#
    private static let sum = #"(?:\$\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b|\b(\d[\d,]*(?:\.\d+)?) ?(k|thousand|million|dollars|bucks)\b)"#

    private static func follows(_ scope: ConversationScope) -> Bool { scope.lastTool?.tool == .afford }

    /// Cheap enough to run on every message before anything is read.
    static func mayApply(_ question: String, scope: ConversationScope) -> Bool {
        let text = GoalIntent.plain(question)
        return GoalIntent.matches(text, contributes) || follows(scope) && GoalIntent.matches(text, whatIf)
    }

    static func parse(_ question: String, snapshot: FinancialLedgerSnapshot, scope: ConversationScope, today: LedgerDay) -> AffordIntent? {
        var text = " " + GoalIntent.plain(question) + " "
        if let found = retirement(text, snapshot: snapshot, scope: scope, today: today) { return found }
        guard scope.lastTool?.afford?.retirement == nil || !follows(scope) else { return nil }
        let goals = snapshot.goals.filter { $0.kind == .savings }, saysGoal = GoalIntent.matches(text, #"\bgoal\b"#)
        let named = goals.filter { (" " + QuestionRouter.normalize(text) + " ").contains(" " + QuestionRouter.normalize($0.name) + " ") }
        guard !GoalIntent.matches(text, #"\bretir"#), !GoalIntent.matches(text, everyday) else { return nil }
        let isFollowUp = follows(scope) && GoalIntent.matches(text, whatIf)
        // Buying a home needs the whole picture, unless the question is about a goal that was saved for it.
        if !saysGoal, named.isEmpty, !isFollowUp, ReviewPolicy.reason(for: question) != nil { return nil }

        for goal in named { text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: GoalIntent.plain(goal.name)))\\b", with: " thing ", options: .regularExpression) }
        let place = place(in: &text, snapshot: snapshot)
        let monthly = GoalIntent.take(sum + #" ?(?:/ ?mo(?:nth)?|(?:a|per|each|every) month|monthly)\b"#, from: &text)
        let isNew = monthly != nil && GoalIntent.matches(text, contributes) && (GoalIntent.matches(text, affords) || place != nil)
        guard isNew || isFollowUp else { return nil }

        var goal: FinancialGoal?, request = (isFollowUp ? scope.lastTool?.afford : nil) ?? AffordRequest()
        if named.count > 1 { return .clarify("Which goal do you mean: \(ToolFormat.list(named.map(\.name).sorted(), limit: 6))?") }
        if let found = named.first ?? (saysGoal && goals.count == 1 ? goals[0] : nil) { goal = found; request = AffordRequest(found) }
        else if saysGoal { return .clarify(goals.isEmpty ? "You haven’t saved a savings goal yet. What does it cost, and by when?" : "Which goal do you mean: \(ToolFormat.list(goals.map(\.name).sorted(), limit: 6))?") }
        else if isFollowUp { goal = scope.lastTool?.goalID.flatMap { id in goals.first { $0.id == id } } }

        if let monthly { request.monthly = value(monthly) }
        switch place {
        case .known(let choice): request.newMoney = choice
        case .unknown(let name): return .clarify(unknown(name))
        case nil: break
        }
        if GoalIntent.matches(text, #"\b(today's (money|dollars)|after inflation|in real terms)\b"#) { request.todaysMoney = true }
        if GoalIntent.matches(text, #"%|\bpercent\b"#) { return .clarify("Returns, swings and inflation come from market history here, so I don’t need a percentage. Which dollar amounts and date should I use?") }
        if let found = GoalIntent.take(#"\b(?:in|within|over)(?: the next)? (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (year|month)s?\b"#, from: &text) {
            request.date = today.yearMonth.addingMonths((Int(found[0]) ?? GoalIntent.spelled[found[0]] ?? 0) * (found[1] == "year" ? 12 : 1))
        }
        if let found = GoalIntent.take(sum, from: &text) { request.target = value(found) }
        if let month = GoalIntent.takeMonth(#"\b(?:in|by|before|until)?"#, from: &text, last: true) { request.date = month }
        if text.rangeOfCharacter(from: .decimalDigits) != nil { return .clarify("I couldn’t tell what one of those numbers means. Could you give the cost in dollars, a month and year, and the monthly amount?") }
        if isFollowUp, request == scope.lastTool?.afford { return nil }
        if request.target == nil {
            return .clarify(goals.isEmpty ? "What does it cost, in dollars, and by when do you want it?" : "What does it cost, and by when? You can also name a saved goal: \(ToolFormat.list(goals.map(\.name).sorted(), limit: 6)).")
        }
        if request.date == nil { return .clarify("By which month and year?") }
        let problems = request.problems(today: today.yearMonth)
        guard problems.isEmpty else { return .clarify(problems.joined(separator: " ") + " What should I use?") }
        return .read(FinancialToolRequest(tool: .afford, goalID: goal?.id, afford: request))
    }

    /// A saved retirement goal with a new amount or place for its money. Without a place, the goal parser reads the question.
    private static func retirement(_ question: String, snapshot: FinancialLedgerSnapshot, scope: ConversationScope, today: LedgerDay) -> AffordIntent? {
        let goals = snapshot.goals.filter { $0.kind == .retirement }, says = GoalIntent.matches(question, #"\bretir"#)
        let named = goals.filter { (" " + QuestionRouter.normalize(question) + " ").contains(" " + QuestionRouter.normalize($0.name) + " ") }
        let last = follows(scope) ? scope.lastTool?.afford.flatMap { $0.retirement == nil ? nil : $0 } : nil
        guard says || !named.isEmpty || last != nil, says || !GoalIntent.matches(question, everyday), GoalIntent.matches(question, whatIf + #"|\bif i\b|\b(on track|odds|chances?|how likely)\b"#) else { return nil }
        let previous = last == nil ? nil : goals.first { $0.id == scope.lastTool?.goalID }
        guard let goal = named.count == 1 ? named[0] : previous ?? (goals.count == 1 ? goals[0] : nil) else { return nil }

        var text = question
        for name in named.map(\.name) { text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: GoalIntent.plain(name)))\\b", with: " thing ", options: .regularExpression) }
        var request = previous?.id == goal.id ? last! : AffordRequest(goal), isPlaced = false
        let before = text
        switch place(in: &text, snapshot: snapshot) {
        case .known(let choice): (request.newMoney, isPlaced) = (choice, true)
        // “In” can start a date or a phrase, so only “into” names a place here.
        case .unknown(let name) where GoalIntent.matches(before, contributes) && GoalIntent.matches(before, #"\binto\b"#): return .clarify(unknown(name))
        case .unknown, nil: text = before
        }
        guard isPlaced || previous?.id == goal.id else { return nil }
        switch GoalIntent.changes(in: text, for: goal, today: today) {
        case .failure(let problem): return isPlaced ? .clarify(problem.text) : nil
        case .success(let changes):
            guard changes.annualReturn == nil, changes.volatility == nil, changes.inflation == nil else {
                return isPlaced ? .clarify("Returns, swings and inflation come from market history here, so I don’t need a percentage. Which dollar amounts and dates should I use?") : nil
            }
            guard isPlaced || !changes.isEmpty else { return nil }
            request.apply(changes)
        }
        let problems = request.problems(today: today.yearMonth)
        guard problems.isEmpty else { return .clarify(problems.joined(separator: " ") + " What should I use?") }
        return .read(FinancialToolRequest(tool: .afford, goalID: goal.id, afford: request))
    }

    private static func unknown(_ name: String) -> String {
        "I don’t have a history to simulate for \(name). Should I use broad US stocks, 10-year Treasuries, cash, the same mix as now, or a holding you own?"
    }

    private enum Place { case known(NewMoney), unknown(String) }

    /// Finds what follows “in” or “into”. A place that can’t be simulated is named back, never swapped for another one.
    private static func place(in text: inout String, snapshot: FinancialLedgerSnapshot) -> Place? {
        let lead = #"\b(?:in|into|on|buying|buy) (?:the |a |an |some |more |just |only |broad |us |u\.s\. |american )*"#
        let known: [(String, NewMoney)] = [
            (#"(?:same (?:mix|investments|funds|holdings|things?)|(?:my )?(?:current |existing )?(?:investments|portfolio|holdings|mix)|what i (?:have|own|hold)(?: now)?)\b"#, .sameMix),
            (#"(?:s&p(?: ?500)?|stock market|total market|index funds?|stocks?|equities)\b"#, .stocks),
            (#"(?:treasury bonds?|10-year treasur(?:y|ies)|bonds?|bond funds?)\b"#, .bonds),
            (#"(?:cash|money market(?: funds?)?|treasury bills?|t-bills?|(?:high.yield )?savings(?: account)?)\b"#, .cash)
        ]
        for symbol in Set(snapshot.holdings.compactMap(\.ticker)).sorted() where GoalIntent.take(lead + NSRegularExpression.escapedPattern(for: symbol.lowercased()) + #"(?![\w.])"#, from: &text) != nil { return .known(.holding(symbol)) }
        for (pattern, choice) in known where GoalIntent.take(lead + pattern, from: &text) != nil { return .known(choice) }
        let times = #"(?!\d|one\b|two\b|three\b|four\b|five\b|six\b|seven\b|eight\b|nine\b|ten\b|jan|feb|mar(?:ch)?\b|apr|may\b|jun|jul|aug|sep|oct|nov|dec|today|real\b|time\b|order\b|total\b|addition\b|thing\b|next\b|case\b|this\b|that\b|it\b|my\b|retire)"#
        if let found = GoalIntent.take(#"\b(?:in|into) (?:the |a |an |some |more )*"# + times + #"([a-z][a-z.&-]*)"#, from: &text) { return .unknown(found[0].count <= 5 ? found[0].uppercased() : found[0]) }
        return nil
    }

    private static func value(_ found: [String]) -> Decimal { GoalIntent.amount(found[0].isEmpty ? [found[2], found[3]] : [found[0], found[1]]) }
}

extension AffordRequest {
    /// Tried values from a question. Rates are refused before this.
    mutating func apply(_ changes: GoalChanges) {
        if let value = changes.monthlyContribution { monthly = value }
        if let value = changes.date { date = value }
        if let value = changes.planThrough { retirement?.planThrough = value }
        if let value = changes.yearlySpending { retirement?.spending = value }
        if let value = changes.fee { fee = value }
    }
}

extension Affordability.Result {
    var oddsPercent: Decimal { GrowthRun.percent(successes, of: trials) }
    var lossPercent: Decimal { GrowthRun.percent(losses, of: trials) }
    var lowPercent: Decimal { GrowthRun.range(successes, of: trials, low: low, high: high).low }
    var highPercent: Decimal { GrowthRun.range(successes, of: trials, low: low, high: high).high }
}

extension Affordability {
    /// One row for each way it could turn out.
    static let outcomes = ["Poor markets", "Below average", "Middle", "Above average", "Strong markets"]
    static let outcomeNotes = ["1 in 10 trials is worse", "1 in 4 is worse", "Half are worse", "1 in 4 is better", "1 in 10 is better"]

    func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), estimate.currency) }
    var target: Double { (request.target ?? 0).number }
    var basis: String { request.todaysMoney ? " in today’s money" : "" }
    private var cost: String { ToolFormat.modeled(request.target ?? 0, estimate.currency) + basis }
    var isRetired: Bool { request.isRetired(today: estimate.asOf) }
    var event: String {
        if let retirement = request.retirement { return "pay every planned withdrawal from \(request.date?.label() ?? "") through \(retirement.planThrough?.label() ?? "")" }
        return "have at least \(cost) by the end of \(request.date?.label() ?? "")"
    }
    var coverage: String { "Based on \(estimate.range), covering \(GrowthRun.percent(1 - estimate.missingShare))% of your holdings." }
    var plan: String {
        let have = "\(money(estimate.covered.number)) in holdings\(idle > 0 ? " and \(money(idle.number)) in cash accounts" : "")"
        let adding = ", plus \(ToolFormat.modeled(request.monthly ?? 0, estimate.currency)) a month in \(request.newMoney.phrase)"
        guard let retirement = request.retirement else { return have + adding + "." }
        let income = retirement.income > 0 ? ", with \(ToolFormat.modeled(retirement.income, estimate.currency)) of it covered by other income" : ""
        return have + (isRetired ? "" : adding + " until you retire") + ". Spending is \(ToolFormat.modeled(retirement.spending ?? 0, estimate.currency)) a year in today’s money\(income)."
    }
    /// How long the money lasts in one outcome.
    func lasts(_ index: Int) -> String {
        guard let step = chosen.retirement?.runsOut[index] else { return "Whole plan" }
        return step <= max(1, estimate.asOf.months(to: request.date ?? estimate.asOf)) ? "Can’t pay the first month" : "Until \(estimate.asOf.addingMonths(step - 1).label())"
    }
    /// Rounded down, so the amount shown really lasts in that share of trials.
    func spendable(_ value: Double) -> Decimal { FinancialRounding.round(Decimal(value), scale: 0, mode: .down) }
    private var spendingText: String {
        chosen.retirement?.spending.first { $0.percent == 80 }.map { "Spending about \(ToolFormat.modeled(spendable($0.yearly), estimate.currency)) a year lasts in 80% of trials." } ?? ""
    }
    /// How far a balance is from the cost.
    func gap(_ value: Double) -> String {
        let difference = GoalPlan.shown(value - target)
        return difference == 0 ? "Just enough" : "\(ToolFormat.modeled(abs(difference), estimate.currency)) \(difference > 0 ? "over" : "short")"
    }
    var needText: String {
        guard let need = chosen.needed.first(where: { $0.percent == 80 }) else { return "" }
        if request.retirement != nil {
            return need.monthly == 0 ? "Your current money alone lasts in at least 80% of trials." : "Lasting in 80% of trials takes about \(ToolFormat.modeled(FinancialToolRunner.roundedUp(need.monthly), estimate.currency)) a month until you retire."
        }
        return need.monthly == 0 ? "Your current money alone reaches it in at least 80% of trials." : "Reaching it in 80% of trials takes about \(ToolFormat.modeled(FinancialToolRunner.roundedUp(need.monthly), estimate.currency)) a month."
    }
    var headline: String {
        let run = chosen, opening = ["\(run.oddsPercent)% of trials \(event).", "Because the record is short, the odds could be from \(run.lowPercent)% to \(run.highPercent)%.", "That starts from \(plan)"]
        if let retirement = run.retirement {
            let poor = retirement.runsOut[0] == nil ? "Even in poor markets, the money lasts the whole plan."
                : lasts(0).hasPrefix("Until") ? "In poor markets, the money lasts \(lasts(0).replacingOccurrences(of: "Until", with: "until"))." : "In poor markets, the money can’t pay the first month."
            return (opening + ["The middle trial ends with \(money(run.end.bands[2])) left in today’s money.", poor, needText, spendingText, coverage, GrowthComparison.notice]).filter { !$0.isEmpty }.joined(separator: " ")
        }
        return opening.joined(separator: " ") + " " + ["The middle result is \(money(run.end.bands[2])), and a poor one is \(money(run.end.bands[0])), which is \(gap(run.end.bands[0]).lowercased()).", needText, coverage, GrowthComparison.notice].joined(separator: " ")
    }
    var notes: [String] {
        var lines = [plan, "Return, swings and inflation are worked out from your holdings and past markets. You didn’t type any of them.",
                     isRetired ? "Your holdings stay where they are." : "Your current holdings stay where they are. Only the new money goes into \(request.newMoney.phrase)."]
        if let retirement = request.retirement, let last = retirement.planThrough {
            let years = estimate.asOf.months(to: last) / 12
            lines.append("Withdrawals start at the beginning of \(request.date?.label() ?? "") and rise with inflation. Each one comes from every investment in proportion to its size.")
            lines.append("The investments keep the same places for the whole plan. Moving to safer ones as you get older isn’t included.")
            lines.append("Other income is the amount in your goal, rising with inflation. Shepherd doesn’t work out Social Security or a pension.")
            if years >= 20 { lines.append("This plan runs \(years) years. The record holds few separate periods that long, so read these odds as rough.") }
            if (retirement.spending ?? 0) <= retirement.income { lines.append("Other income covers the planned spending, so nothing is withdrawn and every trial succeeds.") }
        }
        if request.contributionGrowth != 0 { lines.append("The monthly amount changes by \(request.contributionGrowth)% a year.") }
        if request.fee != 0 { lines.append("A \(request.fee)% yearly fee is taken from invested money.") }
        if idle > 0 { lines.append("\(ToolFormat.list(idleAccounts)) has no holdings, so its balance is counted with no growth or interest.") }
        lines += estimate.classes.map { "\($0.kind.label): \(GrowthEstimate.percent($0.average)) average. Source: \($0.source)." }
        lines.append("Inflation: \(GrowthEstimate.percent(estimate.inflationAverage)) average. Source: \(estimate.inflationSource).")
        lines += estimate.notes
        lines.append("\(chosen.trials.formatted()) trials with seed \(request.seed). Each draws 12-month runs of real months, the same months for every investment.")
        lines += options.compactMap { option in option.problem.map { "\(option.choice.name): \($0)" } }
        lines.append(GrowthComparison.leftOut)
        if !isRetired && (request.newMoney == .bonds || request.newMoney == .cash) || estimate.weights.contains(where: { $0.value > 0 && [.bonds, .cash, .mixed].contains($0.key) }) { lines.append(GrowthComparison.trackRecord) }
        return lines
    }
    static let rankNote = "In today’s money. Each column is ranked on its own, so a row isn’t one single future."
    static let comparisonNote = "A comparison of simulations, not a suggestion to buy, sell or switch."

    var reportTables: [ReportTable] {
        let code = estimate.currency, run = chosen
        func amount(_ value: Double) -> ReportValue { .money(GoalPlan.shown(value), code) }
        func share(_ value: Decimal) -> ReportValue { .number(value, .percent) }
        func odds(_ count: Int, _ low: Double, _ high: Double) -> [ReportValue] {
            let range = GrowthRun.range(count, of: run.trials, low: low, high: high)
            return [share(GrowthRun.percent(count, of: run.trials)), share(range.low), share(range.high)]
        }
        var path = ReportTable(id: "projection", title: "Your money over time", columns: [.init("day", "Month end", .day), .init("p10", "10th percentile", .number), .init("net", "Middle", .number),
                                                                                         .init("p90", "90th percentile", .number), .init("in", "Put in", .number)],
                               rows: run.points.map { [.day(estimate.asOf.addingMonths($0.step).lastDay), amount($0.bands[0]), amount($0.bands[2]), amount($0.bands[4]), amount($0.putIn)] })
        path.note = "Modeled amounts, not records. \(request.todaysMoney ? "Today’s money." : "Future money.") \(coverage)"
        var outcomes = ReportTable(id: "outcomes", title: "How it could turn out", columns: [.init("name", "Outcome"), .init("net", "You would have", .number), .init("gap", "Against the cost", .number)],
                                   rows: Self.outcomes.indices.map { [.text(Self.outcomes[$0]), amount(run.end.bands[$0]), amount(run.end.bands[$0] - target)] })
        let needed = ReportTable(id: "needed", title: "Monthly amount for each chance", columns: [.init("odds", "Share of trials", .number), .init("net", "A month", .number)],
                                 rows: run.needed.map { [share(Decimal($0.percent)), .money(FinancialToolRunner.roundedUp($0.monthly), code)] })
        let isRetirement = run.retirement != nil
        var spending: ReportTable?
        if let retirement = run.retirement {
            outcomes = ReportTable(id: "outcomes", title: "How it could turn out", columns: [.init("name", "Outcome"), .init("start", isRetired ? "Now" : "At retirement", .number), .init("lasts", "Money lasts"), .init("net", "Left at the end", .number)],
                                   rows: Self.outcomes.indices.map { [.text(Self.outcomes[$0]), amount(retirement.atStart[$0]), .text(lasts($0)), amount(run.end.bands[$0])] })
            outcomes.note = Self.rankNote
            spending = ReportTable(id: "spending", title: "What you could spend", columns: [.init("odds", "Share of trials", .number), .init("net", "A year, today’s money", .number)],
                                   rows: retirement.spending.map { [share(Decimal($0.percent)), .money(spendable($0.yearly), code)] })
        }
        let waiting = ReportTable(id: "waiting", title: isRetirement ? "If you retire later" : "If you wait", columns: [.init("month", isRetirement ? "Retire in" : "By the end of"), .init("odds", "Odds", .number), .init("low", "Low end", .number), .init("high", "High end", .number), .init("net", "Middle", .number)],
                                  rows: run.waits.map { [.text($0.month.label())] + odds($0.successes, $0.low, $0.high) + [amount($0.middle)] })
        var places = ReportTable(id: "places", title: "Where the new money goes", columns: [.init("name", "Invested in"), .init("odds", "Odds", .number), .init("low", "Low end", .number), .init("high", "High end", .number),
                                                                                            .init("poor", isRetirement ? "At retirement, middle" : "Poor outcome", .number), .init("net", isRetirement ? "Left at the end, middle" : "Middle", .number)],
                                 rows: isRetired ? [] : options.compactMap { option in option.result.map { [.text(option.choice.name)] + odds($0.successes, $0.low, $0.high) + [amount($0.retirement?.atStart[2] ?? $0.end.bands[0]), amount($0.end.bands[2])] } })
        places.note = Self.comparisonNote
        return [path, outcomes, needed, spending, waiting, places].compactMap { $0 }.filter { !$0.rows.isEmpty }
    }
}

extension FinancialToolRunner {
    func afford(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Resampled 12-month runs of past monthly returns, applied to today’s holdings and to the money added each month."
        func finish(_ evidence: ToolEvidence, _ support: ToolSupport = ToolSupport()) -> ToolResult {
            var evidence = evidence
            if request.goalID != nil { evidence.goalsRevision = snapshot.goalsRevision }
            return ToolResult(evidence: evidence, support: support)
        }
        func unavailable(_ reason: String) -> ToolResult { finish(evidence(request, headline: reason, period: "No projection", completeness: .missing, calculation: calculation)) }
        guard let wanted = request.afford else { return unavailable("Say what it costs, by when, and how much you’d add each month.") }
        let result: Affordability
        do { result = try Affordability.run(wanted, snapshot: snapshot, now: now, policy: policy) }
        catch is CancellationError { return unavailable("You stopped this projection.") }
        catch { return unavailable("Shepherd can’t estimate this. \(error.localizedDescription)") }

        let unit = ToolFigure.Unit.money(result.estimate.currency), run = result.chosen
        var figures = [ToolFigure(label: "Holdings with usable history", value: result.estimate.covered, unit: unit, basis: .estimated)]
        if result.idle > 0 { figures.append(ToolFigure(label: "Cash accounts, no growth", value: result.idle, unit: unit, basis: .recorded)) }
        func add(_ label: String, _ value: Decimal, _ unit: ToolFigure.Unit, isDetail: Bool = false) { figures.append(ToolFigure(label: label, value: value, unit: unit, basis: .modeled, isDetail: isDetail)) }
        add("Odds", run.oddsPercent, .percent); add("Odds, low end", run.lowPercent, .percent); add("Odds, high end", run.highPercent, .percent)
        for (index, name) in Affordability.outcomes.enumerated() { add(run.retirement == nil ? name : "\(name), left at the end", GoalPlan.shown(run.end.bands[index]), unit) }
        if let retirement = run.retirement {
            if !result.isRetired { add("Middle balance at retirement", GoalPlan.shown(retirement.atStart[2]), unit) }
            for item in retirement.spending { add("Yearly spending for \(item.percent)% of trials", result.spendable(item.yearly), unit, isDetail: true) }
        }
        if !result.isRetired { add("Odds with no new money", GrowthRun.percent(result.withoutNewMoney, of: run.trials), .percent) }
        for need in run.needed { add("A month for \(need.percent)% of trials", Self.roundedUp(need.monthly), unit, isDetail: true) }
        for wait in run.waits { add("Odds \(run.retirement == nil ? "by" : "retiring in") \(wait.month.label())", GrowthRun.percent(wait.successes, of: run.trials), .percent, isDetail: true) }
        for option in result.options.dropFirst() { if let found = option.result { add("Odds with new money in \(option.choice.phrase)", found.oddsPercent, .percent, isDetail: true) } }
        var output = evidence(request, headline: (wanted.name.isEmpty ? "" : "For \(wanted.name): ") + result.headline, period: "\(result.estimate.asOf.label()) to \((wanted.retirement?.planThrough ?? wanted.date)?.label() ?? "")",
                              completeness: result.estimate.missingShare > 0 ? .partial : .complete, calculation: calculation)
        output.accounts = result.estimate.accounts
        output.figures = figures
        output.notes = result.notes
        output.hasStaleInputs = result.estimate.isStale
        return finish(output, ToolSupport(afford: result))
    }

    /// A goal with no typed assumptions is projected from market history instead.
    func affordRequest(_ goal: FinancialGoal, _ request: FinancialToolRequest) -> FinancialToolRequest {
        var next = request
        next.tool = .afford; next.goalID = goal.id; next.goalChanges = nil
        next.afford = AffordRequest(request.goalChanges.map(goal.applying) ?? goal)
        return next
    }
}
