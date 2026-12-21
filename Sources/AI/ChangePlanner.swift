import Foundation

/// A request in the user's own message to remember or change something. Reading one never writes.
enum ChangeIntent: Equatable {
    case remember(String)
    case recategorize(target: String, category: String, always: Bool, certain: Bool)
    case markTransfer(target: String, isTransfer: Bool)
    case moveMoney

    private static let lead = #"^\s*(?:(?:please|can you|could you|would you|i want to|i'd like to|i need to|let's|go ahead and|hey shepherd|shepherd)[ ,]+)*"#
    private static let certainVerbs = "re-?categori[sz]e|categori[sz]e|re-?classify|classify|re-?file|file|mark|label|tag|treat|count"
    private static let looseVerbs = "change|move|set|put|switch"
    private static let lasting = #"(?i)[ ,]*\b(from now on|going forward|in (the )?future|always|every time)\b"#

    static func parse(_ question: String, readingRules: Bool = true) -> ChangeIntent? {
        let text = question.replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        if groups(#"(?:transfer|move|send|pay|wire)\b.*(?:\$\s?\d|\b\d[\d,.]*\s+(?:dollars|bucks)\b|\bmoney\b)"#, in: text) != nil { return .moveMoney }

        if let body = groups(#"(?:remember|keep in mind|don't forget|note)(?: that|:)? (.+)$"#, in: text)?.first,
           body.range(of: #"^(?i)(when|what|how|where|which|why|who|the time|to|me|if)\b"#, options: .regularExpression) == nil {
            if readingRules, let rule = groups(#"(.+?) (?:is always|is|are|should be|counts as|goes (?:in|under)|belongs (?:in|under)) (.+)$"#, in: body), rule.count == 2,
               let category = knownName(rule[1]) {
                return .recategorize(target: rule[0], category: category, always: true, certain: false)
            }
            return .remember(body.prefix(1).uppercased() + body.dropFirst())
        }

        let always = text.range(of: lasting, options: .regularExpression) != nil
        let plain = text.replacingOccurrences(of: lasting, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // “Green Market should be labelled as Groceries” is the same request in another order.
        if let passive = groups(#"(.+?) should be (?:labell?ed|filed|categori[sz]ed|classified|marked|tagged|counted) (?:as|under) (.+)$"#, in: plain), passive.count == 2 {
            return parse("categorize \(passive[0]) as \(passive[1])\(always ? " from now on" : "")")
        }
        for (verbs, certain) in [(certainVerbs, true), (looseVerbs, false)] {
            guard let rest = groups("(?:\(verbs)) (.+)$", in: plain)?.first else { continue }
            for separator in [" as ", " to be ", " into ", " under ", " to "] {
                guard let range = rest.range(of: separator, options: [.caseInsensitive, .backwards]) else { continue }
                var target = String(rest[..<range.lowerBound])
                var value = String(rest[range.upperBound...])
                // “as Groceries in November” puts the dates after the category.
                if knownName(value) == nil, let tail = value.range(of: #"(?i) (from|in|for|during|since) .+$"#, options: .regularExpression) {
                    target += value[tail]
                    value.removeSubrange(tail)
                }
                // “as Groceries instead of Dining” names where the rows are now.
                if let old = value.range(of: #"(?i),? (instead of|not|rather than) .+$"#, options: .regularExpression), value.range(of: "(?i)^not ", options: .regularExpression) == nil {
                    target += " " + String(value[old]).replacingOccurrences(of: #"(?i)^,? (instead of|not|rather than) "#, with: "", options: .regularExpression)
                    value.removeSubrange(old)
                }
                value = value.replacingOccurrences(of: #"(?i)^(my|the|a|an) | (category|instead|too|as well|please)$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”,"))
                if let flag = value.range(of: #"(?i)^(not )?(an? )?(internal )?transfers?$"#, options: .regularExpression), flag == value.startIndex..<value.endIndex {
                    return .markTransfer(target: target, isTransfer: !value.lowercased().hasPrefix("not "))
                }
                guard !value.isEmpty, value.range(of: #"(?i)^(reviewed|paid|done|read|important|unread|well)$"#, options: .regularExpression) == nil else { return nil }
                return .recategorize(target: target, category: value, always: always, certain: certain)
            }
        }
        return nil
    }

    /// Whether the model may answer this message with a change preview.
    static func asksForChange(_ question: String) -> Bool {
        question.range(of: #"(?i)\b(re-?categori[sz]e|re-?classify|classify|categori[sz]e|re-?file|file|mark|label|tag|move|change|set|put|treat|fix)\b"#, options: .regularExpression) != nil
    }

    private static func knownName(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespaces)
        return FinancialCalculationPolicy.defaultCategoryRoles[TransactionClassifier.normalizedKey(name)] == nil ? nil : name
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: lead + pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}

/// Turns a request into the exact rows it would change. It only reads a snapshot.
struct ChangePlanner {
    static let rowLimit = 500
    static let commonCategories = [
        "Income", "Refund", "Rent", "Mortgage", "Groceries", "Utilities", "Insurance", "Healthcare",
        "Transport", "Gas", "Phone", "Internet", "Childcare", "Taxes", "Dining", "Shopping",
        "Entertainment", "Subscriptions", "Travel", "Gifts", "Fees", "Transfer",
        "Credit Card Payment", "Loan Principal", "Investments"
    ]

    enum Plan { case proposal(ChangeProposal), message(String), unclear(String) }

    let read: LedgerSnapshotRead
    let policy: FinancialCalculationPolicy
    let now: Date
    private var snapshot: FinancialLedgerSnapshot { read.snapshot }
    private var roles: [String: (label: String, role: CategoryRole)] {
        TransactionClassifier.mergedCategoryRoles(policy: policy, records: snapshot.categories)
    }

    /// Whole-word match, ignoring case and punctuation.
    static func names(_ merchant: String, _ phrase: String) -> Bool {
        let phrase = QuestionRouter.normalize(phrase)
        return !phrase.isEmpty && " \(QuestionRouter.normalize(merchant)) ".contains(" \(phrase) ")
    }

    /// The spelling already in use, so “grocery” becomes Groceries.
    func categoryLabel(_ name: String) -> String {
        let label = TransactionClassifier.canonicalLabel(name)
        let used = snapshot.transactions.compactMap(\.category) + snapshot.categories.map(\.name) + Self.commonCategories
        return used.first { QuestionRouter.stems($0) == QuestionRouter.stems(label) }.map(TransactionClassifier.canonicalLabel)
            ?? label.prefix(1).uppercased() + label.dropFirst()
    }

    func hasMeaning(_ category: String) -> Bool { roles[TransactionClassifier.normalizedKey(category)] != nil }

    func plan(_ change: LedgerChange, selecting selection: ChangeSelection, source: ChangeProposal.Source = .chat, threadID: UUID? = nil) -> Plan {
        let scope = selection.start.flatMap { start in
            selection.end.map { LedgerCalendar.resolveScope(.custom(start: start, end: $0), asOf: now, calendar: policy.calendar) }
        }
        let from = selection.category.map(TransactionClassifier.normalizedKey)
        let found = snapshot.transactions.filter { row in
            if let merchant = selection.merchant, !Self.names(row.merchant, merchant) { return false }
            if let from, row.category.map(TransactionClassifier.normalizedKey) != from { return false }
            if selection.uncategorizedOnly, row.category != nil { return false }
            if let moneyIn = selection.moneyIn, (row.amount > 0) != moneyIn { return false }
            if let accounts = selection.accountIDs, !accounts.contains(row.accountID) { return false }
            if let scope { return LedgerCalendar.contains(date: row.postedAt, in: scope, interpretation: policy.dateInterpretation, calendar: policy.calendar) }
            return true
        }
        guard !found.isEmpty else { return .unclear("I couldn’t find any transactions like that (\(describe(selection))). Nothing was changed.") }
        return plan(change, rows: found, selection: selection, source: source, threadID: threadID)
    }

    func plan(_ change: LedgerChange, rows found: [Transaction], selection: ChangeSelection?, source: ChangeProposal.Source,
              threadID: UUID? = nil) -> Plan {
        var notes: [String] = []
        var rows = found
        if case .transfer = change {
            let matched = Set(snapshot.transferCandidates.filter { $0.status == .approved }.flatMap(\.legIDs))
            let kept = rows.filter { !matched.contains($0.id) }
            if kept.count < rows.count {
                notes.append("\(Self.count(rows.count - kept.count)) belong to a match approved in Reconcile, so they stay as they are. Undo the match there to change them.")
            }
            rows = kept
        }
        let changed = rows.filter { LedgerRowState($0) != LedgerRowState($0).applying(change) }
        if changed.count < rows.count { notes.append("\(Self.count(rows.count - changed.count)) already set this way.") }
        guard !changed.isEmpty else { return .message((["Nothing needs to change."] + notes).joined(separator: " ")) }
        guard changed.count <= Self.rowLimit else {
            return .unclear("That covers \(changed.count) transactions, and I can preview up to \(Self.rowLimit) at once. Which month or account should I start with?")
        }

        let accounts = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var proposal = ChangeProposal(
            change: change, selection: selection,
            rows: changed.sorted { ($1.postedAt, $0.merchant, $0.id.uuidString) < ($0.postedAt, $1.merchant, $1.id.uuidString) }
                .map { ProposedRow($0, account: accounts[$0.accountID] ?? "Unknown account") },
            notes: notes, revision: read.revision, source: source, threadID: threadID, createdAt: now
        )
        if case .transfer(false) = change {
            let filed = changed.filter { row in
                if case .transfer? = row.category.flatMap({ roles[TransactionClassifier.normalizedKey($0)]?.role }) { return true }
                return false
            }
            if !filed.isEmpty { proposal.notes.append("\(Self.count(filed.count)) are also filed under a transfer category, so they still won’t count as spending or income until that changes.") }
        }
        if case .category(let name?) = change, !hasMeaning(name) {
            proposal.needsGroup = true
            proposal.suggestedGroup = CategoryGroup.suggested(for: name, moneyIn: changed.allSatisfy { $0.amount > 0 }, roles: roles)
            for group in CategoryGroup.allCases { proposal.impacts[group.rawValue] = impact(of: change, on: changed, group: group) }
        } else {
            proposal.impacts[""] = impact(of: change, on: changed, group: nil)
        }
        return .proposal(proposal)
    }

    /// Rebuilds a preview from its saved request, never from the model.
    func updated(_ old: ChangeProposal) -> Plan {
        guard let selection = old.selection else {
            let ids = Set(old.rows.map(\.id))
            return plan(old.change, rows: snapshot.transactions.filter { ids.contains($0.id) }, selection: nil, source: old.source, threadID: old.threadID)
        }
        return plan(old.change, selecting: selection, source: old.source, threadID: old.threadID)
    }

    /// Known categories the user can pick without saying how they count.
    var knownCategories: [String] {
        var seen = Set<String>()
        return (Self.commonCategories + snapshot.categories.map(\.name) + snapshot.transactions.filter { !$0.needsReview }.compactMap(\.category))
            .filter { hasMeaning($0) && seen.insert(TransactionClassifier.normalizedKey($0)).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func role(of category: String) -> CategoryRole? { roles[TransactionClassifier.normalizedKey(category)]?.role }

    /// A change the user checked in the review list.
    func reviewed(_ category: String, rows: [Transaction]) -> ChangeProposal {
        let accounts = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return ChangeProposal(
            change: .category(category), rows: rows.sorted { $0.postedAt > $1.postedAt }.map { ProposedRow($0, account: accounts[$0.accountID] ?? "Unknown account") },
            impacts: ["": impact(of: .category(category), on: rows, group: nil)], needsGroup: !hasMeaning(category),
            revision: read.revision, source: .review, createdAt: now)
    }

    /// What filing all of these at once does to spending and income.
    func effect(of categories: [UUID: String]) -> [String] {
        let rows = snapshot.transactions.filter { categories[$0.id] != nil }
        return totals(for: rows, in: snapshot) { row in
            row.category = categories[row.id]; row.needsReview = false
        }
    }

    // MARK: Impact

    private func impact(of change: LedgerChange, on rows: [Transaction], group: CategoryGroup?) -> [String] {
        var after = snapshot
        if case .category(let name?) = change, let group { after.categories.append(LedgerCategoryRecord(name: name, parentGroup: group.rawValue)) }
        var result = totals(for: rows, in: after) { row in
            let state = LedgerRowState(row).applying(change)
            row.category = state.category; row.needsReview = state.needsReview; row.isTransfer = state.isTransfer
        }
        if case .category(let name?) = change {
            let role = TransactionClassifier.mergedCategoryRoles(policy: policy, records: after.categories)[TransactionClassifier.normalizedKey(name)]?.role
            let deposits = rows.filter { $0.amount > 0 }.count
            if case .expense? = role, deposits > 0 {
                result.append("\(Self.count(deposits)) \(deposits == 1 ? "is" : "are") money coming in, so \(deposits == 1 ? "it counts" : "they count") as a refund and lower\(deposits == 1 ? "s" : "") your spending.")
            }
        }
        return result
    }

    /// Compares totals over the days these rows cover, before and after the edit.
    private func totals(for rows: [Transaction], in base: FinancialLedgerSnapshot, edit: (inout Transaction) -> Void) -> [String] {
        let days = rows.map { LedgerCalendar.ledgerDay(for: $0.postedAt, interpretation: policy.dateInterpretation, calendar: policy.calendar) }
        guard let start = days.min(), let end = days.max() else { return [] }
        let ids = Set(rows.map(\.id))
        var after = base
        after.transactions = base.transactions.map { row in
            guard ids.contains(row.id) else { return row }
            var next = row
            edit(&next)
            return next
        }
        // The range covers whole past days, so today never trims a row the change includes.
        let scope = LedgerCalendar.resolveScope(.custom(start: start, end: end), asOf: max(now, end.startOfDay(in: policy.calendar)), calendar: policy.calendar)
        func flow(_ snapshot: FinancialLedgerSnapshot) -> CashFlowCurrencyResult? {
            CashFlowCalculator.calculate(snapshot: snapshot, scope: scope, asOf: now, policy: policy, includeComparison: false).singleCurrencyResult
        }
        guard let old = flow(snapshot), let new = flow(after) else { return ["The effect on totals isn’t available for mixed or unknown currencies."] }
        let code = new.currency.description
        func line(_ name: String, _ before: Decimal, _ after: Decimal) -> String? {
            before == after ? nil : "\(name) goes from \(ToolFormat.money(before, code)) to \(ToolFormat.money(after, code))."
        }
        let lines = [line("Spending", old.netExpenses, new.netExpenses), line("Income", old.income, new.income)].compactMap { $0 }
        let range = start == end ? "On \(Self.name(start))" : "From \(Self.name(start)) to \(Self.name(end))"
        return lines.isEmpty ? ["Total spending and income stay the same."] : ["\(range): " + lines.joined(separator: " ")]
    }

    private static func name(_ day: LedgerDay) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = .gmt
        return day.startOfDay(in: LedgerCalendar.gmt).formatted(style)
    }

    private static func count(_ value: Int) -> String { "\(value) transaction\(value == 1 ? "" : "s")" }

    private func describe(_ selection: ChangeSelection) -> String {
        var parts: [String] = []
        if let merchant = selection.merchant { parts.append(merchant) }
        if let category = selection.category { parts.append("filed under \(category)") }
        if selection.uncategorizedOnly { parts.append("without a category") }
        if let ids = selection.accountIDs { parts.append(ToolFormat.list(snapshot.accounts.filter { ids.contains($0.id) }.map(\.name).sorted())) }
        parts.append(selection.period.lowercased() == "all dates" ? "all dates" : selection.period)
        return parts.joined(separator: ", ")
    }
}

extension QuestionRouter {
    enum Selected { case rows(ChangeSelection), unclear(String) }

    /// Reads which rows a change names. Every word must be understood, because a guess would edit the wrong rows.
    func selection(for target: String, scope: ConversationScope) -> Selected {
        var selection = ChangeSelection()
        let lower = target.lowercased()
        var text = " " + Self.normalize(target) + " "
        let words = Set(text.split(separator: " ").map(String.init))

        // A merchant's own name can contain a month, an account type or the word “payment”.
        let whole = text.trimmingCharacters(in: .whitespaces)
        if let merchant = merchantText(matching: whole), spendingCategories.allSatisfy({ Self.stems($0) != Self.stems(whole) }) {
            selection.merchant = merchant
            return .rows(selection)
        }

        let datesHelp = "Name one month, or a range such as the past 30 days."
        if !words.isDisjoint(with: ["since", "before", "after", "until", "between", "through", "except"]) { return .unclear("I can’t read those dates safely. " + datesHelp) }
        let monthNames = #"\b(jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sept?(ember)?|oct(ober)?|nov(ember)?|dec(ember)?)\b"#
        let months = lower.ranges(of: try! Regex(monthNames)).count
        if months > 1 { return .unclear("Choose one month at a time. Which should I start with?") }
        let period = statedPeriod(in: target)
        let dateWords: Set<String> = ["today", "yesterday", "week", "weeks", "weekend", "quarter", "day", "days", "month", "months", "year", "years", "last", "past", "previous"]
        if period == nil, months == 1 || !words.isDisjoint(with: dateWords) { return .unclear("I can’t read those dates safely. " + datesHelp) }
        if let period { use(preset(period), label: period.label, in: &selection) }
        text = text.replacingOccurrences(of: ConversationScopeResolver.windowPattern, with: " ", options: .regularExpression)

        let refersBack = !words.isDisjoint(with: ["those", "these", "them", "it", "that"])
        if !words.isDisjoint(with: ["uncategorized", "uncategorised", "unreviewed", "unfiled"]) { selection.uncategorizedOnly = true }
        if !words.isDisjoint(with: ["deposit", "deposits"]) { selection.moneyIn = true }
        let noise: Set<String> = ["transaction", "transactions", "purchase", "purchases", "charge", "charges", "payment", "payments", "row", "rows", "item", "items",
                                  "expense", "expenses", "spending", "deposit", "deposits", "category", "categories", "uncategorized", "uncategorised", "unreviewed",
                                  "unfiled", "every", "any", "each", "stuff", "ones", "one", "using", "under", "filed", "currently"]
        text = " " + Self.leftovers(text, allowing: noise).joined(separator: " ") + " "
        let phrase = text.trimmingCharacters(in: .whitespaces)

        if !phrase.isEmpty, spendingCategories.allSatisfy({ Self.stems($0) != Self.stems(phrase) }), let merchant = merchantText(matching: phrase) {
            selection.merchant = merchant
        } else {
            selection.category = extractCategory(&text)
            selection.accountIDs = extractAccounts(&text)
            let rest = text.trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                guard let merchant = merchantText(matching: rest) else { return .unclear("I couldn’t find “\(rest)” in your transactions. Which merchant or category do you mean?") }
                selection.merchant = merchant
            }
        }
        // “Those” means what the last answer showed, with the same dates and accounts.
        if refersBack, selection.merchant == nil, selection.category == nil {
            selection.merchant = scope.merchant ?? scope.lastTool?.merchant
            selection.category = (scope.category ?? scope.lastTool?.category).map { ledgerCategory($0) ?? $0 }
            selection.accountIDs = selection.accountIDs ?? scope.lastTool?.accountIDs
            if period == nil, let last = scope.lastTool?.period { use(last, label: nil, in: &selection) }
        }
        guard selection.merchant != nil || selection.category != nil else { return .unclear("Which merchant or category should I change?") }
        return .rows(selection)
    }

    /// Validates a change the model described. The new category must be in the user's own words.
    func change(plan: [String: Any], question: String, planner: ChangePlanner) throws -> (LedgerChange, ChangeSelection) {
        func text(_ key: String) throws -> String? {
            guard let value = plan[key], !(value is NSNull) else { return nil }
            guard let string = value as? String, string.count <= 80 else { throw PlanError.invalid }
            let trimmed = TransactionClassifier.canonicalLabel(string)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard ChangeIntent.asksForChange(question) else { throw PlanError.invalid }
        let change: LedgerChange
        switch try text("propose") {
        case "category":
            guard let name = try text("category"), name.count <= 40 else { throw PlanError.invalid }
            let asked = Self.stems(question), wanted = Self.stems(name)
            guard !wanted.isEmpty, wanted.allSatisfy(asked.contains) else { throw PlanError.invalid }
            change = .category(planner.categoryLabel(name))
        case "transfer": change = .transfer(true)
        case "not_transfer": change = .transfer(false)
        default: throw PlanError.invalid
        }
        var selection = ChangeSelection()
        if let merchant = try text("merchant") {
            guard let known = merchantText(matching: Self.normalize(merchant)) else { throw PlanError.invalid }
            selection.merchant = known
        }
        if let category = try text("from_category") {
            guard let known = ledgerCategory(category) else { throw PlanError.invalid }
            selection.category = known
        }
        if let account = try text("account") {
            var name = " " + Self.normalize(account) + " "
            guard let ids = extractAccounts(&name) else { throw PlanError.invalid }
            selection.accountIDs = ids
        }
        if let period = statedPeriod(in: question) { use(preset(period), label: period.label, in: &selection) }
        else if let period = try text("period") { use(try parsePeriod(period), label: nil, in: &selection) }
        guard selection.merchant != nil || selection.category != nil else { throw PlanError.invalid }
        return (change, selection)
    }

    /// Only dates in these words count, never ones left over from an earlier question.
    private func statedPeriod(in text: String) -> ConversationPeriod? {
        ConversationScopeResolver.resolve(question: text, priorScope: nil, hasPriorTurns: true,
                                          now: LedgerDay(from: now, in: policy.calendar).startOfDay(in: LedgerCalendar.gmt)).scope.period
    }

    /// Fixes relative dates now, so updating a preview tomorrow doesn't move them.
    private func use(_ preset: LedgerDatePreset, label: String?, in selection: inout ChangeSelection) {
        let bounds = snapshot.dataDayBounds(policy: policy)
        let range = LedgerCalendar.resolveScope(preset, asOf: now, calendar: policy.calendar, earliestDataDay: bounds.earliest, latestDataDay: bounds.latest)
        guard preset != .allTime, let start = range.startDay, let end = range.endDay else { return }
        selection.start = start; selection.end = end
        selection.period = label ?? range.label
    }
}
