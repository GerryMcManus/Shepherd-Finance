import Foundation

/// Sends questions about known measures straight to a typed tool. It answers only when it
/// understands every word that matters. Anything else goes to the model to plan.
struct QuestionRouter {
    let snapshot: FinancialLedgerSnapshot
    let policy: FinancialCalculationPolicy
    let now: Date

    private var today: LedgerDay { LedgerDay(from: now, in: policy.calendar) }

    // MARK: Direct questions

    func route(_ question: String, scope: ConversationScope) -> FinancialToolRequest? {
        // An open purchase question carries limits a fixed calculation would ignore.
        guard scope.constraints.isEmpty else { return nil }
        var text = " " + Self.normalize(question) + " "
        let words = Set(text.split(separator: " ").map(String.init))
        func has(_ options: String...) -> Bool { !words.isDisjoint(with: options) }
        func remove(_ pattern: String) -> Bool {
            guard text.range(of: pattern, options: .regularExpression) != nil else { return false }
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            return true
        }

        let asksSavingsRate = remove(#" (savings?|saving) rate(?= )"#)
        let asksHowLong = remove(#" how long (would|could|will|can|does|do) .{0,40}?(last|cover me|cover us)(?= )"#)
        let asksRunway = remove(#" (runway|(emergency|rainy day) (fund|savings|runway))(?= )"#) || asksHowLong
        let asksWorth = remove(#" net worth(?= )"#) || remove(#" (financial )?(overview|snapshot)(?= )"#)
            || remove(#" how am i doing( financially)?(?= )"#)
        _ = remove(ConversationScopeResolver.windowPattern)

        let category = extractCategory(&text)
        let accounts = extractAccounts(&text)
        let isFollowUp = scope.lastTool != nil && Self.leftovers(text, allowing: []).isEmpty
            && !asksRunway && !asksWorth && !asksSavingsRate

        var request: FinancialToolRequest
        let comparing = scope.isComparison || has("compare", "compared", "versus", "vs", "than", "difference", "change", "changed")
            || (has("why", "did", "has", "have") && has("up", "down", "increase", "increased", "decrease", "decreased", "rise", "rose", "drop", "dropped", "fall", "fell"))
        let ranks = has("most", "largest", "biggest", "highest", "top")
        var allowed: Set<String> = []

        if asksRunway {
            request = FinancialToolRequest(tool: .runway)
        } else if asksWorth {
            guard !comparing else { return nil }
            request = FinancialToolRequest(tool: .overview)
        } else if has("portfolio", "holding", "holdings", "investment", "investments", "stocks", "beta", "volatility", "drawdown") {
            guard !comparing, scope.period == nil || !named(scope.period, in: question) else { return nil }
            request = FinancialToolRequest(tool: .portfolio)
            allowed = ["portfolio", "holding", "holdings", "investment", "investments", "stocks", "beta", "volatility", "drawdown", "value",
                       "worth", "performing", "performance", "risk", "highest", "largest", "biggest", "top", "most", "doing", "valuable"]
        } else if has("balance", "balances", "owe", "owed", "debt", "debts")
                    || (accounts != nil && has("have", "account", "accounts") && !has("spend", "spent", "transactions", "purchases")) {
            guard !comparing, scope.period == nil || !named(scope.period, in: question) else { return nil }
            request = FinancialToolRequest(tool: .balances)
            allowed = ["balance", "balances", "owe", "owed", "debt", "debts", "account", "accounts", "each", "available"]
            if has("owe", "owed", "debt", "debts"), accounts == nil {
                let ids = Set(snapshot.accounts.filter { ($0.kind == .creditCard || $0.kind == .loan) && $0.isActive }.map(\.id))
                if !ids.isEmpty { request.accountIDs = ids }
            }
        } else if has("transaction", "transactions", "purchase", "purchases", "charges") && !comparing
                    && (ranks || has("show", "list", "find", "recent", "latest")) {
            request = FinancialToolRequest(tool: .transactions)
            request.order = ranks ? .largest : .recent
            allowed = ["transaction", "transactions", "purchase", "purchases", "charges", "show", "list", "find", "recent", "latest",
                       "largest", "biggest", "highest", "top"]
        } else if has("spend", "spent", "spending", "expense", "expenses", "income", "earn", "earned", "save", "saved", "surplus", "salary")
                    || asksSavingsRate || (scope.lastTool == nil && scope.topic == "spending" && category != nil) {
            request = FinancialToolRequest(tool: comparing ? .compareSpending : .spending)
            allowed = ["spend", "spent", "spending", "expense", "expenses"]
            if asksSavingsRate {
                request.measure = .savingsRate
            } else if has("income", "earn", "earned", "salary") {
                request.measure = .income
                allowed = ["income", "earn", "earned"]
                if has("spend", "spent", "spending", "expenses") { return nil }
            } else if has("save", "saved", "surplus") {
                request.measure = .surplus
                allowed = ["save", "saved", "surplus"]
            }
            if comparing, request.measure == .surplus || request.measure == .savingsRate { return nil }
            // “Which month…” ranks months. Without this, “month” is filler and the period's total would answer a different question.
            if Self.normalize(question).range(of: #"\b(which|what) months?\b|\b(each|every|per|by) month\b|\bmonthly\b|\bmonth by month\b"#, options: .regularExpression) != nil {
                guard !comparing, request.measure == .spending || request.measure == .income else { return nil }
                request.grouping = .month
                allowed.formUnion(["which", "each", "every", "per", "by", "monthly", "most", "least", "highest", "lowest", "biggest", "largest",
                                   "smallest", "top", "had", "was", "were", "expensive", "cheapest", "costliest"])
            } else if has("merchant", "merchants", "store", "stores", "shop", "shops", "where") {
                guard !comparing else { return nil }
                request.grouping = .merchant
                allowed.formUnion(["merchant", "merchants", "store", "stores", "shop", "shops", "where"])
            }
            allowed.formUnion(["category", "categories", "breakdown", "by", "compare", "compared", "versus", "vs", "than", "difference",
                               "change", "changed", "why", "go", "gone", "up", "down", "increase", "increased", "decrease", "decreased",
                               "rise", "rose", "drop", "dropped", "fall", "fell", "more", "less", "between"])
            if ranks { allowed.formUnion(["most", "largest", "biggest", "highest", "top"]) }
        } else if isFollowUp || (scope.lastTool != nil && scope.isComparison), var last = scope.lastTool {
            if scope.isComparison {
                guard [.spending, .compareSpending, .typical].contains(last.tool) else { return nil }
                last.tool = .compareSpending
                last.grouping = .category
                allowed = ["compare", "compared", "difference", "between", "versus", "vs", "against"]
            } else if last.tool == .compareSpending {
                last.tool = .spending
                last.baseline = nil
            } else if last.tool == .typical || last.tool == .oneOffs {
                last.tool = .spending
            } else if LedgerArea(last.tool) == .goals, category == nil {
                // “And October?” isn’t about a goal’s projection.
                return nil
            } else if category != nil, LedgerArea(last.tool) != .spending {
                // “What about groceries?” after the overview asks for a total the overview doesn't have.
                last = FinancialToolRequest(tool: .spending, period: last.period)
            }
            request = last
        } else {
            return nil
        }

        if let category { request.category = category }
        else if request.category == nil, let known = scope.category, [.spending, .compareSpending, .transactions].contains(request.tool) {
            request.category = ledgerCategory(known) ?? known
        }
        if let accounts { request.accountIDs = accounts }

        let rest = Self.leftovers(text, allowing: allowed)
        if !rest.isEmpty {
            // The one thing left may be a merchant. Any other word means the question asks for more.
            let phrase = rest.joined(separator: " ")
            guard phrase.count > 2, text.contains(" \(phrase) "), [.spending, .compareSpending, .transactions].contains(request.tool),
                  let merchant = merchantText(matching: phrase) else { return nil }
            request.merchant = merchant
        } else if request.merchant == nil {
            request.merchant = scope.merchant
        }

        applyPeriods(&request, scope: scope, comparing: request.tool == .compareSpending)
        return request
    }

    private func applyPeriods(_ request: inout FinancialToolRequest, scope: ConversationScope, comparing: Bool) {
        switch request.tool {
        case .balances, .runway, .portfolio, .goals, .scenario, .growth, .afford:
            request.period = nil; request.baseline = nil
        case .overview, .transactions, .spending:
            request.period = scope.period.map(preset); request.baseline = nil
        case .typical:
            request.period = scope.period.map(preset) ?? request.period; request.baseline = nil
        case .compareSpending, .oneOffs:
            if scope.isComparison, let period = scope.period, let previous = scope.previousPeriod {
                request.period = preset(period); request.baseline = preset(previous)
            } else if let period = scope.period {
                // “Up from last month” names the earlier side of the comparison.
                let chosen = preset(period)
                request.period = chosen == .previousMonth ? .currentMonthToDate : chosen
                request.baseline = nil
            } else {
                request.period = nil; request.baseline = nil
            }
        }
    }

    /// Uses the dashboard's own presets where they mean the same thing.
    func preset(_ period: ConversationPeriod) -> LedgerDatePreset {
        if let window = period.window { return window }
        guard let month = period.month, let value = LedgerYearMonth(year: period.year, month: month) else {
            if period.year == today.year { return .yearToDate }
            return .custom(start: LedgerDay(year: period.year, month: 1, day: 1)!, end: LedgerDay(year: period.year, month: 12, day: 31)!)
        }
        if value == today.yearMonth { return .currentMonthToDate }
        if value == today.yearMonth.addingMonths(-1) { return .previousMonth }
        return .month(year: value.year, month: value.month)
    }

    /// Balances and holdings are read as of now, so a named past period needs a different answer.
    private func named(_ period: ConversationPeriod?, in question: String) -> Bool {
        guard let period else { return false }
        return ConversationScopeResolver.resolve(question: question, priorScope: nil, hasPriorTurns: true, now: today.startOfDay(in: LedgerCalendar.gmt))
            .scope.period.map { $0.label == period.label && preset(period) != .currentMonthToDate } ?? false
    }

    // MARK: Names in the ledger

    private static let filler: Set<String> = Set("""
        a an the my me i we our us you do does did done have has had is was were be been am are of in on at for from to with and or so far \
        what whats which how much many money total totals overall altogether all everything show tell give please can could would should about during over \
        this that last past previous current currently now month months year years day days date week it them those these same there also then just \
        whole entire s if lost job without happened happen get got going net amount amounts \
        january jan february feb march mar april apr may june jun july jul august aug september sept sep october oct november nov december dec
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'s", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func leftovers(_ text: String, allowing: Set<String>) -> [String] {
        text.split(separator: " ").map(String.init).filter { word in
            if filler.contains(word) || allowing.contains(word) { return false }
            if let year = Int(word), (2000...2099).contains(year) { return false }
            return true
        }
    }

    private static func stem(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return word.dropLast(3) + "y" }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    static func stems(_ text: String) -> [String] { normalize(text).split(separator: " ").map { stem(String($0)) } }

    /// Finds `name` as whole words and removes it from the question.
    private static func take(_ name: String, from text: inout String) -> Bool {
        let wanted = stems(name)
        let words = text.split(separator: " ").map(String.init)
        guard !wanted.isEmpty, words.count >= wanted.count else { return false }
        for start in 0...(words.count - wanted.count) where words[start..<(start + wanted.count)].map(stem) == wanted {
            text = " " + (words[..<start] + words[(start + wanted.count)...]).joined(separator: " ") + " "
            return true
        }
        return false
    }

    var spendingCategories: [String] {
        let roles = TransactionClassifier.mergedCategoryRoles(policy: policy, records: snapshot.categories)
        var names: [String: String] = [:]
        for label in snapshot.transactions.compactMap(\.category) + snapshot.categories.map(\.name) {
            let key = TransactionClassifier.normalizedKey(label)
            guard !key.isEmpty, names[key] == nil else { continue }
            switch roles[key]?.role {
            case .expense, .refund, nil: names[key] = TransactionClassifier.canonicalLabel(label)
            default: continue
            }
        }
        return names.values.sorted()
    }

    func ledgerCategory(_ name: String) -> String? {
        spendingCategories.first { Self.stems($0) == Self.stems(name) }
    }

    func extractCategory(_ text: inout String) -> String? {
        for name in spendingCategories.sorted(by: { $0.count > $1.count }) where Self.take(name, from: &text) { return name }
        return nil
    }

    func extractAccounts(_ text: inout String) -> Set<UUID>? {
        var found: Set<UUID> = []
        for account in snapshot.accounts.sorted(by: { $0.name.count > $1.name.count }) where Self.take(account.name, from: &text) {
            // Two accounts can share a name. Include both instead of picking one.
            found.formUnion(snapshot.accounts.filter { Self.stems($0.name) == Self.stems(account.name) }.map(\.id))
        }
        if found.isEmpty {
            let kinds: [(String, [AccountKind])] = [("credit card", [.creditCard]), ("card", [.creditCard]), ("checking", [.checking]),
                                                    ("savings", [.savings]), ("cash", [.checking, .savings]), ("loan", [.loan]),
                                                    ("brokerage", [.brokerage]), ("retirement", [.retirement])]
            for (word, kind) in kinds where Self.take(word, from: &text) {
                found.formUnion(snapshot.accounts.filter { kind.contains($0.kind) && $0.isActive }.map(\.id))
                if found.isEmpty { text += word + " " }
            }
        }
        if !found.isEmpty { text = text.replacingOccurrences(of: " accounts? ", with: " ", options: .regularExpression) }
        return found.isEmpty ? nil : found
    }

    func merchantText(matching phrase: String) -> String? {
        for merchant in snapshot.transactions.map(\.merchant) {
            guard (" " + Self.normalize(merchant) + " ").contains(" \(phrase) ") else { continue }
            // Return the ledger's own spelling when punctuation differs, such as “Trader Joe's”.
            return merchant.localizedCaseInsensitiveContains(phrase)
                ? String(merchant[merchant.range(of: phrase, options: .caseInsensitive)!]) : merchant
        }
        return nil
    }

    // MARK: Model plans

    enum PlanError: Error { case invalid }

    static let toolGuide = """
        Prefer a tool. Shepherd calculates it with the same rules as the dashboard. Return JSON such as
        {"tool":"spending","period":"2026-11","category":"Groceries"}. Tools:
        overview: net worth, income, spending and runway. balances: account balances and debts. runway: how long cash lasts.
        spending: totals; optional "measure" of spending, income, surplus or savings_rate; "group_by" of merchant to rank merchants, or month for each month's total.
        compare_spending: two periods; use "period" and "compare_to". transactions: find or list; "order" of recent or largest.
        portfolio: holdings, value, returns and risk. typical: whether one month's spending was normal, against the months before it.
        Optional: "category", "merchant" and "account" text, and "period": this_month, last_month, last_30_days, this_year,
        last_12_months, all_time, YYYY, YYYY-MM or YYYY-MM-DD..YYYY-MM-DD.
        No tool calculates averages, counts or weekday patterns: write SQL for those, and otherwise only when no tool can answer. If the question needs the user's whole financial picture, return {"review":"short reason"}.
        """

    /// Added only when there are saved goals. The app reads any “what if” values from the question itself.
    var goalGuide: String? {
        let names = snapshot.goals.map(\.name).sorted().prefix(20)
        guard !names.isEmpty, let data = try? JSONEncoder().encode(Array(names)) else { return nil }
        return """
            Also: goals: progress on saved goals. goal_scenario: how likely a goal is under the person's saved assumptions; add "goal".
            Saved goals: \(String(decoding: data, as: UTF8.self))
            """
    }

    /// Added only when the message asks for a change. The app builds the preview and the user applies it.
    static let changeGuide = """
        If the user asks to change how transactions are filed, return {"propose":"category","category":"Groceries","merchant":"Safeway"}.
        Use "propose":"transfer" or "not_transfer" for transfers. Say which rows with "merchant" or "from_category", and optionally "account" and "period".
        This only prepares a preview. You cannot change anything yourself.
        """

    /// Validates a tool the model chose. Dates and filters the question states always win.
    func request(plan: [String: Any], scope: ConversationScope) throws -> FinancialToolRequest {
        func text(_ key: String) throws -> String? {
            guard let value = plan[key], !(value is NSNull) else { return nil }
            guard let string = value as? String, string.count <= 80 else { throw PlanError.invalid }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard var tool = try text("tool").flatMap(FinancialToolName.init(rawValue:)) else { throw PlanError.invalid }
        // Its amount and date must come from the question, so the model can’t start one.
        guard tool != .growth, tool != .afford else { throw PlanError.invalid }
        // The question named two periods, so an answer about one of them would be incomplete.
        if scope.isComparison, scope.period != nil, scope.previousPeriod != nil {
            guard tool == .spending || tool == .compareSpending else { throw PlanError.invalid }
            tool = .compareSpending
        }
        if LedgerArea(tool) == .goals {
            var request = FinancialToolRequest(tool: tool)
            if let name = try text("goal") {
                guard let goal = snapshot.goals.first(where: { Self.normalize($0.name) == Self.normalize(name) }) else { throw PlanError.invalid }
                request.goalID = goal.id
            } else if snapshot.goals.count == 1 { request.goalID = snapshot.goals[0].id }
            guard tool == .goals || request.goalID != nil else { throw PlanError.invalid }
            return request
        }
        var request = FinancialToolRequest(tool: tool)
        if let measure = try text("measure") {
            guard let value = FinancialToolRequest.Measure(rawValue: measure == "savings_rate" ? "savingsRate" : measure) else { throw PlanError.invalid }
            request.measure = value
        }
        // Only spending and income have a two-period calculation.
        if tool == .compareSpending, request.measure != .spending, request.measure != .income { throw PlanError.invalid }
        var groupedCategory: String?
        if let group = try text("group_by") ?? text("group") {
            // Small models sometimes put the category name here. Accept it only if the ledger has it.
            if let value = FinancialToolRequest.Grouping(rawValue: group) { request.grouping = value }
            else if let category = ledgerCategory(group) { groupedCategory = category }
            else { throw PlanError.invalid }
        }
        if let order = try text("order") {
            guard let value = FinancialToolRequest.Order(rawValue: order) else { throw PlanError.invalid }
            request.order = value
        }
        if let category = try scope.category ?? text("category") ?? groupedCategory { request.category = ledgerCategory(category) ?? category }
        request.merchant = try scope.merchant ?? text("merchant")
        if let account = try scope.accountName ?? text("account") {
            var name = " " + Self.normalize(account) + " "
            guard let ids = extractAccounts(&name) else { throw PlanError.invalid }
            request.accountIDs = ids
        }
        let period = try text("period").map(parsePeriod), baseline = try text("compare_to").map(parsePeriod)
        request.period = period; request.baseline = tool == .compareSpending ? baseline : nil
        if scope.period != nil {
            let modelPeriods = (request.period, request.baseline)
            applyPeriods(&request, scope: scope, comparing: tool == .compareSpending)
            if tool == .compareSpending, !scope.isComparison, modelPeriods.1 != nil { (request.period, request.baseline) = modelPeriods }
        }
        return request
    }

    func parsePeriod(_ text: String) throws -> LedgerDatePreset {
        switch text.lowercased() {
        case "this_month": return .currentMonthToDate
        case "last_month": return .previousMonth
        case "last_30_days": return .trailing30Days
        case "this_year": return .yearToDate
        case "last_12_months": return .trailing12Months
        case "all_time": return .allTime
        default: break
        }
        func day(_ text: Substring) -> LedgerDay? {
            let parts = text.split(separator: "-").map { Int($0) }
            guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return nil }
            return LedgerDay(year: year, month: month, day: day)
        }
        if let range = text.range(of: "..") {
            guard let start = day(text[..<range.lowerBound]), let end = day(text[range.upperBound...]), start <= end else { throw PlanError.invalid }
            return .custom(start: start, end: end)
        }
        let parts = text.split(separator: "-").map { Int($0) }
        guard let year = parts.first ?? nil, (2000...2099).contains(year) else { throw PlanError.invalid }
        if parts.count == 1 { return preset(ConversationPeriod(year: year, month: nil, label: "", startUnix: 0, endUnix: 0)) }
        guard parts.count == 2, let month = parts[1], LedgerYearMonth(year: year, month: month) != nil else { throw PlanError.invalid }
        return preset(ConversationPeriod(year: year, month: month, label: "", startUnix: 0, endUnix: 0))
    }
}
