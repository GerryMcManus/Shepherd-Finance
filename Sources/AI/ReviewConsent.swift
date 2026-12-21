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

    init(snapshot: FinancialLedgerSnapshot, now: Date, policy: FinancialCalculationPolicy) {
        let today = LedgerDay(from: now, in: policy.calendar)
        let accounts = snapshot.accounts.filter { snapshot.isAccountActive($0, on: today) }
        accountIDs = Set(accounts.map(\.id))
        accountNames = accounts.map(\.name).sorted()
        hasLiabilities = accounts.contains { $0.kind == .creditCard || $0.kind == .loan }
        hasInvestments = accounts.contains { $0.kind == .brokerage || $0.kind == .retirement }
        let period = LedgerCalendar.resolveScope(.trailing12Months, asOf: now, calendar: policy.calendar)
        start = period.startDay
        end = period.endDay
    }

    var reads: [String] {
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
    }
    static let lifetime: TimeInterval = 600

    var id = UUID()
    var question: String
    var reason: String
    var trigger: Trigger
    var scope: ReviewScope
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
    /// Why a question needs the whole financial picture, or nil when a targeted read is enough.
    static func reason(for question: String) -> String? {
        let text = question.lowercased()
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let home = #"(house|home|property|condo|apartment|cabin)\b(?! (depot|goods|insurance|improvement))"#
        if matches(#"\b(buy|buying|purchase|purchasing|afford)\b.{0,30}\b(a|an|another|second|new|first|investment|rental|vacation)\s+(\w+\s+){0,2}"# + home)
            || matches(#"\b(second|rental|investment) property\b"#) {
            return "Buying property depends on your cash, debts, income, spending and investments together."
        }
        if matches(#"\b(can|could|when|should|ready to|able to)\b.{0,25}\bretire\b"#) {
            return "Retirement depends on your savings, investments, debts and yearly spending together."
        }
        if matches(#"\bfull (financial )?(review|analysis|audit|picture|checkup|check-up)\b"#)
            || matches(#"\b(review|analy[sz]e|assess|audit|evaluate)\b.{0,20}\b(finances|financial (situation|life|picture|health)|everything|all my (money|accounts))\b"#)
            || matches(#"\bfinancial (health|review|checkup|check-up|plan)\b"#)
            || matches(#"\b(everything|all) about my (money|finances)\b"#) {
            return "This asks for your whole financial picture."
        }
        return nil
    }

    /// Blocks a typed read that would hand over most of the ledger at once.
    static func reason(for request: FinancialToolRequest, scope: LedgerDateScope) -> String? {
        guard request.tool == .transactions, request.category == nil, request.merchant == nil else { return nil }
        let days = scope.elapsedDays ?? .max
        guard days > 92 else { return nil }
        return "This would list every transaction over a long period."
    }
}
