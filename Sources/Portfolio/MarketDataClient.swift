import Foundation

enum MarketDay {
    static let calendar: Calendar = {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "America/New_York")!
        return result
    }()

    // Use noon in New York for daily chart points, independent of the exchange's opening hour.
    static func date(_ time: Date) -> Date {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: time)!
    }
}

struct MarketSecurity: Sendable {
    let symbol: String
    let price: Decimal
    let asOf: Date
    let fetchedAt: Date
    let instrument: String
    var history: [Date: Double]
    var profile: SecurityProfile?
}

struct MarketRefresh: Sendable {
    var securities: [String: MarketSecurity] = [:]
    var failed: [String] = []
    var missingProfiles: [String] = []
}

struct MarketDataClient: Sendable {
    static let benchmark = "^SP500TR"
    typealias Loader = @Sendable (URL) async throws -> Data
    private let load: Loader

    init(load: Loader? = nil) {
        if let load {
            self.load = load
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            let session = URLSession(configuration: configuration)
            self.load = { url in
                var request = URLRequest(url: url)
                request.setValue("ShepherdFinance/1.0", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                return data
            }
        }
    }

    // Only expand known brokerage aliases. A trailing A or B can be part of an ordinary ticker.
    static func shareClassSymbol(_ raw: String) -> String {
        let symbol = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch symbol {
        case "BRKB", "BRK/B", "BRK B", "BRK.B": return "BRK-B"
        case "BRKA", "BRK/A", "BRK A", "BRK.A": return "BRK-A"
        default: return symbol
        }
    }

    static func ticker(_ raw: String) -> String? {
        let symbol = shareClassSymbol(raw)
        guard symbol.range(of: #"^[A-Z]{1,6}([.-][A-Z]{1,2})?$"#, options: .regularExpression) != nil
        else { return nil }
        return symbol.replacingOccurrences(of: ".", with: "-")
    }

    func refresh(symbols: Set<String>, quotesOnly: Bool = false) async throws -> MarketRefresh {
        let tickers = Set(symbols.compactMap(Self.ticker)).union([Self.benchmark]).sorted()
        let sectors = quotesOnly || tickers.count == 1 ? [:] : (try? await SecurityProfile.directory(load: load)) ?? [:]
        var result = MarketRefresh()
        // Keep both providers' request counts bounded, even for large imports.
        try await withThrowingTaskGroup(of: (String, MarketSecurity?).self) { group in
            var pending = tickers.makeIterator()
            func enqueue(_ symbol: String) {
                group.addTask {
                    try Task.checkCancellation()
                    guard var item = try? await prices(symbol: symbol, quotesOnly: quotesOnly) else { return (symbol, nil) }
                    if !quotesOnly && symbol != Self.benchmark {
                        item.profile = try? await SecurityProfile.fetch(item, sectors: sectors, load: load)
                    }
                    return (symbol, item)
                }
            }
            for _ in 0..<4 { if let symbol = pending.next() { enqueue(symbol) } }
            for try await (symbol, item) in group {
                try Task.checkCancellation()
                if let item {
                    result.securities[symbol] = item
                    if !quotesOnly && symbol != Self.benchmark && item.profile == nil { result.missingProfiles.append(symbol) }
                } else {
                    result.failed.append(symbol)
                }
                if let next = pending.next() { enqueue(next) }
            }
        }
        result.failed.sort()
        result.missingProfiles.sort()
        return result
    }

    func prices(symbol raw: String, quotesOnly: Bool = false) async throws -> MarketSecurity {
        guard let symbol = raw == Self.benchmark ? raw : Self.ticker(raw) else { throw URLError(.badURL) }
        var components = URLComponents(string: "https://query1.finance.yahoo.com")!
        components.path = "/v8/finance/chart/\(symbol)"
        components.queryItems = [URLQueryItem(name: "interval", value: "1d"), URLQueryItem(name: "range", value: quotesOnly ? "1d" : "10y")]
        guard let url = components.url else { throw URLError(.badURL) }
        let fetchedAt = Date()
        let response = try JSONDecoder().decode(ChartResponse.self, from: await load(url))
        guard let series = response.chart.result?.first,
              series.meta.symbol.uppercased() == symbol, series.meta.currency == "USD",
              series.meta.regularMarketPrice > 0,
              series.meta.regularMarketTime > 0, series.meta.regularMarketTime <= fetchedAt.timeIntervalSince1970 + 300
        else { throw URLError(.cannotParseResponse) }

        var history: [Date: Double] = [:]
        let times = series.timestamp ?? []
        if !quotesOnly, let values = series.indicators?.adjclose?.first?.adjclose, values.count == times.count {
            for (timestamp, close) in zip(times, values) {
                guard timestamp > 0, timestamp <= fetchedAt.timeIntervalSince1970 + 300,
                      let close, close.isFinite, close > 0 else { continue }
                // An open session's last bar is a provisional intraday quote.
                if let regular = series.meta.currentTradingPeriod?.regular,
                   timestamp >= regular.start, fetchedAt.timeIntervalSince1970 < regular.end { continue }
                history[MarketDay.date(Date(timeIntervalSince1970: timestamp))] = close
            }
        }
        return MarketSecurity(symbol: symbol, price: series.meta.regularMarketPrice,
                              asOf: Date(timeIntervalSince1970: series.meta.regularMarketTime),
                              fetchedAt: fetchedAt, instrument: series.meta.instrumentType, history: history)
    }
}

private struct ChartResponse: Decodable {
    let chart: ChartData
    struct ChartData: Decodable { let result: [Series]? }
    struct Series: Decodable {
        let meta: Metadata
        let timestamp: [TimeInterval]?
        let indicators: Indicators?
    }
    struct Metadata: Decodable {
        let symbol, currency, instrumentType: String
        let regularMarketPrice: Decimal
        let regularMarketTime: TimeInterval
        let currentTradingPeriod: Period?
    }
    struct Period: Decodable { let regular: Session? }
    struct Session: Decodable { let start, end: TimeInterval }
    struct Indicators: Decodable { let adjclose: [Adjusted]? }
    struct Adjusted: Decodable { let adjclose: [Double?]? }
}
