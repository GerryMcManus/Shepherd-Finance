import Foundation

enum TurnStatus: String, Codable, Sendable {
    case completed
    case clarification
    case failed
    case cancelled
    /// Waiting for the user to allow or refuse a full review. Nothing has been answered.
    case reviewRequired
    /// A change or memory waiting for, or settled by, the user's own decision.
    case proposal
}

struct ConversationPeriod: Codable, Equatable, Sendable {
    var year: Int
    var month: Int?
    var label: String
    var startUnix: TimeInterval
    var endUnix: TimeInterval
    /// Set for ranges that are not one calendar month or year, such as the past 30 days.
    var window: LedgerDatePreset?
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
    /// The tool behind the last answer, so “And October?” repeats the same calculation.
    var lastTool: FinancialToolRequest?
    /// The month the last answer pointed at, such as the most expensive one. “Why?” means this month.
    var focus: ConversationPeriod?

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
    var evidence: [ToolEvidence] = []
    var proposalID: UUID?
    var memoryID: UUID?
    /// Set when approved memories helped word this answer.
    var memoryRevision: Int64?
    /// The steps behind an answer that took several reads.
    var investigation: Investigation?
    var wording: ReplyWording?
    /// A goal, or a change to one, suggested in this turn.
    var goalID: UUID?

    func isStale(currentRevision: Int64, goalsRevision: Int64? = nil) -> Bool {
        guard status == .completed, !(sql.isEmpty && evidence.isEmpty) else { return false }
        return ledgerRevision < currentRevision || evidence.contains { !$0.isCurrent(goalsRevision: goalsRevision) }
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
    /// Every earlier question in the thread, oldest first, including ones that never got an answer.
    var earlierQuestions: [String] = []
    /// What the chat was about before this message. “Those” in a change request means this.
    var priorScope = ConversationScope()
    /// What the last few answers were based on, newest first, so “you said November” can be checked.
    var recentEvidence: [ToolEvidence] = []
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
        guard let corrected = ConversationCue.corrected(question) else {
            return resolveStated(question: question, priorScope: priorScope, hasPriorTurns: hasPriorTurns, now: now)
        }
        var result = resolveStated(question: corrected, priorScope: priorScope, hasPriorTurns: hasPriorTurns, now: now)
        // “What did I spend in November?” “No, I meant last year” means November of last year.
        if let month = priorScope?.period?.month, let period = result.scope.period, period.month == nil, period.window == nil, period.year != priorScope?.period?.year,
           let label = monthMap.first(where: { $0.month == month })?.label {
            result.scope.period = makeMonthPeriod(year: period.year, month: month, monthName: label)
        }
        return result
    }

    private static func resolveStated(
        question: String,
        priorScope: ConversationScope?,
        hasPriorTurns: Bool,
        now: Date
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

        let explicitYear = extractYear(tokens: tokens)
        let extractedMonths = extractAllMonthPeriods(
            tokens: tokens, explicitYear: explicitYear, fallbackYear: prior.year, now: now
        )

        // 3. A complete question names its own topic. Drop filters left over from an earlier
        // one, and keep its dates only while the topic stays the same.
        let topic = detectTopic(lower)
        if let topic, !isEllipticalFollowUp(lower), !refersToPriorTurn(tokens), !isComparisonRequest(lower) {
            scope.category = nil
            scope.merchant = nil
            scope.accountName = nil
            if topic != prior.topic {
                scope.period = nil
                scope.previousPeriod = nil
                scope.year = nil
            }
        }
        if topic != nil, !refersToPriorTurn(tokens), !isEllipticalFollowUp(lower) { scope.focus = nil }

        // 4. Detect comparisons, whether they name both periods or refer back to them.
        let namedPeriods = extractedMonths.count >= 2 ? extractedMonths : relativeComparison(lower, now: now)
        if namedPeriods.count >= 2, isComparisonRequest(lower) || namesComparison(tokens, lower) {
            if let topic { scope.topic = topic }
            if let category = detectCategory(lower, tokens: tokens) { scope.category = category }
            if let accountName = detectAccount(trimmed) { scope.accountName = accountName }
            scope.isComparison = true
            scope.previousPeriod = namedPeriods[0]
            scope.period = namedPeriods[1]
            scope.year = namedPeriods[1].year
            return (scope, nil)
        }
        // “How does that compare with July?” sets the last answer's period against the one named.
        if namedPeriods.isEmpty || namedPeriods.count == 1, namesComparison(tokens, lower), refersToPriorTurn(tokens),
           let named = extractedMonths.first ?? extractRelativePeriod(lower, now: now),
           let subject = prior.focus ?? prior.period, subject.label != named.label {
            let ordered = [named, subject].sorted { $0.startUnix < $1.startUnix }
            scope.isComparison = true
            scope.previousPeriod = ordered[0]
            scope.period = ordered[1]
            scope.year = ordered[1].year
            scope.focus = nil
            return (scope, nil)
        }
        if isComparisonRequest(lower) {
            if prior.previousPeriod != nil, prior.period != nil {
                scope.isComparison = true
                return (scope, nil)
            }
            return (
                prior,
                "Which two periods or categories would you like me to compare?"
            )
        }

        scope.isComparison = false

        // 5. Extract explicit topic, category, year, and period.
        if let topic {
            scope.topic = topic
        }
        if let category = detectCategory(lower, tokens: tokens) {
            scope.category = category
        }
        if let accountName = detectAccount(trimmed) {
            scope.accountName = accountName
        }

        if let explicitYear {
            scope.year = explicitYear
        }

        let relativePeriod = extractedMonths.isEmpty ? extractRelativePeriod(lower, now: now) : nil
        let newPeriod = extractedMonths.last ?? relativePeriod

        // 6. Dangling elliptical follow-up in a fresh thread (e.g. "And October?").
        if !hasPriorTurns && prior.isEmpty && isEllipticalFollowUp(lower) && scope.topic == nil && scope.category == nil {
            let periodLabel = newPeriod?.label ?? "that period"
            return (
                prior,
                "What would you like me to check for \(periodLabel) (such as spending by category or merchant), and which year should I use?"
            )
        }

        if let newPeriod {
            if let existingPeriod = scope.period, existingPeriod.label != newPeriod.label {
                scope.previousPeriod = existingPeriod
            }
            scope.period = newPeriod
            scope.year = newPeriod.year
            scope.focus = nil
        } else if let explicitYear {
            let yearPeriod = makeYearPeriod(year: explicitYear)
            if let existingPeriod = scope.period, existingPeriod.label != yearPeriod.label {
                scope.previousPeriod = existingPeriod
            }
            scope.period = yearPeriod
            scope.focus = nil
        } else if namesOtherPeriod(tokens, lower) {
            // The question sets dates this resolver cannot express. Never answer it with old ones.
            scope.period = nil
            scope.previousPeriod = nil
            scope.year = nil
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

    private static func namesComparison(_ tokens: [String], _ lower: String) -> Bool {
        !Set(tokens).isDisjoint(with: ["compare", "compared", "versus", "vs", "difference", "between"])
    }

    /// Words that point back at an earlier answer, so its filters still apply.
    private static func refersToPriorTurn(_ tokens: [String]) -> Bool {
        !Set(tokens).isDisjoint(with: ["that", "those", "these", "them", "it", "same", "there"])
    }

    private static func namesOtherPeriod(_ tokens: [String], _ lower: String) -> Bool {
        let words: Set<String> = ["today", "yesterday", "week", "weekend", "quarter", "ever", "recent", "recently"]
        return !Set(tokens).isDisjoint(with: words) || lower.contains("all time")
            || lower.range(of: #"\b(last|past|previous) (\d+|few|two|three|six|twelve)\b"#, options: .regularExpression) != nil
    }

    private static func relativeComparison(_ lower: String, now: Date) -> [ConversationPeriod] {
        for unit in ["month", "year"] where lower.contains("this \(unit)")
            && (lower.contains("last \(unit)") || lower.contains("previous \(unit)")) {
            return ["last \(unit)", "this \(unit)"].compactMap { extractRelativePeriod($0, now: now) }
        }
        return []
    }

    /// "May I see…" and "I may…" use the verb, not the month.
    private static func isModalMay(_ tokens: [String], at index: Int) -> Bool {
        guard tokens[index] == "may" else { return false }
        let subjects: Set<String> = ["i", "we", "you", "it", "they", "he", "she", "that", "there", "who", "which"]
        let verbs: Set<String> = ["be", "have", "not", "need", "want", "also", "my"]
        let next = index + 1 < tokens.count ? tokens[index + 1] : ""
        return subjects.contains(next) || verbs.contains(next) || (index > 0 && subjects.contains(tokens[index - 1]))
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
        if lower.contains("holding") || lower.contains("portfolio") || lower.contains("investment") {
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
        for marker in ["from checking", "in checking", "checking account", "checking balance", "my checking"] where text.lowercased().contains(marker) {
            return "Checking"
        }
        for marker in ["from savings", "in savings", "savings account", "savings balance", "my savings"] where text.lowercased().contains(marker) {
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
        let currentYear = utc.component(.year, from: now)
        let currentMonth = utc.component(.month, from: now)
        var periods: [ConversationPeriod] = []
        var seenMonths: Set<Int> = []

        for (index, token) in tokens.enumerated() {
            guard let entry = monthMap.first(where: { $0.names.contains(token) }),
                  !isModalMay(tokens, at: index) else { continue }
            // Without a stated year, a month means its latest occurrence that has started.
            let latest = entry.month > currentMonth ? currentYear - 1 : currentYear
            var yearForMonth = explicitYear ?? min(fallbackYear ?? latest, latest)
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
        if let window = extractWindow(lower, now: now) { return window }
        if lower.contains("last year") || lower.contains("previous year") {
            return makeYearPeriod(year: currentYear - 1)
        }
        if lower.contains("this year") || lower.contains("year to date") {
            return makeYearPeriod(year: currentYear)
        }
        return nil
    }

    /// Matches “past 30 days”, “last six months”, “today”, “all time” and similar ranges.
    static let windowPattern = #"\b(?:last|past|previous|trailing) (\d{1,3}|two|three|four|six|twelve) (day|week|month)s?\b|\bpast (month|year)\b|\ball time\b|\bever\b|\btoday\b|\byesterday\b"#

    private static func extractWindow(_ lower: String, now: Date) -> ConversationPeriod? {
        guard let range = lower.range(of: windowPattern, options: .regularExpression) else { return nil }
        let words = lower[range].split(separator: " ").map(String.init)
        let utc = LedgerCalendar.gmt
        let today = LedgerDay(from: now, in: utc)
        let preset: LedgerDatePreset
        switch words {
        case ["all", "time"], ["ever"]: preset = .allTime
        case ["today"]: preset = .custom(start: today, end: today)
        case ["yesterday"]: preset = .custom(start: today.addingDays(-1), end: today.addingDays(-1))
        case ["past", "month"]: preset = .trailing30Days
        case ["past", "year"]: preset = .trailing12Months
        default:
            guard words.count == 3 else { return nil }
            let spelled = ["two": 2, "three": 3, "four": 4, "six": 6, "twelve": 12]
            guard let count = Int(words[1]) ?? spelled[words[1]], count > 0 else { return nil }
            if words[2].hasPrefix("month") {
                if count == 12 { preset = .trailing12Months; break }
                let tomorrow = today.addingDays(1).startOfDay(in: utc)
                guard let start = utc.date(byAdding: .month, value: -count, to: tomorrow) else { return nil }
                preset = .custom(start: LedgerDay(from: start, in: utc), end: today)
            } else {
                let days = words[2].hasPrefix("week") ? count * 7 : count
                preset = days == 30 ? .trailing30Days : .custom(start: today.addingDays(1 - days), end: today)
            }
        }
        let scope = LedgerCalendar.resolveScope(preset, asOf: now, calendar: utc)
        return ConversationPeriod(
            year: scope.endDay?.year ?? today.year, month: nil, label: scope.label,
            startUnix: scope.localStart?.timeIntervalSince1970 ?? 0,
            endUnix: (scope.localExclusiveEnd ?? today.exclusiveNextDayStart(in: utc)).timeIntervalSince1970,
            window: preset
        )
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
        now: Date = Date(),
        memoryRevision: Int64? = nil
    ) -> ConversationPromptContext {
        var context = buildPrompt(question: question, turns: turns, priorScope: priorScope, historyBudgetCharacters: historyBudgetCharacters,
                                  now: now, memoryRevision: memoryRevision)
        context.recentEvidence = Array(turns.reversed().filter { $0.status == .completed }.prefix(3).flatMap(\.evidence).prefix(6))
        return context
    }

    private static func buildPrompt(
        question: String,
        turns: [ConversationTurn],
        priorScope: ConversationScope?,
        historyBudgetCharacters: Int,
        now: Date,
        memoryRevision: Int64?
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
                trimmedTurnCount: 0,
                earlierQuestions: turns.map(\.question),
                priorScope: priorScope ?? ConversationScope()
            )
        }

        guard !usableTurns.isEmpty || !scopeSummary.isEmpty else {
            return ConversationPromptContext(
                scope: resolution.scope,
                historyBlock: "",
                scopeSummary: "",
                clarificationPrompt: nil,
                trimmedTurnCount: 0,
                earlierQuestions: turns.map(\.question),
                priorScope: priorScope ?? ConversationScope()
            )
        }

        var selectedBlocks: [String] = []
        var usedCharacters = 0
        let budget = max(120, historyBudgetCharacters)

        for turn in usableTurns.reversed() {
            // An answer shaped by a memory that has since changed must not bring it back.
            let outdated = turn.memoryRevision.map { $0 != memoryRevision } ?? false
            let answerSnippet = (outdated ? "[Left out. It used a memory that has changed.]" : turn.answer)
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
            trimmedTurnCount: trimmedCount,
            earlierQuestions: turns.map(\.question),
                priorScope: priorScope ?? ConversationScope()
        )
    }
}
