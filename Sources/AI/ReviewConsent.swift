import Foundation
import os

/// What a full review would read. Shown to the user before anything runs.
struct ReviewScope: Equatable, Sendable {
    var accountIDs: Set<UUID>
    var accountNames: [String]
    var hasLiabilities: Bool
    var hasInvestments: Bool
    var start: LedgerDay?
    var end: LedgerDay?
    /// Set when only one more area is needed, instead of the whole picture.
    var area: LedgerArea?

    init(snapshot: FinancialLedgerSnapshot, now: Date, policy: FinancialCalculationPolicy, area: LedgerArea? = nil) {
        let today = LedgerDay(from: now, in: policy.calendar)
        let accounts = snapshot.accounts.filter { account in
            snapshot.isAccountActive(account, on: today)
                && (area != .investments || account.kind == .brokerage || account.kind == .retirement)
        }
        self.area = area
        accountIDs = Set(accounts.map(\.id))
        accountNames = accounts.map(\.name).sorted()
        hasLiabilities = accounts.contains { $0.kind == .creditCard || $0.kind == .loan }
        hasInvestments = accounts.contains { $0.kind == .brokerage || $0.kind == .retirement }
        guard area == nil else { return }
        let period = LedgerCalendar.resolveScope(.trailing12Months, asOf: now, calendar: policy.calendar)
        start = period.startDay
        end = period.endDay
    }

    var reads: [String] {
        if let area { return [area.label] }
        var items = ["balances", "income and spending by category", "essential spending and cash"]
        if hasLiabilities { items.insert("cards and loans", at: 1) }
        if hasInvestments { items.append("investments") }
        return items
    }

    /// The fixed, bounded set of reads one approval covers.
    var requests: [FinancialToolRequest] {
        var items = [
            FinancialToolRequest(tool: .balances),
            FinancialToolRequest(tool: .spending, period: .trailing12Months),
            FinancialToolRequest(tool: .runway),
            FinancialToolRequest(tool: .compareSpending, period: .currentMonthToDate)
        ]
        if hasInvestments { items.insert(FinancialToolRequest(tool: .portfolio), at: 3) }
        return items
    }
}

struct ReviewRequest: Equatable, Sendable, Identifiable {
    enum Trigger: Equatable, Sendable {
        /// The question itself needs the whole picture.
        case question
        /// A custom query reached past what an ordinary question may read.
        case query
        /// An investigation needs one more area. The findings so far are already shown.
        case step
    }
    static let lifetime: TimeInterval = 600

    var id = UUID()
    var question: String
    var reason: String
    var trigger: Trigger
    var scope: ReviewScope
    /// The read an investigation stopped at.
    var step: FinancialToolRequest?
    var createdAt: Date
    var expiresAt: Date { createdAt.addingTimeInterval(Self.lifetime) }
}

enum ReviewDenial: LocalizedError, Equatable {
    case notApproved, expired, scopeChanged

    var errorDescription: String? {
        switch self {
        case .notApproved: "A full review needs your approval first."
        case .expired: "Your approval for this review expired."
        case .scopeChanged: "Your accounts or dates changed after you approved this review."
        }
    }
}

/// Holds approval for one review in memory only. It is never saved, and any other action ends it.
final class ReviewGate: Sendable {
    private struct Grant { var token: UUID; var scope: ReviewScope; var expiresAt: Date }
    private let grant = OSAllocatedUnfairLock<Grant?>(initialState: nil)
    private let clock: @Sendable () -> Date

    init(clock: @escaping @Sendable () -> Date = { Date() }) { self.clock = clock }

    /// Call only from a direct user action on the matching request.
    func approve(_ request: ReviewRequest) throws -> ReviewAuthorization {
        guard clock() < request.expiresAt else { throw ReviewDenial.expired }
        let token = UUID()
        let next = Grant(token: token, scope: request.scope, expiresAt: request.expiresAt)
        grant.withLock { $0 = next }
        return ReviewAuthorization(token: token, request: request, gate: self)
    }

    func end() { grant.withLock { $0 = nil } }

    fileprivate func check(token: UUID, scope: ReviewScope) throws {
        let now = clock()
        try grant.withLock { current in
            guard let active = current, active.token == token else { throw ReviewDenial.notApproved }
            guard now < active.expiresAt else { current = nil; throw ReviewDenial.expired }
            guard active.scope == scope else { current = nil; throw ReviewDenial.scopeChanged }
        }
    }
}

struct ReviewAuthorization: Sendable {
    fileprivate let token: UUID
    let request: ReviewRequest
    fileprivate let gate: ReviewGate

    fileprivate init(token: UUID, request: ReviewRequest, gate: ReviewGate) {
        self.token = token; self.request = request; self.gate = gate
    }

    /// Must succeed immediately before every read in the review.
    func check(scope: ReviewScope) throws { try gate.check(token: token, scope: scope) }
    func end() { gate.end() }
}

enum ReviewPolicy {
    private static let property = "Buying property depends on your cash, debts, income, spending and investments together."
    private static let retirement = "Retirement depends on your savings, investments, debts and yearly spending together."
    private static let wholePicture = "This asks for your whole financial picture."

    /// Why a question needs the whole financial picture, or nil when a targeted read is enough.
    /// Earlier questions only say what “it” means. They never carry an approval forward.
    static func reason(for question: String, after earlier: [String] = []) -> String? {
        let text = normalize(question)
        return decisionReason(text) ?? followUpReason(text, after: earlier) ?? (asksForWholePicture(text) ? wholePicture : nil)
    }

    private static func normalize(_ question: String) -> String {
        question.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// A choice being weighed, not a question about what already happened.
    private static let weighing = #"\b((can|could|should|may|would|will) (i|we)|(would|will|could|might) (?!you\b)|what if|what happens if|if (i|we)|afford\w*|affect|impact|good idea|worth it|ready to|able to|thinking (about|of)|consider(ing)?|planning (to|on)|want to)"#

    /// A home someone might take on. Everyday phrases such as “home insurance” are not one.
    private static let home = #"(house|home|property|condo|apartment|cabin|townhouse)\b(?! (depot|goods|insurance|improvements?|office|repairs?|maintenance|security|decor|supplies|warranty|spending|expenses?|costs?|category|breakdown|total|transactions|purchases|plants?)\b)"#

    private static func decisionReason(_ text: String) -> String? {
        let buying = #"\b(buy|buying|purchase|purchasing|afford|affording)\b.{0,30}\b(a|an|another|second|2nd|new|first|investment|rental|vacation)\s+(\w+\s+){0,2}"#
        let candidate = #"\b(a|an|another|second|2nd|third|new|bigger|first|investment|rental|vacation|holiday)\s+((second|2nd|third|new|bigger|first|investment|rental|vacation|holiday)\s+)?"#
        if matches(text, buying + home) || (matches(text, weighing) && matches(text, candidate + home)) { return property }
        let looksUpRecords = #"\b(show|list|find|spend|spent|pay|paid|transactions?|charges)\b"#
        if matches(text, #"\b(second|rental|investment) property\b"#), !matches(text, looksUpRecords) { return property }
        if matches(text, #"\b(can|could|when|should|ready to|able to|afford to)\b.{0,25}\bretire\b"#) { return retirement }
        return nil
    }

    private static func asksForWholePicture(_ text: String) -> Bool {
        matches(text, #"\bfull (financial )?(review|analysis|audit|picture|checkup|check-up)\b"#)
            || matches(text, #"\b(review|analy[sz]e|assess|audit|evaluate)\b.{0,20}\b(finances|financial (situation|life|picture|health)|everything|all my (money|accounts))\b"#)
            || matches(text, #"\bfinancial (health|review|checkup|check-up|plan)\b"#)
            || matches(text, #"\b(overall|entire|whole) (finances|financial (situation|life|picture|position))\b"#)
            || matches(text, #"\b(everything|all) about my (money|finances)\b"#)
    }

    /// “Would it affect my savings?” is still about the home or retirement asked about just before.
    private static func followUpReason(_ text: String, after earlier: [String]) -> String? {
        let asksToLook = #"\b(show|see|list|include|included|mean|break down|breakdown)\b"#
        guard refersBack(text), matches(text, weighing), !matches(text, asksToLook) else { return nil }
        var topic: String?
        for question in earlier.map(normalize) {
            if let reason = decisionReason(question) { topic = reason }
            else if !refersBack(question) { topic = nil }
        }
        return topic
    }

    private static func refersBack(_ text: String) -> Bool { matches(text, #"\b(it|that|this|one)\b(?! (month|week|year|quarter)\b)"#) }

    /// Blocks a typed read that would hand over most of the ledger at once.
    static func reason(for request: FinancialToolRequest, scope: LedgerDateScope) -> String? {
        guard request.tool == .transactions, request.category == nil, request.merchant == nil else { return nil }
        let days = scope.elapsedDays ?? .max
        guard days > 92 else { return nil }
        return "This would list every transaction over a long period."
    }
}
