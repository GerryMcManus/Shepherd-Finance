import Foundation
enum RiskCalculator {
    static func beta(returns: [Double], benchmark: [Double]) -> Double { let pairs = Array(zip(returns, benchmark)); guard pairs.count > 1 else { return 0 }; let meanR = pairs.map(\.0).reduce(0,+) / Double(pairs.count); let meanB = pairs.map(\.1).reduce(0,+) / Double(pairs.count); let variance = pairs.map { pow($0.1 - meanB, 2) }.reduce(0,+); return variance == 0 ? 0 : pairs.map { ($0.0 - meanR) * ($0.1 - meanB) }.reduce(0,+) / variance }
    static func maxDrawdown(values: [Double]) -> Double { var peak = -Double.infinity; var worst = 0.0; for value in values { peak = max(peak, value); if peak > 0 { worst = min(worst, (value - peak) / peak) } }; return worst }
    static func drift(current: Double, target: Double) -> Double { current - target }
    static func runway(cash: Decimal, monthlyBurn: Decimal) -> Double { guard monthlyBurn > 0 else { return .infinity }; return NSDecimalNumber(decimal: cash / monthlyBurn).doubleValue }
}
