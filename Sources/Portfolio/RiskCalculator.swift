import Foundation

enum RiskCalculator {
    static func beta(returns: [Double], benchmark: [Double]) -> Double? {
        guard returns.count == benchmark.count, returns.count > 1,
              benchmark.min() != benchmark.max() else { return nil }
        let meanR = returns.reduce(0, +) / Double(returns.count)
        let meanB = benchmark.reduce(0, +) / Double(benchmark.count)
        let variance = benchmark.reduce(0) { $0 + pow($1 - meanB, 2) }
        guard variance > 0 else { return nil }
        let covariance = zip(returns, benchmark).reduce(0) { $0 + ($1.0 - meanR) * ($1.1 - meanB) }
        return covariance / variance
    }

    static func maxDrawdown(values: [Double]) -> Double {
        var peak = -Double.infinity
        var worst = 0.0
        for value in values {
            peak = max(peak, value)
            if peak > 0 { worst = min(worst, (value - peak) / peak) }
        }
        return worst
    }

    static func annualizedVolatility(returns: [Double]) -> Double? {
        guard returns.count > 1 else { return nil }
        let mean = returns.reduce(0, +) / Double(returns.count)
        let squared = returns.reduce(0) { $0 + pow($1 - mean, 2) }
        return sqrt(252 * squared / Double(returns.count - 1))
    }

    // An app-specific descriptive scale. Each component contributes up to 50 points.
    static func riskScore(volatility: Double, drawdown: Double) -> Int {
        let volatilityPoints = 50 * min(1, max(0, volatility / 0.40))
        let drawdownPoints = 50 * min(1, abs(drawdown) / 0.50)
        return Int((volatilityPoints + drawdownPoints).rounded())
    }

    static func drift(current: Double, target: Double) -> Double { current - target }
    static func runway(cash: Decimal, monthlyBurn: Decimal) -> Double {
        guard monthlyBurn > 0 else { return .infinity }
        return (cash / monthlyBurn).number
    }
}
