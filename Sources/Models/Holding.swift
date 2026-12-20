import Foundation
struct Holding: Codable, Identifiable, Hashable { var id = UUID(); var accountID: UUID; var symbol: String; var name: String; var quantity: Decimal?; var costBasis: Decimal?; var marketPrice: Decimal?; var currentValue: Decimal? = nil }
