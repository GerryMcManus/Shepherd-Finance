import Foundation

struct PortfolioData: Sendable {
    var securities: [String: MarketSecurity] = [:]
    var records: [PortfolioRecord] = []
    var trades: [InvestmentTrade] = []
    var brokerageNumbers: [UUID: String] = [:]
    var preferences = AllocationPreferences()
    /// Long-run stock returns from a file the user imported.
    var stockHistory: StockHistory?
}

struct PortfolioRecord: Sendable {
    let accountID: UUID
    let importedAt: Date
    let value: Decimal
    var day: Date { MarketDay.date(importedAt) }
}

struct AllocationPreferences: Codable, Sendable {
    var classes: [String: AssetClass] = [:]
    // Integer basis points avoid accepting totals that only round to 100%.
    var targets: [AssetClass: Int] = [:]

    var valid: Bool {
        targets.isEmpty || (targets.values.allSatisfy { (0...10_000).contains($0) }
                            && targets.values.reduce(0, +) == 10_000)
    }
}

extension Holding {
    var key: String { symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    static func isCashSymbol(_ key: String) -> Bool {
        key.hasSuffix("**") || ["CASH", "USD", "SPAXX", "FDRXX", "FCASH", "FZFXX"].contains(key)
    }
    var isCash: Bool {
        let description = name.uppercased()
        return Self.isCashSymbol(key)
            || description.contains("MONEY MARKET") || description == "CASH" || description.contains("HELD IN CASH")
    }
    var ticker: String? { isCash ? nil : MarketDataClient.ticker(key) }
}

struct ValuedPosition: Identifiable {
    let holding: Holding
    let asset: AssetClass
    let price: Decimal?
    let value: Decimal?
    let quoteDate: Date?
    let profile: SecurityProfile?
    let stockCategory: String?
    var id: UUID { holding.id }
    var gain: Decimal? {
        guard let value, let cost = holding.costBasis else { return nil }
        return value - cost
    }
    var gainRate: Double? {
        guard let gain, let cost = holding.costBasis, cost > 0 else { return nil }
        return (gain / cost).number
    }

    init(_ holding: Holding, data: PortfolioData, importedAt: Date?) {
        self.holding = holding
        let market = holding.ticker.flatMap { data.securities[$0] }
        profile = market?.profile
        let inferred: AssetClass = holding.isCash ? .cash : market?.instrument == "EQUITY" ? .equity : .unknown
        asset = data.preferences.classes[holding.key] ?? market?.profile?.asset ?? inferred
        if asset == .cash || asset == .bonds {
            stockCategory = nil
        } else if market?.instrument == "ETF" {
            stockCategory = "ETFs"
        } else if market?.instrument == "MUTUALFUND" {
            stockCategory = "Mutual funds"
        } else if let profile, profile.constituents.isEmpty, profile.sectors.count == 1,
                  let sector = profile.sectors.first, sector.value == 1 {
            stockCategory = sector.key
        } else {
            stockCategory = "Unclassified"
        }
        if let market, let shares = holding.quantity, shares != 0, asset != .cash,
           market.fetchedAt >= (importedAt ?? .distantPast),
           market.fetchedAt.timeIntervalSince(market.asOf) < 7 * 86_400 {
            price = market.price
            value = shares * market.price
            quoteDate = market.asOf
        } else {
            price = holding.marketPrice
            value = holding.currentValue ?? holding.quantity.flatMap { q in holding.marketPrice.map { $0 * q } }
            quoteDate = nil
        }
    }
}

extension Decimal {
    var number: Double { NSDecimalNumber(decimal: self).doubleValue }
    var usd: String { formatted(.currency(code: "USD")) }
}

struct Exposure: Identifiable {
    var id: String { label }
    let label: String
    let weight: Double
}

struct FundOverlap: Identifiable {
    let left, right: String
    var id: String { left + "/" + right }
    let shared: [Exposure]
    let sharedCount: Int
    let weight: Double
}

struct PortfolioAnalysis {
    let positions: [ValuedPosition]
    let total: Decimal
    let gain: Decimal?
    let basisCount: Int
    let gainRate: Double?
    let complete: Bool
    let supportsWeights: Bool
    let targets: [AssetClass: Int]

    init(holdings: [Holding], data: PortfolioData) {
        let dates = Dictionary(data.records.map { ($0.accountID, $0.importedAt) }, uniquingKeysWith: max)
        let rows = holdings.map { ValuedPosition($0, data: data, importedAt: dates[$0.accountID]) }
        positions = rows
        targets = data.preferences.targets
        let values = rows.compactMap(\.value)
        total = values.reduce(0, +)
        complete = values.count == rows.count
        supportsWeights = complete && total > 0 && values.allSatisfy { $0 >= 0 }
        let covered = rows.filter { $0.gain != nil }
        basisCount = covered.count
        let cost = covered.compactMap(\.holding.costBasis).reduce(0, +)
        gain = covered.isEmpty ? nil : covered.compactMap(\.gain).reduce(0, +)
        gainRate = cost > 0 ? gain.map { ($0 / cost).number } : nil
    }

    var allocation: [Exposure] {
        guard supportsWeights else { return [] }
        let values = Dictionary(grouping: positions, by: \.asset)
        return AssetClass.allCases.compactMap { asset in
            let value = values[asset]?.compactMap(\.value).reduce(0, +) ?? 0
            guard value > 0 || (targets[asset] ?? 0) > 0 else { return nil }
            return Exposure(label: asset.rawValue, weight: (value / total).number)
        }
    }

    var sectors: [Exposure] {
        guard supportsWeights else { return [] }
        var weights: [String: Double] = [:]
        for row in positions {
            guard let value = row.value, value > 0 else { continue }
            let weight = (value / total).number
            if row.asset == .cash || row.asset == .bonds {
                weights[row.asset.rawValue, default: 0] += weight
                continue
            }
            let parts = row.profile?.sectors ?? [:]
            for (name, fraction) in parts { weights[name, default: 0] += fraction * weight }
            let residual = 1 - parts.values.reduce(0, +)
            if residual > 0.000001 { weights["Unclassified", default: 0] += residual * weight }
        }
        return weights.map { Exposure(label: $0.key, weight: $0.value) }.sorted { $0.weight > $1.weight }
    }

    var funds: [String: SecurityProfile] {
        var result: [String: SecurityProfile] = [:]
        for row in positions where (row.value ?? 0) > 0 {
            if let symbol = row.holding.ticker, let profile = row.profile, !profile.constituents.isEmpty {
                result[symbol] = profile
            }
        }
        return result
    }

    var overlaps: [FundOverlap] {
        let files = funds
        let names = files.keys.sorted()
        var pairs: [FundOverlap] = []
        for (index, left) in names.enumerated() {
            for right in names.dropFirst(index + 1) {
                guard let a = files[left], let b = files[right] else { continue }
                let shared = a.constituents.compactMap { ticker, weight -> Exposure? in
                    guard let other = b.constituents[ticker] else { return nil }
                    return Exposure(label: ticker, weight: min(weight, other))
                }.sorted { $0.weight > $1.weight }
                pairs.append(FundOverlap(left: left, right: right, shared: Array(shared.prefix(10)),
                                         sharedCount: shared.count, weight: shared.reduce(0) { $0 + $1.weight }))
            }
        }
        return pairs.sorted { $0.weight > $1.weight }
    }

    // Carry each account's last import forward, starting only once all selected accounts are represented.
    func recordedValues(_ records: [PortfolioRecord]) -> [(day: Date, value: Decimal)] {
        let accounts = Set(positions.map(\.holding.accountID))
        let grouped = Dictionary(grouping: records.filter { accounts.contains($0.accountID) }, by: \.day)
        var latest: [UUID: Decimal] = [:]
        return grouped.keys.sorted().compactMap { day in
            for record in grouped[day] ?? [] { latest[record.accountID] = record.value }
            guard latest.count == accounts.count else { return nil }
            return (day, latest.values.reduce(0, +))
        }
    }
}

extension AllocationPreferences {
    static func parseTargets(_ inputs: [AssetClass: String]) -> [AssetClass: Int]? {
        var result: [AssetClass: Int] = [:]
        for (asset, raw) in inputs {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            guard text.range(of: #"^[0-9]{1,3}([.][0-9]{1,2})?$"#, options: .regularExpression) != nil,
                  let percent = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
                  percent <= 100 else { return nil }
            result[asset] = NSDecimalNumber(decimal: percent * 100).intValue
        }
        return result
    }
}

struct AllocationSlice: Identifiable {
    let label: String
    let detail: String
    let value: Decimal
    let members: [AllocationSlice]

    var id: String { label }

    static func ranked(_ slices: [Self]) -> [Self] {
        slices.sorted { $0.value == $1.value ? $0.label < $1.label : $0.value > $1.value }
    }
}

extension PortfolioAnalysis {
    // Each holding belongs to one category. The separate sector exposure view
    // accounts for indirect exposure from the underlying securities in funds.
    var stockCategories: [AllocationSlice] {
        let included = positions.filter { $0.stockCategory != nil && ($0.value ?? 0) > 0 }
        let groups = Dictionary(grouping: included, by: { $0.stockCategory ?? "Unclassified" })
        return AllocationSlice.ranked(groups.map { category, rows in
            let symbols = Dictionary(grouping: rows, by: { $0.holding.ticker ?? $0.holding.key })
            let members = AllocationSlice.ranked(symbols.map { ticker, holdings in
                AllocationSlice(label: ticker, detail: holdings.first?.holding.name ?? "",
                                value: holdings.compactMap(\.value).reduce(0, +), members: [])
            })
            return AllocationSlice(label: category,
                                   detail: members.count == 1 ? "1 holding" : "\(members.count) holdings",
                                   value: members.reduce(0) { $0 + $1.value }, members: members)
        })
    }
}
