import Foundation

/// Values the user typed in place of an estimate, in percent a year.
struct GrowthOverrides: Codable, Equatable, Hashable, Sendable {
    var stockReturn, stockVolatility, bondReturn, bondVolatility, cashReturn, inflation: Decimal?
    var isEmpty: Bool { self == GrowthOverrides() }

    func average(_ kind: LongClass) -> Decimal? { switch kind { case .stocks: stockReturn; case .bonds: bondReturn; case .cash: cashReturn } }
    func volatility(_ kind: LongClass) -> Decimal? { switch kind { case .stocks: stockVolatility; case .bonds: bondVolatility; case .cash: nil } }

    var problems: [String] {
        var found: [String] = []
        for (value, name) in [(stockReturn, "stock return"), (bondReturn, "bond return"), (cashReturn, "cash return")] {
            if let value, value.isNaN || !(-20...30).contains(value) { found.append("The \(name) must be from -20% to 30%.") }
        }
        for (value, name) in [(stockVolatility, "stock volatility"), (bondVolatility, "bond volatility")] {
            if let value, value.isNaN || !(0...80).contains(value) { found.append("The \(name) must be from 0% to 80%.") }
        }
        if let inflation, inflation.isNaN || !(-5...25).contains(inflation) { found.append("Inflation must be from -5% to 25%.") }
        return found
    }
}

struct GrowthError: LocalizedError, Equatable {
    var errorDescription: String?
    /// A long stock record, or a typed stock return, would remove this problem.
    var needsStockHistory = false
    init(_ text: String, needsStockHistory: Bool = false) { errorDescription = text; self.needsStockHistory = needsStockHistory }
}

/// Monthly returns that belong to one mix, ready to draw from.
struct GrowthReturns: Equatable, Sendable {
    /// What broad markets did to this mix, one value for each month of the long record.
    var market: [Double]
    /// Inflation in the same months.
    var inflation: [Double]
    /// The part of the holdings’ own moves that markets don’t explain, over their shared recent months.
    var own: [Double]
    /// How far the holdings’ own averages could be off, as monthly values to draw again.
    var doubt: [Double]

    var mean: Double { MonthlyMath.mean(market) + MonthlyMath.mean(own) }
    var deviation: Double { (pow(MonthlyMath.deviation(market), 2) + pow(MonthlyMath.deviation(own), 2)).squareRoot() }
    var yearlyReturn: Double { MonthlyMath.yearlyReturn(mean) }
    var yearlyVolatility: Double { MonthlyMath.yearlyVolatility(mean: mean, deviation: deviation) }
}

/// Everything estimated from holdings and history, with where each part came from. Reading this changes nothing.
struct GrowthEstimate: Sendable {
    /// Refuse when more than this share has no usable history.
    static let maximumMissing = 0.2
    static let minimumMonths = 24
    /// How far, in yearly return, a holding is expected to differ from its class for good.
    static let classSpread = 0.02

    struct Class: Equatable, Sendable, Identifiable {
        var id: LongClass { kind }
        var kind: LongClass
        var average: Double
        var volatility: Double
        var source: String
        var isOverridden = false
    }

    struct Position: Equatable, Sendable, Identifiable {
        enum Status: Equatable, Sendable { case used, leftOut(String) }
        var id: String { symbol }
        var symbol: String
        var name: String
        var asset: AssetClass
        var value: Decimal
        var status = Status.used
        /// The holding’s own months, when it has any.
        var months = 0
        var first: LedgerYearMonth?
        var last: LedgerYearMonth?
        /// For a mixed fund, how much of it moves like stocks.
        var stockShare = 0.0
        /// How much it moves when its class moves by 1.
        var sensitivity = 1.0
        /// Its own average over its months, its class over the same months, and the average used. Yearly.
        var ownAverage: Double?
        var classAverage: Double?
        var usedAverage = 0.0
        /// How much weight its own record gets against its class, from 0 to 1.
        var trust = 0.0
        fileprivate var monthlyMean = 0.0
        fileprivate var residual: [Int: Double] = [:]
        fileprivate var difference: [Int: Double] = [:]
    }

    var currency: String
    var accounts: String
    var asOf: LedgerYearMonth
    /// Everything in the chosen accounts, and the part with usable history.
    var total: Decimal
    var covered: Decimal
    var positions: [Position]
    var classes: [Class]
    var inflationAverage: Double
    var inflationSource: String
    /// The months drawn from, in order.
    var months: [Int]
    var ownMonths: [Int]
    /// True when there is no long stock record, so ten years or less of an index stand in for its moves.
    var usesShortStocks = false
    var isStale = false
    var notes: [String]
    var targets: [AssetClass: Int]
    private var series: [LongClass: [Double]]
    private var inflation: [Double]
    private(set) var stockFile: StockHistory?

    var missingShare: Double { total > 0 ? ((total - covered) / total).number : 0 }
    var range: String { "\(LedgerYearMonth(index: months[0]).label()) to \(LedgerYearMonth(index: months[months.count - 1]).label())" }
    /// The part with history, by asset class. Totals 1.
    var weights: [AssetClass: Double] {
        var output: [AssetClass: Double] = [:]
        for row in positions where row.status == .used { output[row.asset, default: 0] += (row.value / covered).number }
        return output
    }
    func hasSeries(_ kind: LongClass) -> Bool { series[kind] != nil }

    // MARK: Reading

    static func read(_ snapshot: FinancialLedgerSnapshot, accountIDs: Set<UUID>?, overrides: GrowthOverrides = GrowthOverrides(), now: Date, policy: FinancialCalculationPolicy,
                     publicHistory: PublicMarketHistory = .bundled) throws -> GrowthEstimate {
        guard overrides.problems.isEmpty else { throw GrowthError(overrides.problems.joined(separator: " ")) }
        let known = snapshot.accounts.filter { accountIDs?.contains($0.id) ?? $0.isActive }
        if let accountIDs, known.count != accountIDs.count { throw GrowthError("A chosen account is no longer in your ledger.") }
        let holdings = snapshot.holdings.filter { row in known.contains { $0.id == row.accountID } }
        guard !holdings.isEmpty else { throw GrowthError("These accounts have no holdings. Import a positions file in Portfolio first.") }
        let owners = known.filter { account in holdings.contains { $0.accountID == account.id } }
        let units = CurrencyResolution.resolve(Set(owners.map { snapshot.resolvedAccountCurrency(for: $0.id, policy: policy).unit }))
        guard let currency = units.singleKnownCode else { throw GrowthError(units.explanation ?? "The currency of these accounts is unknown.") }
        guard currency == "USD" else { throw GrowthError("Prices, inflation and market history here are in US dollars, so \(currency) accounts can’t be estimated.") }
        let analysis = PortfolioAnalysis(holdings: holdings, data: snapshot.portfolio)
        let unvalued = analysis.positions.filter { $0.value == nil }.map(\.holding.symbol)
        guard unvalued.isEmpty else { throw GrowthError("No value is recorded for \(ToolFormat.list(unvalued)), so its share of the portfolio is unknown.") }
        guard analysis.supportsWeights else { throw GrowthError("Every holding needs a value of zero or more, and the total must be above zero. Short positions and margin aren’t supported.") }

        let today = LedgerDay(from: now, in: policy.calendar).yearMonth
        let file = snapshot.portfolio.stockHistory
        let index = MonthlyMath.returns(snapshot.portfolio.securities[MarketDataClient.benchmark]?.history ?? [:], before: today)
        // Only used to compare a holding with its class over the same recent months.
        let recentStocks = index.merging(file?.returns ?? [:]) { _, file in file }
        let raw: [LongClass: [Int: Double]] = [.stocks: recentStocks, .bonds: publicHistory.bonds, .cash: publicHistory.cash]

        // One row for each symbol, so the same fund in two accounts counts once.
        var positions: [Position] = []
        for (_, rows) in Dictionary(grouping: analysis.positions.filter { ($0.value ?? 0) > 0 }, by: { $0.holding.ticker ?? $0.holding.key }) {
            let row = rows[0], history = row.holding.ticker.flatMap { snapshot.portfolio.securities[$0]?.history } ?? [:]
            var item = Position(symbol: row.holding.ticker ?? row.holding.key, name: row.holding.name, asset: row.asset, value: rows.reduce(Decimal.zero) { $0 + ($1.value ?? 0) })
            measure(&item, own: MonthlyMath.returns(history, before: today), raw: raw)
            positions.append(item)
        }
        positions.sort { ($1.value, $0.symbol) < ($0.value, $1.symbol) }
        let total = positions.reduce(Decimal.zero) { $0 + $1.value }
        // Said first, because without stock history every stock holding would look unusable.
        if file == nil, positions.contains(where: { $0.asset == .equity || $0.asset == .mixed }) {
            guard overrides.stockReturn != nil else {
                throw GrowthError("There is no long-run stock history yet. Ten years of prices is too short to trust alone. Import a history file, or type your own average stock return.", needsStockHistory: true)
            }
            guard index.count >= 60 else { throw GrowthError("Shepherd has fewer than five years of S&P 500 prices. Choose Refresh prices in Portfolio, or import a long-run stock history.", needsStockHistory: true) }
        }

        // Every used holding must share recent months, because one draw is applied to all of them.
        func shared() -> Set<Int> {
            positions.filter { $0.status == .used && $0.asset != .cash }.reduce(nil as Set<Int>?) { $0?.intersection($1.residual.keys) ?? Set($1.residual.keys) } ?? []
        }
        var ownMonths = shared()
        while ownMonths.count < minimumMonths, let worst = positions.indices.filter({ positions[$0].status == .used && positions[$0].asset != .cash }).min(by: { positions[$0].last! < positions[$1].last! || positions[$0].last! == positions[$1].last! && positions[$0].months < positions[$1].months }),
              positions.filter({ $0.status == .used && $0.asset != .cash }).count > 1 {
            positions[worst].status = .leftOut("Its prices don’t overlap enough with your other holdings.")
            ownMonths = shared()
        }
        let used = positions.filter { $0.status == .used }, covered = used.reduce(Decimal.zero) { $0 + $1.value }
        let missing = ((total - covered) / total).number
        guard covered > 0, missing <= maximumMissing else {
            let reasons = positions.compactMap { row in if case .leftOut(let why) = row.status { "\(row.symbol): \(why)" } else { nil } }
            throw GrowthError("\(percent(missing)) of this portfolio has no usable history, and the limit is \(percent(maximumMissing)). \(reasons.prefix(4).joined(separator: " "))\(reasons.count > 4 ? " \(reasons.count - 4) more are affected." : "")")
        }

        // The long record. Without a stock file, the index’s cached years supply the ups and downs and the user supplies the average.
        var long: [LongClass: [Int: Double]] = [.bonds: publicHistory.bonds, .cash: publicHistory.cash]
        var usesShortStocks = false
        if let file { long[.stocks] = file.returns }
        else if overrides.stockReturn != nil, index.count >= 60 { long[.stocks] = index; usesShortStocks = true }
        let months = long.values.reduce(Set(publicHistory.inflation.keys)) { $0.intersection($1.keys) }.sorted()
        guard months.count >= 60 else { throw GrowthError("The stock history shares only \(months.count) months with the bond, cash and inflation data. At least 60 are needed.", needsStockHistory: true) }

        // Adjust each class to a typed average or spread. Bonds, bills and inflation keep their full-record averages when stocks are short.
        var series: [LongClass: [Double]] = [:], classes: [Class] = []
        for kind in LongClass.allCases {
            guard let found = long[kind] else { continue }
            let values = months.map { found[$0]! }, wide = usesShortStocks && kind != .stocks ? MonthlyMath.mean(found) : MonthlyMath.mean(values)
            let average = overrides.average(kind).map { $0.number / 100 } ?? MonthlyMath.yearlyReturn(wide)
            let old = MonthlyMath.deviation(values), center = MonthlyMath.mean(values)
            let volatility = overrides.volatility(kind).map { $0.number / 100 } ?? MonthlyMath.yearlyVolatility(mean: wide, deviation: old)
            let scale = overrides.volatility(kind) == nil || old == 0 ? 1 : MonthlyMath.monthlyDeviation(yearlyReturn: average, volatility: volatility) / old
            series[kind] = values.map { MonthlyMath.monthlyReturn(average) + ($0 - center) * scale }
            let isTyped = overrides.average(kind) != nil || overrides.volatility(kind) != nil
            let source = switch kind {
            case .stocks: file.map { "Your file, \($0.name)" } ?? "S&P 500 total return prices saved on this Mac"
            case .bonds: "Federal Reserve 10-year Treasury yields"
            case .cash: "Federal Reserve 3-month Treasury bill rates"
            }
            classes.append(Class(kind: kind, average: average, volatility: volatility, source: source, isOverridden: isTyped))
        }
        let prices = months.map { publicHistory.inflation[$0]! }, priceMean = usesShortStocks ? MonthlyMath.mean(publicHistory.inflation) : MonthlyMath.mean(prices)
        let inflationAverage = overrides.inflation.map { $0.number / 100 } ?? MonthlyMath.yearlyReturn(priceMean)
        let inflation = prices.map { MonthlyMath.monthlyReturn(inflationAverage) + $0 - MonthlyMath.mean(prices) }

        for index in positions.indices where positions[index].status == .used {
            let base = blend(series, positions[index]).map(MonthlyMath.mean) ?? 0
            let gap = (positions[index].ownAverage.map(MonthlyMath.monthlyReturn) ?? 0) - (positions[index].classAverage.map(MonthlyMath.monthlyReturn) ?? 0)
            positions[index].monthlyMean = base + positions[index].trust * gap
            positions[index].usedAverage = MonthlyMath.yearlyReturn(positions[index].monthlyMean)
        }

        let old = used.filter { ($0.last?.index ?? today.index) < today.index - 2 }
        var notes: [String] = []
        for row in old { notes.append("\(row.symbol)’s saved prices end in \(row.last!.label()), so its estimate may be out of date. Refresh prices in Portfolio.") }
        if missing > 0 {
            notes.append("\(percent(missing)) of the portfolio (\(ToolFormat.modeled(FinancialRounding.round(total - covered, scale: 0, mode: .plain), currency))) has no usable history and is left out: \(ToolFormat.list(positions.filter { $0.status != .used }.map(\.symbol))). Results cover the rest.")
        }
        if usesShortStocks { notes.append("No long-run stock file is imported. Stock moves come only from \(LedgerYearMonth(index: months[0]).label()) to \(LedgerYearMonth(index: months[months.count - 1]).label()) and the average is the one you typed, so a fall as deep as 2008 may not appear.") }
        let gaps = (months.last! - months[0] + 1) - months.count
        if gaps > 0 { notes.append("\(ToolFormat.count(Decimal(gaps), "month")) in this range \(gaps == 1 ? "is" : "are") skipped because a source published no figure. Nothing was filled in.") }
        return GrowthEstimate(currency: currency, accounts: ToolFormat.list(owners.map(\.name).sorted()), asOf: today, total: total, covered: covered, positions: positions, classes: classes,
                              inflationAverage: inflationAverage, inflationSource: overrides.inflation == nil ? "BLS consumer prices" : "Your figure, with the ups and downs of BLS consumer prices", months: months, ownMonths: ownMonths.sorted(), usesShortStocks: usesShortStocks, isStale: !old.isEmpty,
                              notes: notes, targets: snapshot.portfolio.preferences.targets, series: series, inflation: inflation, stockFile: file)
    }

    /// Compares a holding with its class over the months both have.
    private static func measure(_ item: inout Position, own: [Int: Double], raw: [LongClass: [Int: Double]]) {
        switch item.asset {
        case .cash: return
        case .equity: item.stockShare = 1
        case .bonds, .mixed: item.stockShare = 0
        case .other, .unknown:
            item.status = .leftOut(item.asset == .unknown ? "Its asset class is unknown. Set one under Allocation, Classes & targets." : "Shepherd has no long-run history for this kind of asset.")
            return
        }
        let stocks = raw[.stocks] ?? [:], bonds = raw[.bonds] ?? [:]
        let months = own.keys.filter { (item.asset == .bonds || stocks[$0] != nil) && (item.asset == .equity || bonds[$0] != nil) }.sorted()
        (item.months, item.first, item.last) = (own.count, own.keys.min().map(LedgerYearMonth.init(index:)), own.keys.max().map(LedgerYearMonth.init(index:)))
        guard own.count >= minimumMonths else {
            item.status = .leftOut(own.isEmpty ? "No price history is saved. Refresh prices in Portfolio." : "Only \(ToolFormat.count(Decimal(own.count), "month")) of price history. At least \(minimumMonths) are needed.")
            return
        }
        guard months.count >= minimumMonths else { item.status = .leftOut("Its prices share fewer than \(minimumMonths) months with its asset class. Refresh prices in Portfolio."); return }
        let returns = months.map { own[$0]! }
        if item.asset == .mixed {
            // The blend of stocks and bonds that best tracks the fund, from 0 to 1.
            let gap = months.map { stocks[$0]! - bonds[$0]! }, rest = zip(returns, months).map { $0 - bonds[$1]! }
            let averages = (MonthlyMath.mean(gap), MonthlyMath.mean(rest))
            let spread = gap.reduce(0) { $0 + pow($1 - averages.0, 2) }
            item.stockShare = spread > 1e-14 ? min(1, max(0, zip(gap, rest).reduce(0) { $0 + ($1.0 - averages.0) * ($1.1 - averages.1) } / spread)) : 0.5
        }
        let share = item.stockShare
        let base = months.map { month in (share > 0 ? share * stocks[month]! : 0) + (share < 1 ? (1 - share) * bonds[month]! : 0) }
        let (x, y) = (MonthlyMath.mean(base), MonthlyMath.mean(returns)), spread = base.reduce(0) { $0 + pow($1 - x, 2) }
        item.sensitivity = spread > 1e-12 ? min(3, max(-0.5, zip(base, returns).reduce(0) { $0 + ($1.0 - x) * ($1.1 - y) } / spread)) : 1
        let difference = zip(returns, base).map { $0 - $1 }, average = MonthlyMath.mean(difference)
        for (index, month) in months.enumerated() {
            item.residual[month] = returns[index] - y - item.sensitivity * (base[index] - x)
            item.difference[month] = difference[index] - average
        }
        // The noisier the gap between a holding and its class, the less its own average counts.
        let error = MonthlyMath.deviation(difference) / Double(months.count).squareRoot() * 12
        item.trust = classSpread * classSpread / (classSpread * classSpread + error * error)
        (item.ownAverage, item.classAverage) = (MonthlyMath.yearlyReturn(y), MonthlyMath.yearlyReturn(x))
    }

    private static func blend(_ series: [LongClass: [Double]], _ item: Position) -> [Double]? {
        if item.asset == .cash { return series[.cash] }
        let share = item.stockShare
        guard share > 0 else { return series[.bonds] }
        guard let stocks = series[.stocks] else { return nil }
        guard share < 1, let bonds = series[.bonds] else { return stocks }
        return zip(stocks, bonds).map { share * $0 + (1 - share) * $1 }
    }

    // MARK: Mixes

    /// Returns for any split across asset classes. Holdings keep their proportions within a class. A class with no holdings uses its broad index.
    func returns(for mix: [AssetClass: Double]) throws -> GrowthReturns {
        guard abs(mix.values.reduce(0, +) - 1) < 1e-9, mix.values.allSatisfy({ $0 >= 0 }) else { throw GrowthError("A mix must total 100%.") }
        var market = [Double](repeating: 0, count: months.count)
        var own = [Double](repeating: 0, count: max(1, ownMonths.count)), doubt = own
        let current = weights
        // A fixed order, so the same inputs add up to exactly the same result.
        for asset in AssetClass.allCases {
            guard let weight = mix[asset], weight > 0 else { continue }
            if let held = current[asset], held > 0 {
                for row in positions where row.status == .used && row.asset == asset {
                    let share = weight * (row.value / covered).number / held
                    guard let base = Self.blend(series, row) else { throw GrowthError("There is no long-run stock history yet.", needsStockHistory: true) }
                    let center = MonthlyMath.mean(base)
                    for index in market.indices { market[index] += share * (row.monthlyMean + row.sensitivity * (base[index] - center)) }
                    guard asset != .cash else { continue }
                    for (index, month) in ownMonths.enumerated() {
                        own[index] += share * row.residual[month]!
                        doubt[index] += share * row.trust.squareRoot() * row.difference[month]!
                    }
                }
            } else {
                let kind: LongClass? = switch asset { case .equity: .stocks; case .bonds: .bonds; case .cash: .cash; case .mixed, .other, .unknown: nil }
                guard let kind else { throw GrowthError("Your target includes \(asset.rawValue.lowercased()), which you don’t hold and which has no long-run history here.") }
                guard let base = series[kind] else { throw GrowthError("This needs a long-run stock history.", needsStockHistory: true) }
                for index in market.indices { market[index] += weight * base[index] }
            }
        }
        // The shared window is shorter than each holding’s own, so remove any average it leaves behind.
        let (extra, bias) = (MonthlyMath.mean(own), MonthlyMath.mean(doubt))
        return GrowthReturns(market: market, inflation: inflation, own: own.map { $0 - extra }, doubt: doubt.map { $0 - bias })
    }

    /// Returns for money added each month. A broad class uses its index, not the holdings in it.
    func returns(for choice: NewMoney) throws -> GrowthReturns {
        let flat = [Double](repeating: 0, count: max(1, ownMonths.count))
        func broad(_ kind: LongClass) throws -> GrowthReturns {
            guard let values = series[kind] else { throw GrowthError("This needs a long-run stock history. Import one in Portfolio, under Growth odds.", needsStockHistory: true) }
            return GrowthReturns(market: values, inflation: inflation, own: flat, doubt: flat)
        }
        switch choice {
        case .sameMix: return try returns(for: weights)
        case .stocks: return try broad(.stocks)
        case .bonds: return try broad(.bonds)
        case .cash: return try broad(.cash)
        case .holding(let symbol):
            guard let row = positions.first(where: { $0.symbol == symbol }) else { throw GrowthError("\(symbol) isn’t in these accounts. Choose a holding you own, or a broad market.") }
            guard row.status == .used, let base = Self.blend(series, row) else {
                if case .leftOut(let why) = row.status { throw GrowthError("\(symbol) can’t be simulated. \(why)") }
                throw GrowthError("\(symbol) can’t be simulated without a long-run stock history.", needsStockHistory: true)
            }
            let center = MonthlyMath.mean(base), market = base.map { row.monthlyMean + row.sensitivity * ($0 - center) }
            guard row.asset != .cash else { return GrowthReturns(market: market, inflation: inflation, own: flat, doubt: flat) }
            let own = ownMonths.map { row.residual[$0]! }, doubt = ownMonths.map { row.trust.squareRoot() * row.difference[$0]! }
            let (extra, bias) = (MonthlyMath.mean(own), MonthlyMath.mean(doubt))
            return GrowthReturns(market: market, inflation: inflation, own: own.map { $0 - extra }, doubt: doubt.map { $0 - bias })
        }
    }

    /// Each class’s returns over months that already happened, moved by each holding’s own sensitivity.
    func replay(_ paths: [LongClass: [Double]]) -> [Double] {
        var output = [Double](repeating: 0, count: paths.values.first?.count ?? 0)
        for row in positions where row.status == .used {
            guard let base = Self.blend(paths, row) else { continue }
            let share = (row.value / covered).number
            for index in output.indices { output[index] += share * max(-0.99, row.sensitivity * base[index]) }
        }
        return output
    }

    static func percent(_ value: Double) -> String { "\(FinancialRounding.round(Decimal(value * 100), scale: 1, mode: .plain))%" }
}
