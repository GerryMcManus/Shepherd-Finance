import Foundation

enum AssetClass: String, Codable, CaseIterable, Identifiable {
    case equity = "Equities"
    case bonds = "Fixed income"
    case cash = "Cash"
    case mixed = "Multi-asset"
    case other = "Other"
    case unknown = "Unclassified"

    var id: Self { self }
}

struct SecurityProfile: Codable, Sendable {
    var asset: AssetClass
    var sectors: [String: Double] = [:]
    var constituents: [String: Double] = [:]
    var holdingsDate: String?
    var source: URL?

    static let directoryURL = URL(string: "https://tickerinside.com/api/v1/ownership-index.json")!

    static func directory(load: MarketDataClient.Loader) async throws -> [String: String] {
        // A single public directory lets us classify mutual fund members locally.
        let data = try await load(directoryURL)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let columns = json["columns"] as? [String],
              let ticker = columns.firstIndex(of: "ticker"), let sector = columns.firstIndex(of: "sector"),
              let stocks = json["stocks"] as? [[Any]] else { throw URLError(.cannotParseResponse) }
        var result: [String: String] = [:]
        for row in stocks where row.count > max(ticker, sector) {
            if let key = row[ticker] as? String, let name = row[sector] as? String, !name.isEmpty {
                result[memberKey(key)] = name
            }
        }
        return result
    }

    static func fetch(_ item: MarketSecurity, sectors: [String: String],
                      load: MarketDataClient.Loader) async throws -> SecurityProfile? {
        let isFund = item.instrument == "ETF" || item.instrument == "MUTUALFUND"
        guard isFund || item.instrument == "EQUITY" else { return nil }
        if !isFund, let sector = sectors[item.symbol] {
            return SecurityProfile(asset: .equity, sectors: [sector: 1], source: directoryURL)
        }
        let path = isFund ? "fund" : "sec"
        guard let url = URL(string: "https://tickerinside.com/api/v1/\(path)/\(item.symbol.lowercased()).json")
        else { throw URLError(.badURL) }
        let file = try JSONDecoder().decode(File.self, from: await load(url))
        guard memberKey(file.ticker) == item.symbol else { throw URLError(.cannotParseResponse) }
        let page = file.page_url.flatMap { URL(string: $0) }
        let source = page?.scheme == "https" && page?.host == "tickerinside.com" ? page : url
        if !isFund {
            guard let sector = file.sector, !sector.isEmpty else { return nil }
            return SecurityProfile(asset: .equity, sectors: [sector: 1], source: source)
        }

        let asset: AssetClass
        switch file.category?.asset_class {
        case "bond": asset = .bonds
        case "equity": asset = .equity
        case "multi_asset", "multi-asset": asset = .mixed
        case "commodity", "commodities": asset = .other
        default:
            if file.kind == "money_market" { asset = .cash }
            else if file.holdings_kind == "bond" { asset = .bonds }
            else if (file.stock_pct ?? 0) >= 90 { asset = .equity }
            else { asset = .unknown }
        }

        let weights = fractions(file.holdings ?? [:], key: memberKey)
        var breakdown = fractions(file.breakdown?.sectors_pct ?? [:]) { key in
            if key == "technology" { return "Information Technology" }
            return key.replacingOccurrences(of: "_", with: " ").capitalized
        }
        if breakdown.isEmpty && asset != .bonds {
            for (ticker, weight) in weights {
                if let sector = sectors[ticker] { breakdown[sector, default: 0] += weight }
            }
        }
        return SecurityProfile(asset: asset, sectors: breakdown, constituents: weights,
                               holdingsDate: file.holdings_as_of, source: source)
    }

    private static func memberKey(_ raw: String) -> String {
        let name = MarketDataClient.shareClassSymbol(raw)
        // Match US share classes without confusing foreign exchange suffixes or bond labels.
        if name.range(of: #"^[A-Z]{1,5}\.[AB]$"#, options: .regularExpression) != nil {
            return name.replacingOccurrences(of: ".", with: "-")
        }
        return name
    }

    private static func fractions(_ percentages: [String: Double], key: (String) -> String) -> [String: Double] {
        var result: [String: Double] = [:]
        for (raw, value) in percentages {
            guard value.isFinite, value >= 0, value <= 100 else { return [:] }
            let name = key(raw)
            if value > 0 && !name.isEmpty { result[name, default: 0] += value / 100 }
        }
        let total = result.values.reduce(0, +)
        // Allow small rounding errors. Do not scale partial disclosures up to 100%.
        guard total <= 1.005 else { return [:] }
        return total > 1 ? result.mapValues { $0 / total } : result
    }

    private struct File: Decodable {
        var ticker: String
        var kind, holdings_kind, holdings_as_of, page_url, sector: String?
        var stock_pct: Double?
        var holdings: [String: Double]?
        var category: Category?
        var breakdown: Breakdown?
        struct Category: Decodable { var asset_class: String? }
        struct Breakdown: Decodable { var sectors_pct: [String: Double]? }
    }
}
