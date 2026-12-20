import Foundation
actor MarketDataClient {
    struct Quote: Decodable, Sendable { let symbol: String; let price: Double; let asOf: Date }
    enum Error: LocalizedError { case invalidSymbol; var errorDescription: String? { "Ticker symbols may contain only letters, digits, dots, or dashes." } }
    func quote(symbol: String) async throws -> Quote {
        guard symbol.range(of: "^[A-Za-z0-9.-]{1,10}$", options: .regularExpression) != nil else { throw Error.invalidSymbol }
        // Provider is deliberately injectable: no API key or brokerage credentials are stored here.
        throw URLError(.resourceUnavailable)
    }
}
