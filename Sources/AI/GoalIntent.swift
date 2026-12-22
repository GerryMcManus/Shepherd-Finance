import Foundation

/// What a message about goals asks for. Everything here comes from the user’s own words, never from the model.
enum GoalIntent: Equatable {
    case read(FinancialToolRequest)
    /// A form for the user to complete and save. Nothing is saved by reading this.
    case suggest(FinancialGoal)
    case clarify(String)

    private static let whatIf = #"\b(what if|what happens if|what would happen|suppose|how would|would it help|if i (save|saved|put|contribute|contributed|add|added|retire|retired|spend|spent|wait|waited|earn|earned))\b"#
    private static let forecast = #"\b(on track|on pace|how likely|chances?|odds|probabilit\w*|project(ion|ions|ed)?|forecasts?|scenarios?|simulat\w*|monte carlo|will i (reach|make|hit|meet|have enough)|will it last|run out)\b"#
    private static let progress = #"\b(progress|how close|how far|how much (have i|more do i)|how (is|are|am i doing)|show|list|what are|tell me about|status)\b"#
    private static let edit = #"^(please |can you |could you |i want to |i'd like to |let's )*(change|set|update|raise|increase|lower|reduce|decrease|move|push|extend|make|edit|adjust|switch)\b"#
    private static let create = #"^(please |can you |could you |help me |i want to |i'd like to |i would like to |i'm trying to |i am trying to |i plan to |i need to |let's |my goal is to )*((create|add|set up|set|make|start|track) (a |an |my |new )*([a-z]+ )?goal\b|(save|put away|build up|retire)\b)"#
    private static let states = #"^(please |can you |could you |help me |i want to |i'd like to |i would like to |i'm trying to |i am trying to |i plan to |let's |my goal is to )+"#

    /// Cheap enough to run on every message before anything is read.
    static func mayApply(_ question: String, scope: ConversationScope) -> Bool {
        let text = plain(question)
        return matches(text, #"\bgoals?\b"#) || matches(text, whatIf) || matches(text, forecast) || matches(text, create) || matches(text, progress) && isAboutGoal(scope)
    }

    static func parse(_ question: String, goals: [FinancialGoal], scope: ConversationScope, today: LedgerDay, currency: String = "USD") -> GoalIntent? {
        let text = plain(question), saysGoal = matches(text, #"\bgoals?\b"#)
        let named = goals.filter { goal in (" " + QuestionRouter.normalize(text) + " ").contains(" " + QuestionRouter.normalize(goal.name) + " ") }
        let isWhatIf = matches(text, whatIf), asksForecast = matches(text, forecast), saysRetire = matches(text, #"\bretir(e|ed|ing|ement)\b"#)
        // Buying a home or deciding when to retire needs the whole picture, which has its own approval.
        if !saysGoal, !(isWhatIf && saysRetire && goals.contains { $0.kind == .retirement }), ReviewPolicy.reason(for: question) != nil { return nil }

        if !isWhatIf, !asksForecast, !text.hasSuffix("?") || matches(text, #"^(can|could) you\b"#) {
            // “Set my house goal to $25,000” changes one. “Set a goal to save $25,000” starts one.
            let startsOne = matches(text, #"\b(a|new|another) (new )?([a-z]+ )?goal\b"#) || !saysGoal || goals.isEmpty
            if matches(text, edit), saysGoal, !startsOne {
                switch pick(goals, named: named, scope: scope, saysRetire: saysRetire) {
                case .failure(let problem): return .clarify(problem.text)
                case .success(let goal):
                    switch changes(in: text, for: goal, today: today) {
                    case .failure(let problem): return .clarify(problem.text)
                    case .success(let changes):
                        guard !changes.isEmpty else { return .clarify("What should change in \(goal.name): the target, the month, the monthly amount or an assumption? Include the new value.") }
                        var next = goal.applying(changes)
                        next.id = UUID(); next.status = .suggested; next.replaces = goal.id; next.replacesRevision = goal.revision
                        next.revision = 1; next.source = "Chat"; next.createdAt = Date()
                        return .suggest(next)
                    }
                }
            }
            if matches(text, create), saysGoal || matches(text, states), let goal = draft(text, today: today, currency: currency) { return .suggest(goal) }
        }

        let follows = isAboutGoal(scope) && !matches(text, #"\b(spend|spent|spending|purchases?|transactions?|bought)\b(?!.*\bretire)"#)
        let isRelevant = saysGoal || !named.isEmpty && (isWhatIf || asksForecast || matches(text, #"\b(progress|how close|how far)\b"#))
            || (isWhatIf || asksForecast) && (follows || saysRetire && goals.contains { $0.kind == .retirement })
        guard isRelevant else { return nil }
        guard !goals.isEmpty else {
            return .clarify("You haven’t saved any goals yet. Add one in Goals, or tell me what you’re saving for, how much and by when. Would you like to do that?")
        }
        if isWhatIf || asksForecast {
            switch pick(goals, named: named, scope: scope, saysRetire: saysRetire) {
            case .failure(let problem): return .clarify(problem.text)
            case .success(let goal):
                switch changes(in: text, for: goal, today: today) {
                case .failure(let problem): return .clarify(problem.text)
                case .success(let changes):
                    if isWhatIf, changes.isEmpty {
                        guard saysGoal || follows else { return nil }
                        return .clarify("What should I try for \(goal.name)? For example, a monthly amount, a month, a return or an inflation rate.")
                    }
                    return .read(FinancialToolRequest(tool: .scenario, goalID: goal.id, goalChanges: changes.isEmpty ? nil : changes))
                }
            }
        }
        guard matches(text, progress) || matches(text, #"^(my )?([\w ]+ )?goals?\??$"#) || text.hasSuffix("?") else { return nil }
        return .read(FinancialToolRequest(tool: .goals, goalID: named.count == 1 ? named[0].id : nil))
    }

    // MARK: Which goal

    struct Problem: Error { let text: String }

    private static func isAboutGoal(_ scope: ConversationScope) -> Bool { scope.lastTool.map { LedgerArea($0.tool) == .goals || $0.tool == .afford && $0.goalID != nil } ?? false }

    private static func pick(_ goals: [FinancialGoal], named: [FinancialGoal], scope: ConversationScope, saysRetire: Bool) -> Result<FinancialGoal, Problem> {
        if named.count == 1 { return .success(named[0]) }
        let last = scope.lastTool?.goalID.flatMap { id in goals.first { $0.id == id } }
        let retirement = goals.filter { $0.kind == .retirement }
        if saysRetire, named.isEmpty, retirement.count == 1 { return .success(retirement[0]) }
        if named.isEmpty, let last, isAboutGoal(scope) { return .success(last) }
        if goals.count == 1 { return .success(goals[0]) }
        let names = (named.isEmpty ? goals : named).map(\.name).sorted()
        return .failure(Problem(text: "Which goal do you mean: \(ToolFormat.list(names, limit: 6))? Ask again with its name."))
    }

    // MARK: Values

    /// Reads the new values, or says what couldn’t be understood. A number is never dropped without saying so.
    static func changes(in question: String, for goal: FinancialGoal, today: LedgerDay) -> Result<GoalChanges, Problem> {
        var text = " " + plain(question) + " ", output = GoalChanges()
        text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: plain(goal.name)))\\b", with: " ", options: .regularExpression)
        // An account type isn’t an amount.
        text = text.replacingOccurrences(of: #"\b(401|403|457) ?(\(k\)|\(b\)|k\b|b\b)"#, with: " account ", options: .regularExpression)
        let isRetirement = goal.kind == .retirement
        if matches(text, #"\b(at|when i'm|when i am|by age|age of|turn)( age)? \d{2}\b(?! ?%)"#) {
            return .failure(Problem(text: "I don’t have your birth date, so I can’t use an age. Which month and year do you mean?"))
        }
        // Rates come first, so 5% is never read as money.
        for (word, path) in [("inflation", \GoalChanges.inflation), ("volatility", \.volatility), ("fees?", \.fee), ("(?:returns?|growth|earn(?:s|ed|ing)?|grow(?:s|ing)?|grew)", \.annualReturn)] {
            for pattern in [#"(-?\d+(?:\.\d+)?) ?(?:%|percent)(?: (?:a|per) year)?(?: (?:average|annual|yearly))* \#(word)\b"#, #"\b\#(word)\b[^\d%$]{0,24}?(-?\d+(?:\.\d+)?) ?(?:%|percent)"#] {
                guard output[keyPath: path] == nil, let found = take(pattern, from: &text) else { continue }
                output[keyPath: path] = decimal(found[0])
            }
        }
        if text.contains("%") || matches(text, #"\bpercent\b"#) { return .failure(Problem(text: "Is that percentage the return, inflation, volatility or the fee?")) }

        let sum = #"\$?\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b(?: dollars| bucks)?"#
        let monthly = #"(?:/ ?mo(?:nth)?|(?:a|per|each|every) month|monthly)\b"#, yearly = #"(?:/ ?yr|/ ?year|(?:a|per|each|every) year|yearly|annually)\b"#
        let spends = isRetirement && matches(text, #"\b(spend|spending|withdraw\w*|live on|living on)\b"#)
        func apply(_ value: Decimal, more: Bool?, yearly: Bool) -> Problem? {
            if spends {
                let amount = yearly ? value : value * 12, current = goal.yearlySpending ?? 0
                output.yearlySpending = more.map { $0 ? current + amount : current - amount } ?? amount
            } else {
                guard !yearly else { return Problem(text: "How much would that be a month?") }
                let current = goal.monthlyContribution ?? 0
                output.monthlyContribution = more.map { $0 ? current + value : current - value } ?? value
            }
            return nil
        }
        for (period, isYearly) in [(monthly, false), (yearly, true)] {
            var problem: Problem?
            if let found = take(#"\b(?:extra|another|additional) "# + sum + " " + period, from: &text) ?? take(sum + " (?:more|extra) " + period, from: &text) ?? take(sum + " " + period + " more", from: &text) {
                problem = apply(amount(found), more: true, yearly: isYearly)
            } else if let found = take(sum + " (?:less|fewer) " + period, from: &text) ?? take(sum + " " + period + " less", from: &text) {
                problem = apply(amount(found), more: false, yearly: isYearly)
            } else if let found = take(sum + " ?" + period, from: &text) {
                problem = apply(amount(found), more: nil, yearly: isYearly)
            }
            if let problem { return .failure(problem) }
        }
        if let contribution = output.monthlyContribution, contribution < 0 { return .failure(Problem(text: "That would make the monthly amount less than zero. What should it be?")) }
        if let spending = output.yearlySpending, spending < 0 { return .failure(Problem(text: "That would make retirement spending less than zero. What should it be?")) }

        // Dates.
        let now = today.yearMonth
        if let found = take(#"\b(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (year|month)s? (later|longer|earlier|sooner)\b"#, from: &text), let base = goal.date {
            let count = (Int(found[0]) ?? spelled[found[0]] ?? 0) * (found[1] == "year" ? 12 : 1)
            output.date = base.addingMonths(["later", "longer"].contains(found[2]) ? count : -count)
        } else if let found = take(#"\b(?:in|within) (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (year|month)s?\b"#, from: &text) {
            output.date = now.addingMonths((Int(found[0]) ?? spelled[found[0]] ?? 0) * (found[1] == "year" ? 12 : 1))
        }
        if isRetirement, let month = takeMonth(#"\b(?:through|until|to last until|lasting until|last through)"#, from: &text, last: true) { output.planThrough = month }
        if output.date == nil, let month = takeMonth(#"\b(?:in|by|to|until|before|for)?"#, from: &text, last: !isRetirement) { output.date = month }

        // An amount with no period can only be the target, and only when the words say so.
        if let found = take(#"\$\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b"#, from: &text) ?? take(#"\b(\d[\d,]*(?:\.\d+)?) ?(k|thousand|million|dollars|bucks)\b"#, from: &text) {
            guard !isRetirement else { return .failure(Problem(text: "Is that amount a month or a year, and is it saved or spent?")) }
            guard matches(text, #"\b(target|goal|need(ed)?|aim|cost|costs)\b"#), !matches(text, #"\b(save|saved|contribut\w*|put|add|added)\b"#) else {
                return .failure(Problem(text: "Is that amount a month, or a new target?"))
            }
            output.target = amount(found)
        }
        if text.rangeOfCharacter(from: .decimalDigits) != nil { return .failure(Problem(text: "I couldn’t tell what one of those numbers means. Could you say it as a monthly amount, a month and year, or a rate?")) }
        return .success(output)
    }

    /// Fills in only what the message says. The form shows everything still missing.
    private static func draft(_ question: String, today: LedgerDay, currency: String) -> FinancialGoal? {
        var goal = FinancialGoal(), text = " " + question + " "
        goal.source = "Chat"; goal.currency = currency
        goal.seed = Int.random(in: 1...999_999)
        let sum = #"\$?\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b(?: dollars| bucks)?"#
        if let found = take(sum + #" ?(?:/ ?mo(?:nth)?|(?:a|per|each|every) month|monthly)\b"#, from: &text) { goal.monthlyContribution = amount(found) }
        if matches(text, #"\bretire(ment)?\b"#) {
            goal.kind = .retirement; goal.name = "Retirement"
            goal.date = takeMonth(#"\b(?:in|by|before)?"#, from: &text, last: false)
            // “Retire” alone says nothing to build a plan from.
            return goal.date == nil && !matches(text, #"\bgoal\b"#) ? nil : goal
        }
        if let found = take(#"\b(?:in|within) (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (year|month)s?\b"#, from: &text) {
            goal.date = today.yearMonth.addingMonths((Int(found[0]) ?? spelled[found[0]] ?? 0) * (found[1] == "year" ? 12 : 1))
        } else { goal.date = takeMonth(#"\b(?:in|by|before|until)?"#, from: &text, last: true) }
        if let found = take(#"\$\s?(\d[\d,]*(?:\.\d+)?) ?(k|thousand|m|million)?\b"#, from: &text) ?? take(#"\b(\d[\d,]*(?:\.\d+)?) ?(k|thousand|million|dollars|bucks)\b"#, from: &text) { goal.target = amount(found) }
        guard goal.target != nil || matches(text, #"\bgoal\b"#) else { return nil }
        goal.name = "Savings goal"
        if let found = groups(#"\b(?:for|toward|towards) (?:a |an |my |our |the |some )?(?:new )?([a-z][a-z' -]{1,40}?)(?= (?:goal|fund|by|in|before|with|and|at|within)\b|[.,!?]|\s*$)"#, in: text) {
            goal.name = found[0].trimmingCharacters(in: .whitespaces).prefix(1).uppercased() + found[0].trimmingCharacters(in: .whitespaces).dropFirst()
        }
        return goal
    }

    // MARK: Text

    static let spelled = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static func plain(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"[.!]+$"#, with: "", options: .regularExpression)
    }

    static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// Groups that didn’t take part come back empty, so positions stay fixed.
    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern), let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    static func take(_ pattern: String, from text: inout String) -> [String]? {
        guard let found = groups(pattern, in: text), let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        text.replaceSubrange(range, with: " ")
        return found
    }

    /// “June 2031”, or a year alone. A year means its last month for a deadline and its first for retiring. The answer always names the month used.
    static func takeMonth(_ before: String, from text: inout String, last: Bool) -> LedgerYearMonth? {
        if let found = take(before + #" ?\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* (?:of )?(20\d\d|21\d\d)\b"#, from: &text),
           let month = months.firstIndex(of: found[0]), let year = Int(found[1]) { return LedgerYearMonth(year: year, month: month + 1) }
        if let found = take(before + #" ?(?<![\d,$.])\b(20\d\d|21\d\d)\b(?![\d,.]*\d| ?(?:dollars|bucks|k\b))"#, from: &text), let year = Int(found[0]) { return LedgerYearMonth(year: year, month: last ? 12 : 1) }
        return nil
    }

    private static func decimal(_ text: String) -> Decimal { Decimal(string: text.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")) ?? 0 }
    static func amount(_ found: [String]) -> Decimal {
        decimal(found[0]) * (["k", "thousand"].contains(found[1]) ? 1_000 : ["m", "million"].contains(found[1]) ? 1_000_000 : 1)
    }
}
