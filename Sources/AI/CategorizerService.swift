import Foundation
actor CategorizerService {
    private let rules = ["safeway": "Groceries", "king soopers": "Groceries", "shell": "Gas", "xcel": "Utilities", "uber": "Transport"]
    func categorize(_ transaction: Transaction) async -> String? { let merchant = transaction.merchant.lowercased(); if let match = rules.first(where: { merchant.contains($0.key) }) { return match.value }; let response = try? await QwenClient().complete(prompt: "Return JSON {\\\"category\\\": string}. Categorize merchant: \(transaction.merchant)"); return response.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }?["category"] }
}
