import Foundation
struct ReconciliationEngine {
    func reconcile(_ candidates: [Transaction], against existing: [Transaction]) -> [Transaction] {
        let fingerprints = Set(existing.map(fingerprint)); return candidates.filter { !fingerprints.contains(fingerprint($0)) }
    }
    func markTransfers(_ items: [Transaction]) -> [Transaction] {
        items.map { item in var copy = item; copy.isTransfer = items.contains { other in other.id != item.id && other.amount == -item.amount && abs(other.postedAt.timeIntervalSince(item.postedAt)) < 172_800 }; return copy }
    }
    private func fingerprint(_ item: Transaction) -> String { "\(item.accountID)|\(item.postedAt.formatted(.iso8601.year().month().day()))|\(item.amount)|\(item.merchant.lowercased())" }
}

extension ReconciliationEngine {
    struct Review: Identifiable {
        let item: PendingTransaction
        let candidates: [Transaction]
        let automatic: UUID?
        var id: UUID { item.id }
        func isStale(on day: Date) -> Bool { day.timeIntervalSince(item.day) >= 14 * 86400 }
    }

    private func normalized(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Both dates are UTC ledger days. Never assign a posting by iteration order.
    func reviews(_ pending: [PendingTransaction], available: [Transaction]) -> [Review] {
        let byAccount = Dictionary(grouping: available, by: \.accountID)
        var claims: [UUID: Int] = [:]
        let options = pending.map { item in
            let key = normalized(item.merchant)
            return byAccount[item.accountID, default: []].filter { row in
                guard (0...604800).contains(row.postedAt.timeIntervalSince(item.day)),
                      (row.amount < 0) == (item.amount < 0), row.amount != 0 else { return false }
                let merchantMatches = !key.isEmpty && key == normalized(row.merchant)
                if merchantMatches && item.amount == row.amount { claims[row.id, default: 0] += 1 }
                return merchantMatches || item.amount == row.amount
            }
        }
        return zip(pending, options).map { item, candidates in
            let key = normalized(item.merchant)
            let exact = candidates.filter { !key.isEmpty && $0.amount == item.amount && normalized($0.merchant) == key }
            let match = exact.count == 1 && claims[exact[0].id] == 1 ? exact[0].id : nil
            return Review(item: item, candidates: candidates, automatic: match)
        }
    }
}
