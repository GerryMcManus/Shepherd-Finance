import Foundation
struct Transaction: Codable, Identifiable, Hashable {
    var id = UUID(); var accountID: UUID; var postedAt: Date; var merchant: String; var amount: Decimal
    var category: String?; var memo: String?; var sourceID: String?; var needsReview = true; var isTransfer = false
}
