import Foundation

enum TurnStatus: String, Codable, Sendable {
    case completed
    case clarification
    case failed
    case cancelled
}

struct ConversationPeriod: Codable, Equatable, Sendable {
    var year: Int
    var month: Int?
    var label: String
    var startUnix: TimeInterval
    var endUnix: TimeInterval
}

struct ConversationScope: Codable, Equatable, Sendable {
    var topic: String?
    var category: String?
    var merchant: String?
    var accountName: String?
    var year: Int?
    var period: ConversationPeriod?
    var previousPeriod: ConversationPeriod?
    var isComparison: Bool = false
    var clarificationPendingFor: String?
    var constraints: [String] = []

    var isEmpty: Bool {
        topic == nil && category == nil && merchant == nil && accountName == nil
            && year == nil && period == nil && previousPeriod == nil
            && !isComparison && clarificationPendingFor == nil && constraints.isEmpty
    }

    var summaryLines: [String] {
        var lines: [String] = []
        if let topic { lines.append("Topic: \(topic)") }
        if let category { lines.append("Category: \(category)") }
        if let merchant { lines.append("Merchant: \(merchant)") }
        if let accountName { lines.append("Account: \(accountName)") }
        if isComparison, let first = previousPeriod, let second = period {
            lines.append("Compare periods: \(first.label) (postedAt >= \(Int(first.startUnix)) AND postedAt < \(Int(first.endUnix))) vs \(second.label) (postedAt >= \(Int(second.startUnix)) AND postedAt < \(Int(second.endUnix)))")
        } else if let period {
            lines.append("Period: \(period.label) (postedAt >= \(Int(period.startUnix)) AND postedAt < \(Int(period.endUnix)))")
            if let previousPeriod {
                lines.append("Prior period in thread: \(previousPeriod.label) (postedAt >= \(Int(previousPeriod.startUnix)) AND postedAt < \(Int(previousPeriod.endUnix)))")
            }
        } else if let year {
            lines.append("Year: \(year)")
        }
        if !constraints.isEmpty {
            lines.append("User constraints: \(constraints.joined(separator: "; "))")
        }
        return lines
    }
}

struct ConversationTurn: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var threadID: UUID
    var sequence: Int
    var question: String
    var answer: String
    var status: TurnStatus
    var model: String
    var mode: AnalystMode
    var sql: String
    var rows: [[String: String]]
    var truncated: Bool
    var scope: ConversationScope?
    var ledgerRevision: Int64
    var elapsedMilliseconds: Int?
    var createdAt: Date
    var updatedAt: Date

    func isStale(currentRevision: Int64) -> Bool {
        status == .completed && !sql.isEmpty && ledgerRevision < currentRevision
    }
}

struct ConversationThread: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var scope: ConversationScope?
    var lastTurnPreview: String = ""
    var turnCount: Int = 0

    static func defaultTitle(from question: String) -> String {
        let collapsed = question
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "New conversation" }
        if collapsed.count <= 48 { return collapsed }
        return String(collapsed.prefix(45)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

protocol ConversationStore: Sendable {
    func fetchLedgerRevision() async throws -> Int64
    func fetchConversationThreads(matching query: String) async throws -> [ConversationThread]
    func fetchConversationTurns(threadID: UUID) async throws -> [ConversationTurn]
    func saveConversationThread(_ thread: ConversationThread) async throws
    func saveConversationTurn(_ turn: ConversationTurn) async throws
    func renameConversationThread(id: UUID, title: String) async throws
    func deleteConversationThread(id: UUID) async throws
}

struct ConversationPromptContext: Equatable, Sendable {
    var scope: ConversationScope
    var historyBlock: String
    var scopeSummary: String
    var clarificationPrompt: String?
    var trimmedTurnCount: Int
}

enum ConversationScopeResolver {
    private static let monthMap: [(names: [String], month: Int, label: String)] = [
        (["january", "jan"], 1, "January"),
        (["february", "feb"], 2, "February"),
        (["march", "mar"], 3, "March"),
        (["april", "apr"], 4, "April"),
        (["may"], 5, "May"),
        (["june", "jun"], 6, "June"),
        (["july", "jul"], 7, "July"),
        (["august", "aug"], 8, "August"),
        (["september", "sept", "sep"], 9, "September"),
        (["october", "oct"], 10, "October"),
        (["november", "nov"], 11, "November"),
        (["december", "dec"], 12, "December"),
    ]

    private static let knownCategories = [
        "groceries", "grocery", "dining", "restaurants", "utilities", "gas", "fuel",
        "transport", "transportation", "rent", "housing", "travel", "shopping",
        "subscriptions", "healthcare", "medical", "entertainment", "insurance", "coffee"
    ]

    static func resolve(
        question: String,
        priorScope: ConversationScope?,
        hasPriorTurns: Bool,
        now: Date = Date()
    ) -> (scope: ConversationScope, clarification: String?) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let tokens = tokenize(lower)
        let prior = priorScope ?? ConversationScope()

        // 1. Check affordability / underspecified purchase before running SQL.
        if isAffordabilityQuestion(lower) {
            let hasBudgetDetails = containsCurrencyOrNumber(trimmed)
                || lower.contains("month") || lower.contains("week") || lower.contains("year")
                || lower.contains("from ") || lower.contains("checking") || lower.contains("savings")
            if !hasBudgetDetails {
                var pending = prior
                pending.clarificationPendingFor = "affordability"
                return (
                    pending,
                    "Before I check what you can afford, what purchase or amount are you considering, over what timeframe, and which accounts or spending constraints should I include?"
                )
            }
        }

        // 2. If answering an affordability clarification, keep the constraints and clear pending flag.
        var scope = prior
        if prior.clarificationPendingFor == "affordability" {
            scope.clarificationPendingFor = nil
            scope.constraints.append(trimmed)
        }

        // 3. Detect comparison follow-ups ("Compare those", "Compare them", etc.).
        if isComparisonRequest(lower) {
            if let first = prior.previousPeriod, let second = prior.period {
                scope.isComparison = true
                scope.previousPeriod = first
                scope.period = second
                return (scope, nil)
            }
            let explicitPeriods = extractAllMonthPeriods(tokens: tokens, explicitYear: extractYear(tokens: tokens), fallbackYear: prior.year, now: now)
            if explicitPeriods.count >= 2 {
                scope.isComparison = true
                scope.previousPeriod = explicitPeriods[0]
                scope.period = explicitPeriods[1]
                scope.year = explicitPeriods[1].year
                return (scope, nil)
            }
            return (
                prior,
                "Which two periods or categories would you like me to compare?"
            )
        }

        scope.isComparison = false

        // 4. Extract explicit topic, category, year, and period.
        if let topic = detectTopic(lower) {
            scope.topic = topic
        }
        if let category = detectCategory(lower, tokens: tokens) {
            scope.category = category
        }
        if let accountName = detectAccount(trimmed) {
            scope.accountName = accountName
        }

        let explicitYear = extractYear(tokens: tokens)
        if let explicitYear {
            scope.year = explicitYear
        }

        let extractedMonths = extractAllMonthPeriods(
            tokens: tokens,
            explicitYear: explicitYear,
            fallbackYear: prior.year,
            now: now
        )
        let relativePeriod = extractedMonths.isEmpty ? extractRelativePeriod(lower, now: now) : nil
        let newPeriod = extractedMonths.last ?? relativePeriod

        // 5. Dangling elliptical follow-up in a fresh thread (e.g. "And October?").
        if !hasPriorTurns && prior.isEmpty && isEllipticalFollowUp(lower) && scope.topic == nil && scope.category == nil {
            let periodLabel = newPeriod?.label ?? "that period"
            return (
                prior,
                "What would you like me to check for \(periodLabel) (such as spending by category or merchant), and which year should I use?"
            )
        }

        if let newPeriod {
            if let existingPeriod = prior.period, existingPeriod.label != newPeriod.label {
                scope.previousPeriod = existingPeriod
            }
            scope.period = newPeriod
            scope.year = newPeriod.year
        } else if let explicitYear {
            let yearPeriod = makeYearPeriod(year: explicitYear)
            if let existingPeriod = prior.period, existingPeriod.label != yearPeriod.label {
                scope.previousPeriod = existingPeriod
            }
            scope.period = yearPeriod
        }

        return (scope, nil)
    }

    private static func tokenize(_ lower: String) -> [String] {
        lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func isAffordabilityQuestion(_ lower: String) -> Bool {
        lower.contains("can i afford") || lower.contains("could i afford")
            || lower.contains("can i buy") || lower.contains("how much can i spend")
    }

    private static func containsCurrencyOrNumber(_ text: String) -> Bool {
        text.contains("$") || text.rangeOfCharacter(from: .decimalDigits) != nil
    }

    private static func isComparisonRequest(_ lower: String) -> Bool {
        let phrases = ["compare those", "compare them", "compare both", "compare the two", "how do those compare", "how do they compare", "difference between those"]
        return phrases.contains(where: { lower.contains($0) })
    }

    private static func isEllipticalFollowUp(_ lower: String) -> Bool {
        if lower.hasPrefix("and ") || lower.hasPrefix("what about ") || lower.hasPrefix("how about ") {
            return true
        }
        let words = tokenize(lower)
        return words.count <= 2 && monthMap.contains(where: { entry in words.contains(where: { entry.names.contains($0) }) })
    }

    private static func detectTopic(_ lower: String) -> String? {
        if lower.contains("spend") || lower.contains("spent") || lower.contains("spending") || lower.contains("expense") {
            return "spending"
        }
        if lower.contains("income") || lower.contains("earn") || lower.contains("salary") {
            return "income"
        }
        if lower.contains("balance") || lower.contains("net worth") {
            return "balances"
        }
        if lower.contains("holding") || lower.contains("portfolio") {
            return "holdings"
        }
        return nil
    }

    private static func detectCategory(_ lower: String, tokens: [String]) -> String? {
        for candidate in knownCategories where tokens.contains(candidate) {
            return candidate == "grocery" ? "groceries" : candidate
        }
        return nil
    }

    private static func detectAccount(_ text: String) -> String? {
        for marker in ["from checking", "in checking", "checking account"] where text.lowercased().contains(marker) {
            return "Checking"
        }
        for marker in ["from savings", "in savings", "savings account"] where text.lowercased().contains(marker) {
            return "Savings"
        }
        return nil
    }

    private static func extractYear(tokens: [String]) -> Int? {
        for token in tokens {
            if token.count == 4, let year = Int(token), (2000...2099).contains(year) {
                return year
            }
        }
        return nil
    }

    private static func extractAllMonthPeriods(
        tokens: [String],
        explicitYear: Int?,
        fallbackYear: Int?,
        now: Date
    ) -> [ConversationPeriod] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let defaultYear = explicitYear ?? fallbackYear ?? utc.component(.year, from: now)
        var periods: [ConversationPeriod] = []
        var seenMonths: Set<Int> = []

        for (index, token) in tokens.enumerated() {
            guard let entry = monthMap.first(where: { $0.names.contains(token) }) else { continue }
            var yearForMonth = defaultYear
            if index + 1 < tokens.count, tokens[index + 1].count == 4,
               let nextYear = Int(tokens[index + 1]), (2000...2099).contains(nextYear) {
                yearForMonth = nextYear
            }
            if seenMonths.insert(entry.month * 10000 + yearForMonth).inserted,
               let period = makeMonthPeriod(year: yearForMonth, month: entry.month, monthName: entry.label) {
                periods.append(period)
            }
        }
        return periods
    }

    private static func extractRelativePeriod(_ lower: String, now: Date) -> ConversationPeriod? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let currentYear = utc.component(.year, from: now)
        let currentMonth = utc.component(.month, from: now)
        if lower.contains("this month") {
            let label = monthMap.first(where: { $0.month == currentMonth })?.label ?? "Month \(currentMonth)"
            return makeMonthPeriod(year: currentYear, month: currentMonth, monthName: label)
        }
        if lower.contains("last month") || lower.contains("previous month") {
            guard let previousDate = utc.date(byAdding: .month, value: -1, to: now) else { return nil }
            let year = utc.component(.year, from: previousDate)
            let month = utc.component(.month, from: previousDate)
            let label = monthMap.first(where: { $0.month == month })?.label ?? "Month \(month)"
            return makeMonthPeriod(year: year, month: month, monthName: label)
        }
        if lower.contains("this year") {
            return makeYearPeriod(year: currentYear)
        }
        return nil
    }

    static func makeMonthPeriod(year: Int, month: Int, monthName: String) -> ConversationPeriod? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let start = utc.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = utc.date(byAdding: .month, value: 1, to: start) else { return nil }
        return ConversationPeriod(
            year: year,
            month: month,
            label: "\(monthName) \(year)",
            startUnix: start.timeIntervalSince1970,
            endUnix: end.timeIntervalSince1970
        )
    }

    private static func makeYearPeriod(year: Int) -> ConversationPeriod {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let start = utc.date(from: DateComponents(year: year, month: 1, day: 1))!
        let end = utc.date(from: DateComponents(year: year + 1, month: 1, day: 1))!
        return ConversationPeriod(
            year: year,
            month: nil,
            label: "\(year)",
            startUnix: start.timeIntervalSince1970,
            endUnix: end.timeIntervalSince1970
        )
    }
}

enum ConversationContextBuilder {
    static func defaultHistoryBudget(contextTokens: Int) -> Int {
        min(max(400, contextTokens * 2), 12_000)
    }

    static func build(
        question: String,
        turns: [ConversationTurn],
        priorScope: ConversationScope?,
        historyBudgetCharacters: Int,
        now: Date = Date()
    ) -> ConversationPromptContext {
        let usableTurns = turns.filter { $0.status == .completed || $0.status == .clarification }
        let resolution = ConversationScopeResolver.resolve(
            question: question,
            priorScope: priorScope,
            hasPriorTurns: !usableTurns.isEmpty,
            now: now
        )

        let scopeSummary = resolution.scope.summaryLines.joined(separator: "\n")
        if let clarification = resolution.clarification {
            return ConversationPromptContext(
                scope: resolution.scope,
                historyBlock: "",
                scopeSummary: scopeSummary,
                clarificationPrompt: clarification,
                trimmedTurnCount: 0
            )
        }

        guard !usableTurns.isEmpty || !scopeSummary.isEmpty else {
            return ConversationPromptContext(
                scope: resolution.scope,
                historyBlock: "",
                scopeSummary: "",
                clarificationPrompt: nil,
                trimmedTurnCount: 0
            )
        }

        var selectedBlocks: [String] = []
        var usedCharacters = 0
        let budget = max(120, historyBudgetCharacters)

        for turn in usableTurns.reversed() {
            let answerSnippet = turn.answer
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clippedAnswer = answerSnippet.count > 360
                ? String(answerSnippet.prefix(357)) + "…"
                : answerSnippet
            var entry = "Turn \(turn.sequence + 1) User: \(turn.question)\nTurn \(turn.sequence + 1) Assistant: \(clippedAnswer)"
            if !turn.sql.isEmpty {
                entry += "\nTurn \(turn.sequence + 1) SQL: \(turn.sql)"
            }
            if !selectedBlocks.isEmpty && usedCharacters + entry.count + 1 > budget {
                break
            }
            if selectedBlocks.isEmpty && entry.count > budget {
                entry = String(entry.prefix(budget))
            }
            selectedBlocks.append(entry)
            usedCharacters += entry.count + 1
        }

        let keptCount = selectedBlocks.count
        let trimmedCount = max(0, usableTurns.count - keptCount)
        var sections: [String] = []
        if trimmedCount > 0 {
            sections.append("[\(trimmedCount) earlier turn(s) in this thread omitted for context budget; active scope preserved below.]")
        }
        if !selectedBlocks.isEmpty {
            sections.append(selectedBlocks.reversed().joined(separator: "\n"))
        }
        if !scopeSummary.isEmpty {
            sections.append("Resolved scope for current turn:\n\(scopeSummary)")
        }

        return ConversationPromptContext(
            scope: resolution.scope,
            historyBlock: sections.joined(separator: "\n\n"),
            scopeSummary: scopeSummary,
            clarificationPrompt: nil,
            trimmedTurnCount: trimmedCount
        )
    }
}
