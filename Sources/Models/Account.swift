import Foundation
struct Account: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var institution: String; var kind: AccountKind; var balance: Decimal; var isActive = true }
enum AccountKind: String, Codable, CaseIterable { case checking, savings, creditCard, brokerage, retirement, loan }

extension AccountKind {
    /// Cards and loans record money owed as a negative balance.
    var isDebt: Bool { self == .creditCard || self == .loan }
    var isInvestment: Bool { self == .brokerage || self == .retirement }
    /// People type what they owe as a positive number.
    var debtConvention: DebtSignConvention { isDebt ? .positiveMeansDebt : .signed }
    var balancePrompt: String { isDebt ? "Amount owed" : "Current balance" }

    var label: String {
        switch self {
        case .checking: "Checking"
        case .savings: "Savings"
        case .creditCard: "Credit card"
        case .brokerage: "Brokerage"
        case .retirement: "Retirement"
        case .loan: "Loan"
        }
    }
}

extension BalanceObservation {
    /// Reads an amount as a person types it, such as "$1,234.56".
    static func parseAmount(_ text: String) -> Decimal? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
        guard cleaned.range(of: "^[+-]?[0-9]+(\\.[0-9]{1,2})?$", options: .regularExpression) != nil else { return nil }
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A balance the user entered today, in the way that suits the account.
    static func entered(_ amount: Decimal, for account: Account, now: Date = Date()) -> BalanceObservation {
        BalanceObservation(
            accountID: account.id, effectiveDate: PendingTransaction.ledgerDay(now).addingTimeInterval(86_399), recordedAt: now,
            rawAmount: amount, accountKind: account.kind, debtConvention: account.kind.debtConvention,
            sourceKind: .manual, provenance: "Manual balance entry")
    }
}
