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
