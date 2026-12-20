import Foundation

enum PerformancePeriod: Int, CaseIterable, Identifiable {
    case month = 1, quarter = 3, half = 6, year = 12
    case twoYears = 24, threeYears = 36, fiveYears = 60, tenYears = 120
    var id: Self { self }
    var label: String { rawValue >= 12 ? "\(rawValue / 12)Y" : "\(rawValue)M" }

    func start(ending end: Date) -> Date {
        MarketDay.calendar.date(byAdding: .month, value: -rawValue, to: end) ?? end
    }
}

struct PerformancePoint: Identifiable {
    var id: Date { day }
    let day: Date
    let portfolio: Double
    let benchmark: Double?
}

struct PortfolioPerformance {
    private(set) var points: [PerformancePoint] = []
    private(set) var beta: Double?
    private(set) var maxDrawdown: Double?
    private(set) var volatility: Double?
    private(set) var riskScore: Int?
    private(set) var dailyCount = 0
    private(set) var unavailable: String?
    private(set) var shortened = false

    init(analysis: PortfolioAnalysis, securities: [String: MarketSecurity], period: PerformancePeriod) {
        guard analysis.supportsWeights else {
            unavailable = "Modeling requires a positive total and a value of zero or more for every position."
            return
        }

        var weights: [String: Double] = [:]
        var missing = Set<String>()
        for row in analysis.positions where row.asset != .cash {
            guard let value = row.value, value > 0 else { continue }
            guard let ticker = row.holding.ticker, let series = securities[ticker], series.history.count > 1 else {
                let original = row.holding.key
                if let ticker = row.holding.ticker, ticker != original {
                    missing.insert("\(original) (\(ticker))")
                } else {
                    missing.insert(original)
                }
                continue
            }
            weights[ticker, default: 0] += (value / analysis.total).number
        }
        guard missing.isEmpty else {
            unavailable = "Missing price history for " + missing.sorted().joined(separator: ", ") +
                ". Choose Refresh prices to load daily data."
            return
        }

        let benchmark = securities[MarketDataClient.benchmark]?.history ?? [:]
        let assets = weights.compactMap { ticker, weight in
            securities[ticker].map { (weight: weight, history: $0.history) }
        }
        var days = Set(benchmark.keys)
        if benchmark.count < 2, let first = assets.first { days = Set(first.history.keys) }
        for asset in assets { days.formIntersection(asset.history.keys) }
        guard let end = days.max() else {
            unavailable = "Refresh market data for trading days shared by the holdings and S&P 500."
            return
        }
        let start = period.start(ending: end)
        let dates = days.filter { $0 >= start }.sorted()
        guard dates.count > 1, let first = dates.first else {
            unavailable = "At least two common trading days are required."
            return
        }

        shortened = first.timeIntervalSince(start) > 7 * 86_400
        // Buy today's weights at the start of the window, reinvest distributions and leave cash flat.
        let base = benchmark[first]
        for day in dates {
            var change = 0.0
            for asset in assets {
                guard let close = asset.history[day], let initial = asset.history[first],
                      initial > 0, close > 0, (close / initial).isFinite else {
                    points = []
                    unavailable = "A price series is invalid. Refresh market data."
                    return
                }
                change += asset.weight * (close / initial - 1)
            }
            let indexReturn = base.flatMap { initial in benchmark[day].map { $0 / initial - 1 } }
            points.append(PerformancePoint(day: day, portfolio: change, benchmark: indexReturn))
        }
        maxDrawdown = RiskCalculator.maxDrawdown(values: points.map { 1 + $0.portfolio })

        // Do not treat a return spanning a missing session as a single daily return.
        let sessions = Dictionary(uniqueKeysWithValues: benchmark.keys.sorted().enumerated().map { ($1, $0) })
        var portfolioReturns: [Double] = []
        var marketReturns: [Double] = []
        for (prior, next) in zip(points, points.dropFirst()) {
            guard let a = sessions[prior.day], let b = sessions[next.day], b == a + 1,
                  let previous = prior.benchmark, let current = next.benchmark else { continue }
            portfolioReturns.append((1 + next.portfolio) / (1 + prior.portfolio) - 1)
            marketReturns.append((1 + current) / (1 + previous) - 1)
        }
        dailyCount = portfolioReturns.count
        guard dailyCount >= 20 else { return }
        beta = RiskCalculator.beta(returns: portfolioReturns, benchmark: marketReturns)
        volatility = RiskCalculator.annualizedVolatility(returns: portfolioReturns)
        if let volatility, let maxDrawdown {
            riskScore = RiskCalculator.riskScore(volatility: volatility, drawdown: maxDrawdown)
        }
    }
}
