import Foundation

/// Like CSV dates, authorization days are stored at midnight UTC.
struct PendingTransaction: Identifiable, Hashable {
    let id: UUID
    let accountID: UUID
    let day: Date
    let merchant: String
    let amount: Decimal
    let sourceID: String
    let isTransfer: Bool

    static func ledgerDay(_ localDate: Date, calendar: Calendar = .current) -> Date {
        var utc = calendar
        utc.timeZone = .gmt
        return utc.date(from: calendar.dateComponents([.year, .month, .day], from: localDate))!
    }

    init(id: UUID = UUID(), accountID: UUID, day: Date, merchant: String, amount: Decimal, sourceID: String, isTransfer: Bool = false) {
        self.id = id
        self.accountID = accountID
        self.day = day
        self.merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        self.amount = amount
        self.sourceID = sourceID
        self.isTransfer = isTransfer
    }
}

struct SpendingSummary {
    let posted: Decimal
    let pending: Decimal
    var total: Decimal { posted + pending }

    init(accounts: [Account], posted: [Transaction], pending: [PendingTransaction]) {
        let eligible = Set(accounts.filter { [.checking, .savings, .creditCard].contains($0.kind) }.map(\.id))
        self.posted = posted.reduce(Decimal.zero) { sum, row in
            eligible.contains(row.accountID) && !row.isTransfer && row.amount < 0 ? sum - row.amount : sum
        }
        self.pending = pending.reduce(Decimal.zero) { sum, row in
            eligible.contains(row.accountID) && !row.isTransfer && row.amount < 0 ? sum - row.amount : sum
        }
    }
}
