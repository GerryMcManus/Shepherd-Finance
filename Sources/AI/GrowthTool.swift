import Foundation

/// Reads a question about the odds of investments growing. Every value comes from the user’s own words, never from the model.
enum GrowthIntent: Equatable {
    case read(FinancialToolRequest)
    case clarify(String)

    private static let subject = #"\b(investments?|portfolio|holdings|stocks|brokerage)\b"#
    private static let odds = #"\b(odds|chances?|how likely|likely|likelihood|probabilit\w*)\b"#
    private static let growth = #"\b(grows?|growing|growth|reach(es|ing)?|hits?|gains?|gaining|be worth)\b"#
    private static let past = #"\b(did|has|have|had|was|were|grew|grown)\b"#
    private static let sum = #"(?:\$\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b|\b(\d[\d,]*(?:\.\d+)?) ?(k|thousand|million|dollars|bucks)\b)"#

    private static func follows(_ scope: ConversationScope) -> Bool { scope.lastTool?.tool == .growth }

    /// Cheap enough to run on every message before anything is read.
    static func mayApply(_ question: String, scope: ConversationScope) -> Bool {
        let text = GoalIntent.plain(question)
        return GoalIntent.matches(text, odds) || GoalIntent.matches(text, growth) || follows(scope) && GoalIntent.matches(text, #"\bwhat (if|about)\b"#)
    }

    static func parse(_ question: String, snapshot: FinancialLedgerSnapshot, scope: ConversationScope, today: LedgerDay) -> GrowthIntent? {
        var text = " " + GoalIntent.plain(question) + " "
        let named = snapshot.goals.contains { (" " + QuestionRouter.normalize(text) + " ").contains(" " + QuestionRouter.normalize($0.name) + " ") }
        guard !GoalIntent.matches(text, #"\bgoals?\b"#), !named, ReviewPolicy.reason(for: question) == nil else { return nil }
        let owners = snapshot.accounts.filter { account in account.isActive && snapshot.holdings.contains { $0.accountID == account.id } }
        let accounts = owners.filter { text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: GoalIntent.plain($0.name)))(?!\\w)", options: .regularExpression) != nil }
        let isFollowUp = follows(scope) && GoalIntent.matches(text, #"\bwhat (if|about)\b"#) && !GoalIntent.matches(text, #"\b(spend|spent|spending|retire\w*|bought|purchases?)\b"#)
        let isNew = (GoalIntent.matches(text, subject) || !accounts.isEmpty) && !GoalIntent.matches(text, past)
            && (GoalIntent.matches(text, odds) || GoalIntent.matches(text, #"\b(will|could|might|can)\b"#)) && GoalIntent.matches(text, growth)
        guard isNew || isFollowUp else { return nil }

        // An account called “401k” is a name, not an amount.
        for account in accounts { text = text.replacingOccurrences(of: GoalIntent.plain(account.name), with: " account ") }
        var request = (isFollowUp ? scope.lastTool?.growth : nil) ?? GrowthRequest()
        if !accounts.isEmpty { request.accountIDs = Set(accounts.map(\.id)) }
        if GoalIntent.matches(text, #"\b(today's (money|dollars)|after inflation|in real terms)\b"#) { request.todaysMoney = true }
        if let found = GoalIntent.take(#"\b(\d{1,2}) ?(?:%|percent) (?:chance|odds|likely|probability)\b"#, from: &text) { request.chosenOdds = Decimal(string: found[0]) }
        if GoalIntent.matches(text, #"%|\bpercent\b"#) { return .clarify("Which dollar amount should I use instead of a percentage? You can change return, volatility and inflation in Portfolio, under Growth odds.") }

        if let found = GoalIntent.take(sum + #" ?(?:/ ?mo(?:nth)?|(?:a|per|each|every) month|monthly)\b"#, from: &text) {
            request.monthly = value(found)
        }
        if let found = GoalIntent.take(#"\b(?:in|within|over)(?: the next)? (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (year|month)s?\b"#, from: &text) {
            request.date = today.yearMonth.addingMonths((Int(found[0]) ?? GoalIntent.spelled[found[0]] ?? 0) * (found[1] == "year" ? 12 : 1))
        }
        let phrase = text
        if let found = GoalIntent.take(sum, from: &text) {
            request.amount = value(found)
            if GoalIntent.matches(phrase, #"\b(to|reach(?:es|ing)?|hits?|be worth)( at least| over| about)? "# + sum) { request.kind = .balance }
            else if GoalIntent.matches(phrase, #"\b(by|grows?|growing|gains?|gaining|of)( at least| over| about| another)? "# + sum) { request.kind = .growth }
            else if !isFollowUp { return .clarify("Do you mean growing by that amount, or reaching it as a total?") }
        }
        if let month = GoalIntent.takeMonth(#"\b(?:in|by|to|until|before)?"#, from: &text, last: true) { request.date = month }
        if text.rangeOfCharacter(from: .decimalDigits) != nil { return .clarify("I couldn’t tell what one of those numbers means. Could you give a dollar amount to grow by, a month and year, and any monthly contribution?") }
        if isFollowUp, request == scope.lastTool?.growth { return nil }
        if request.amount == nil { return .clarify("How much growth should I check, in dollars? For example, “the odds my investments grow by $20,000 by December 2031.”") }
        if request.date == nil { return .clarify("By which month and year?") }
        let problems = request.problems(today: today.yearMonth)
        guard problems.isEmpty else { return .clarify(problems.joined(separator: " ") + " What should I use?") }
        return .read(FinancialToolRequest(tool: .growth, growth: request))
    }

    private static func value(_ found: [String]) -> Decimal { GoalIntent.amount(found[0].isEmpty ? [found[2], found[3]] : [found[0], found[1]]) }
}

extension FinancialToolName {
    /// Projections keep the app’s own wording, so they can’t turn into a promise.
    var isProjection: Bool { self == .scenario || self == .growth || self == .afford }
}

extension GrowthRun {
    /// Never rounds a possible miss up to certainty, or a possible success down to nothing.
    static func percent(_ count: Int, of trials: Int) -> Decimal {
        let whole = FinancialRounding.round(Decimal(count) * 100 / Decimal(trials), scale: 0, mode: .plain)
        return whole == 100 && count < trials ? 99 : whole == 0 && count > 0 ? 1 : whole
    }
    static func percent(_ share: Double) -> Decimal { FinancialRounding.round(Decimal(share * 100), scale: 0, mode: .plain) }
    var oddsPercent: Decimal { Self.percent(successes, of: trials) }
    var lossPercent: Decimal { Self.percent(losses, of: trials) }
    /// The range always includes the odds beside it, and never says 100% while any trial fails.
    static func range(_ count: Int, of trials: Int, low: Double, high: Double) -> (low: Decimal, high: Decimal) {
        let odds = percent(count, of: trials)
        return (min(odds, percent(low)), max(odds, count < trials ? min(99, percent(high)) : percent(high)))
    }
    var lowPercent: Decimal { Self.range(successes, of: trials, low: low, high: high).low }
    var highPercent: Decimal { Self.range(successes, of: trials, low: low, high: high).high }
}

extension GrowthComparison {
    static let notice = "This is an estimate from past markets, not a promise or advice."

    private var code: String { estimate.currency }
    private func money(_ value: Double) -> String { ToolFormat.modeled(GoalPlan.shown(value), code) }
    var basis: String { request.todaysMoney ? " in today’s money" : "" }
    var event: String {
        let amount = ToolFormat.modeled(request.amount ?? 0, code), date = request.date?.label() ?? ""
        return request.kind == .growth ? "grow by at least \(amount)\(basis) by the end of \(date)" : "reach at least \(amount)\(basis) by the end of \(date)"
    }
    /// Never shown without the odds, and the odds never shown without it.
    var coverage: String {
        "Based on \(estimate.range), covering \(GrowthRun.percent(1 - estimate.missingShare))% of the portfolio."
    }
    var contributionNote: String {
        guard contributed > 0 else { return "No contributions are included." }
        let total = ToolFormat.modeled(request.monthly ?? 0, code) + " a month adds \(money(contributed)) in all"
        return request.kind == .growth ? "\(total), which isn’t counted as growth." : "\(total) and helps reach this total. It isn’t counted as growth."
    }
    var headline: String {
        let run = current
        return ["\(run.oddsPercent)% of trials \(event).", "Because the record is short, the odds could be from \(run.lowPercent)% to \(run.highPercent)%.", contributionNote,
                "The middle result is \(money(run.end.bands[2])) and a poor one, at the 10th percentile, is \(money(run.end.bands[0])).", coverage, Self.notice].joined(separator: " ")
    }
    /// A comparison only. It never says what to do.
    var choice: String {
        let wanted = "\(request.chosenOdds ?? 0)%"
        guard let mix = calmestThatReaches, let run = mix.run else { return "None of these mixes reaches \(wanted) odds." }
        return "Of the mixes compared here, \(mix.role == .current ? "your current mix" : "“\(mix.name)”") reaches \(wanted) odds with the smallest typical fall, \(GrowthRun.percent(run.typicalFall))%. This describes the simulation and isn’t a suggestion to buy, sell or switch."
    }
    var methodNote: String {
        guard let secondMethod else { return "The second method couldn’t run with these values." }
        let odds = "\(GrowthRun.percent(secondMethod.odds))%"
        return secondMethod.disagrees ? "The two methods disagree. Simple random months, which ignore runs of good and bad years, give \(odds) instead of \(current.oddsPercent)%. Treat both as rough."
            : "A second method, simple random months, gives a similar \(odds)."
    }
    var notes: [String] {
        var lines = [contributionNote, choice, methodNote,
            "Average return \(GrowthEstimate.percent(averageReturn)) a year with \(GrowthEstimate.percent(volatility)) volatility, and \(GrowthEstimate.percent(estimate.inflationAverage)) inflation (\(estimate.inflationSource))."]
        lines += estimate.classes.map { "\($0.kind.label): \(GrowthEstimate.percent($0.average)) average\($0.isOverridden ? ", with a value you typed" : ""). Source: \($0.source)." }
        lines += estimate.notes
        lines.append("\(current.trials.formatted()) trials with seed \(request.seed). Each draws 12-month runs of real months, the same months for every holding. The mix is reset to its starting weights every month.")
        lines += stresses.map { "\($0.name) (\($0.months)): a fall of \(GrowthRun.percent($0.fall))%, about \(money($0.lost)). A damage estimate with no odds, using \($0.stockSource)." }
        lines.append(Self.leftOut)
        if estimate.weights.contains(where: { $0.value > 0 && [.bonds, .cash, .mixed].contains($0.key) }) { lines.append(Self.trackRecord) }
        return lines
    }
    /// Counts from the bundled record. A test repeats the check, so a data update can’t leave these behind.
    static let trackRecord = "This method did badly on past bonds and cash. Tested on earlier months only, the next ten years landed inside its range 23 of 44 times for 10-year Treasuries and 9 of 44 for Treasury bills, when 35 of 44 was the aim. Interest rates stay high or low for years, which it doesn’t capture. Test periods overlap. You can type your own bond and cash averages."
    static let leftOut = "Not included: taxes, advisory fees, trading costs, and anything markets haven’t done in this record. Bond returns are worked out from monthly average Treasury yields, which understates their swings."
}

extension FinancialToolRunner {
    func growth(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Resampled 12-month runs of past monthly returns, applied to today’s holdings. Each holding’s average is pulled toward its asset class."
        func unavailable(_ reason: String) -> ToolResult {
            ToolResult(evidence: evidence(request, headline: reason, period: "No projection", completeness: .missing, calculation: calculation))
        }
        guard let wanted = request.growth else { return unavailable("Say how much growth to check and by when.") }
        let result: GrowthComparison
        do {
            result = try GrowthComparison.run(wanted, estimate: GrowthEstimate.read(snapshot, accountIDs: wanted.accountIDs, overrides: wanted.overrides, now: now, policy: policy))
        } catch is CancellationError { return unavailable("You stopped this projection.") }
        catch let error as GrowthError { return unavailable("Shepherd can’t estimate these odds. \(error.errorDescription ?? "")\(error.needsStockHistory ? " You can do both in Portfolio, under Growth odds." : "")") }
        catch { return unavailable("Shepherd can’t estimate these odds. \(error.localizedDescription)") }

        let unit = ToolFigure.Unit.money(result.estimate.currency)
        var figures = [ToolFigure(label: "Holdings with usable history", value: result.estimate.covered, unit: unit, basis: .estimated),
                       ToolFigure(label: "Portfolio covered", value: GrowthRun.percent(1 - result.estimate.missingShare), unit: .percent, basis: .calculated)]
        for mix in result.mixes {
            guard let run = mix.run else { continue }
            func add(_ label: String, _ value: Decimal, _ unit: ToolFigure.Unit) {
                figures.append(ToolFigure(label: "\(mix.name): \(label)", value: value, unit: unit, basis: .modeled, subjects: [mix.name], isDetail: mix.role != .current))
            }
            add("odds", run.oddsPercent, .percent)
            add("odds, low end", run.lowPercent, .percent)
            add("odds, high end", run.highPercent, .percent)
            add("middle result", GoalPlan.shown(run.end.bands[2]), unit)
            add("poor outcome, 10th percentile", GoalPlan.shown(run.end.bands[0]), unit)
            add("middle growth, without contributions", GoalPlan.shown(run.middleGrowth), unit)
            add("chance of ending with less than was put in", run.lossPercent, .percent)
            add("typical worst fall", GrowthRun.percent(run.typicalFall), .percent)
            add("worst fall in one of ten trials", GrowthRun.percent(run.badFall), .percent)
        }
        var output = evidence(request, headline: result.headline, period: "\(result.estimate.asOf.label()) to \(wanted.date?.label() ?? "")",
                              completeness: result.estimate.missingShare > 0 ? .partial : .complete, calculation: calculation)
        output.accounts = result.estimate.accounts
        output.figures = figures
        output.notes = result.notes
        output.hasStaleInputs = result.estimate.isStale
        return ToolResult(evidence: output, support: ToolSupport(growth: result))
    }
}

/// Report tables for growth odds.
extension GrowthComparison {
    var reportTables: [ReportTable] {
        func amount(_ value: Double) -> ReportValue { .money(GoalPlan.shown(value), code) }
        func share(_ value: Decimal) -> ReportValue { .number(value, .percent) }
        var path = ReportTable(id: "projection", title: "Your current mix over time", columns: [.init("day", "Month end", .day), .init("p10", "10th percentile", .number), .init("net", "Middle", .number),
                                                                                          .init("p90", "90th percentile", .number), .init("in", "Put in", .number)],
                               rows: current.points.map { [.day(estimate.asOf.addingMonths($0.step).lastDay), amount($0.bands[0]), amount($0.bands[2]), amount($0.bands[4]), amount($0.putIn)] })
        path.note = "Modeled amounts, not records. \(request.todaysMoney ? "Today’s money." : "Future money.") \(coverage)"
        var compared = ReportTable(id: "mixes", title: "Middle result by mix", columns: [.init("name", "Mix"), .init("net", "Middle", .number), .init("odds", "Odds", .number), .init("low", "Low end", .number), .init("high", "High end", .number),
                                                                          .init("poor", "Poor outcome", .number), .init("fall", "Typical worst fall", .number), .init("loss", "Ends below put in", .number)],
                                   rows: mixes.compactMap { mix in
            mix.run.map { [.text(mix.name), amount($0.end.bands[2]), share($0.oddsPercent), share($0.lowPercent), share($0.highPercent), amount($0.end.bands[0]), share(GrowthRun.percent($0.typicalFall)), share($0.lossPercent)] }
        })
        compared.note = mixes.map { "\($0.name): \($0.run == nil ? $0.problem ?? "Unavailable." : $0.summary + ".")" }.joined(separator: " ") + " A comparison, not a suggestion to buy, sell or switch."
        var damage = ReportTable(id: "stresses", title: "Stress tests, without odds", columns: [.init("name", "Period"), .init("fall", "Deepest fall", .number), .init("net", "Money lost at the low", .number), .init("change", "Change by the end", .number), .init("real", "Change after inflation", .number)],
                                 rows: stresses.map { [.text($0.name), share(GrowthRun.percent($0.fall)), amount($0.lost), share(GrowthRun.percent($0.change)), share(GrowthRun.percent($0.realChange))] })
        damage.note = "Damage estimates on today’s holdings. They don’t say how likely such a period is."
        var sources = ReportTable(id: "sources", title: "Where each holding’s estimate comes from", columns: [.init("name", "Holding"), .init("class", "Asset class"), .init("net", "Value", .number), .init("from", "Prices from", .day), .init("to", "Prices to", .day),
                                                                                                          .init("average", "Average return used", .number), .init("status", "Status")],
                                  rows: estimate.positions.map { row in
            let used = row.status == .used
            let status = if case .leftOut(let why) = row.status { "Left out. \(why)" } else { "Used" }
            return [.text(row.symbol), .text(row.asset.rawValue), .money(row.value, code), row.first.map { .day($0.firstDay) } ?? .empty, row.last.map { .day($0.lastDay) } ?? .empty,
                    used ? .number(FinancialRounding.round(Decimal(row.usedAverage * 100), scale: 1, mode: .plain), .percent) : .empty, .text(status)]
        })
        sources.note = "Long record: \(estimate.range)."
        return [path, compared, damage, sources].filter { !$0.rows.isEmpty }
    }
}
