import Foundation

struct InvestmentKey: Hashable, Sendable {
    let accountID: UUID
    let symbol: String

    init(accountID: UUID, symbol: String) {
        self.accountID = accountID
        self.symbol = MarketDataClient.ticker(symbol) ?? symbol.uppercased()
    }
}

struct InvestmentTrade: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case buy = "Buy", sell = "Sell", dividend = "Distribution", reinvest = "Reinvest"
        case split = "Split adjustment"
        var id: Self { self }
    }

    let id: UUID
    let key: InvestmentKey
    let day: Date
    let kind: Kind
    let shares: Decimal
    let amount: Decimal

    init(id: UUID = UUID(), accountID: UUID, symbol: String, day: Date, kind: Kind,
         shares: Decimal, amount: Decimal) throws {
        guard let ticker = MarketDataClient.ticker(symbol), !Holding.isCashSymbol(ticker),
              MarketDay.date(day) <= MarketDay.date(.now), !shares.isNaN, !amount.isNaN,
              kind == .dividend ? shares == 0 : (kind == .split ? shares != 0 : shares > 0),
              kind == .split ? amount == 0 : amount > 0 else {
            throw CSVError.invalid("Check the ticker, date, shares and total USD amount. Split adjustments use the signed change in shares.")
        }
        self.id = id
        self.key = InvestmentKey(accountID: accountID, symbol: ticker)
        self.day = MarketDay.date(day)
        self.kind = kind
        self.shares = shares
        self.amount = amount
    }

    var shareChange: Decimal { kind == .sell ? -shares : shares }
    var cashFlow: Decimal { kind == .buy || kind == .reinvest ? -amount : amount }
}

extension Holding {
    var investmentKey: InvestmentKey { InvestmentKey(accountID: accountID, symbol: key) }
}

// Measure the securities themselves. Trading cash is outside this boundary, so sales
// and paid distributions are inflows and reinvestments offset the distribution.
struct InvestmentPerformance {
    let firstPurchase: Date?
    private(set) var gain: Decimal?
    private(set) var annualReturn: Double?
    private(set) var issues: [String] = []
    private(set) var through: Date?

    init(positions: [ValuedPosition], trades: [InvestmentTrade], records: [PortfolioRecord]) {
        let open = Dictionary(grouping: positions.filter { $0.asset != .cash }, by: \.holding.investmentKey)
        let cash = Set(positions.filter { $0.asset == .cash }.map(\.holding.investmentKey))
        let included = trades.filter { !cash.contains($0.key) }
        let activities = Dictionary(grouping: included, by: \.key)
        let snapshots = Dictionary(records.map { ($0.accountID, $0.importedAt) }, uniquingKeysWith: max)
        firstPurchase = included.filter { $0.kind == .buy }.map(\.day).min()
        guard !trades.isEmpty else { return }
        guard !included.isEmpty else {
            issues.append("No investment trades outside cash positions")
            return
        }
        var flows: [Date: Decimal] = [:]
        for key in Set(open.keys).union(activities.keys) {
            let rows = open[key] ?? []
            let events = (activities[key] ?? []).sorted { $0.day < $1.day }
            guard let first = events.first, let last = events.last,
                  events.contains(where: { $0.day == first.day && $0.kind == .buy }) else {
                issues.append("\(key.symbol) needs earlier purchases")
                continue
            }
            var balance: Decimal = 0
            var netSharesByDay: [Date: Decimal] = [:]
            for event in events {
                netSharesByDay[event.day, default: 0] += event.shareChange
                flows[event.day, default: 0] += event.cashFlow
            }
            var short = false
            for date in netSharesByDay.keys.sorted() {
                balance += netSharesByDay[date] ?? 0
                if balance < 0 { short = true }
            }
            let expected = rows.compactMap(\.holding.quantity).reduce(0, +)
            guard rows.allSatisfy({ $0.holding.quantity != nil && ($0.value ?? -1) >= 0 }) else {
                issues.append("\(key.symbol) needs shares and a current value")
                continue
            }
            guard !short, balance == expected else {
                issues.append(short ? "\(key.symbol) shows a sale before enough shares were bought" :
                    "\(key.symbol) has \(balance.formatted()) shares in trade history and \(expected.formatted()) in positions")
                continue
            }
            let reinvested = events.filter { $0.kind == .reinvest }.reduce(Decimal.zero) { $0 + $1.amount }
            let distributions = events.filter { $0.kind == .dividend }.reduce(Decimal.zero) { $0 + $1.amount }
            if reinvested > distributions {
                issues.append("\(key.symbol) needs the distributions used for reinvestment")
            }
            for row in rows {
                guard let value = row.value, let date = row.quoteDate ?? snapshots[key.accountID],
                      MarketDay.date(date) >= last.day else {
                    issues.append("\(key.symbol) needs an updated price or snapshot")
                    continue
                }
                flows[MarketDay.date(date), default: 0] += value
            }
        }
        issues.sort()
        guard issues.isEmpty else { return }
        gain = flows.values.reduce(0, +)
        through = flows.keys.max()
        annualReturn = Self.xirr(flows)
    }

    // Solve sum(cashFlow / (1 + rate)^(days / 365)) = 0 in log-rate space.
    // Suppress ambiguous results if several sign changes are found.
    static func xirr(_ flows: [Date: Decimal]) -> Double? {
        let dates = flows.filter { $0.value != 0 }.keys.sorted()
        guard dates.count > 1, let start = dates.first, let last = dates.last,
              (flows[start] ?? 0) < 0, (flows[last] ?? 0) > 0 else { return nil }
        let terms = dates.map { date -> (years: Double, amount: Double) in
            let days = MarketDay.calendar.dateComponents([.day], from: start, to: date).day ?? 0
            return (Double(days) / 365, (flows[date] ?? 0).number)
        }
        func npv(_ logRate: Double) -> Double {
            terms.reduce(0) { $0 + $1.amount * exp(-logRate * $1.years) }
        }
        var low = -10.0
        var previous = npv(low)
        var bracket: (Double, Double)?
        guard previous.isFinite else { return nil }
        for step in 1...200 {
            let high = Double(step - 100) / 10
            let value = npv(high)
            guard value.isFinite else { return nil }
            // A sampled zero can also be a repeated root with no sign reversal.
            if value == 0 || (previous != 0 && (previous < 0) != (value < 0)) {
                guard bracket == nil else { return nil }
                bracket = value == 0 ? (high, high) : (low, high)
            }
            previous = value
            low = high
        }
        guard var (lower, upper) = bracket else { return nil }
        for _ in 0..<60 {
            let mid = (lower + upper) / 2
            if npv(mid) < 0 { upper = mid } else { lower = mid }
        }
        return expm1((lower + upper) / 2)
    }
}

extension InvestmentTrade {
    // Retain repeated identical fills within a file while tolerating overlapping downloads.
    static func additions(_ incoming: [Self], existing: [Self]) -> [Self] {
        struct Fill: Hashable {
            let key: InvestmentKey
            let day: Date
            let kind: Kind
            let shares, amount: Decimal
            init(_ row: InvestmentTrade) {
                key = row.key
                day = row.day
                kind = row.kind
                shares = row.shares
                amount = row.amount
            }
        }
        var counts = Dictionary(grouping: existing, by: Fill.init).mapValues(\.count)
        return incoming.filter { row in
            let fill = Fill(row)
            guard let count = counts[fill], count > 0 else { return true }
            counts[fill] = count - 1
            return false
        }
    }
}
