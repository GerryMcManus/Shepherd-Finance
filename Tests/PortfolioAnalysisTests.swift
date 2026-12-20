import SwiftUI
import XCTest
@testable import LocalFinanceApp

final class PortfolioAnalysisTests: XCTestCase {
    private let account = UUID()
    private let day = MarketDay.date(Date(timeIntervalSince1970: 1_704_215_000))

    private func position(_ symbol: String, value: Decimal, basis: Decimal? = nil, shares: Decimal? = nil,
                          id: UUID? = nil) -> Holding {
        Holding(accountID: id ?? account, symbol: symbol, name: symbol, quantity: shares, costBasis: basis,
                marketPrice: nil, currentValue: value)
    }

    private func market(_ symbol: String, closes: [Double] = [], profile: SecurityProfile? = nil) -> MarketSecurity {
        var history: [Date: Double] = [:]
        for (index, price) in closes.enumerated() {
            history[day.addingTimeInterval(Double(index) * 86400)] = price
        }
        return MarketSecurity(symbol: symbol, price: 25, asOf: day, fetchedAt: day, instrument: "EQUITY",
                              history: history, profile: profile)
    }

    func testGainsRespectMissingInputsAndReimport() throws {
        let rows = [position("AAA", value: 120, basis: 150, shares: 5),
                    position("AAA", value: 70, id: UUID()),
                    position("BBB", value: 20, basis: 0),
                    position("CASH**", value: 10)]
        var data = PortfolioData(securities: ["AAA": market("AAA")])
        let model = PortfolioAnalysis(holdings: rows, data: data)
        XCTAssertEqual(model.total, 225)
        XCTAssertEqual(model.basisCount, 2)
        XCTAssertEqual(model.gain, -5)
        XCTAssertEqual(try XCTUnwrap(model.gainRate), -5.0 / 150, accuracy: 0.00001)
        XCTAssertEqual(model.positions[0].gain, -25)
        XCTAssertNil(model.positions[1].gain)
        XCTAssertNil(model.positions[1].quoteDate)
        XCTAssertNil(model.positions[2].gainRate)
        XCTAssertEqual(model.positions[3].asset, .cash)
        XCTAssertNil(rows.last?.ticker)
        data.records = [PortfolioRecord(accountID: account, importedAt: day.addingTimeInterval(30), value: 150)]
        XCTAssertEqual(PortfolioAnalysis(holdings: rows, data: data).total, 220)
        XCTAssertNil(PortfolioAnalysis(holdings: [rows[1]], data: data).gain)
    }

    func testPartialLookThroughAndRepeatedFundsAcrossAccounts() throws {
        let a = SecurityProfile(asset: .equity, sectors: ["Health": 0.50],
                                constituents: ["A": 0.5, "B": 0.3])
        let b = SecurityProfile(asset: .equity, sectors: ["Health": 0.2, "Technology": 0.6],
                                constituents: ["A": 0.2, "B": 0.5, "C": 0.1])
        let rows = [position("ONE", value: 10), position("one", value: 30, id: UUID()),
                    position("TWO", value: 50), position("CASH", value: 10)]
        let data = PortfolioData(securities: ["ONE": market("ONE", profile: a), "TWO": market("TWO", profile: b)])
        let model = PortfolioAnalysis(holdings: rows, data: data)
        XCTAssertEqual(model.overlaps.count, 1)
        XCTAssertEqual(model.overlaps.first?.weight, 0.5)
        XCTAssertEqual(model.overlaps.first?.shared.map(\.label), ["B", "A"])
        XCTAssertEqual(model.allocation.map(\.weight), [0.9, 0.1])
        let weights = Dictionary(uniqueKeysWithValues: model.sectors.map { ($0.label, $0.weight) })
        XCTAssertEqual(try XCTUnwrap(weights["Health"]), 0.30, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(weights["Technology"]), 0.30, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(weights["Unclassified"]), 0.30, accuracy: 1e-8)
        XCTAssertEqual(weights.values.reduce(0, +), 1, accuracy: 1e-8)
    }

    func testTargetsAndOverrides() throws {
        let targets = try XCTUnwrap(AllocationPreferences.parseTargets([.bonds: "59.99", .equity: "40.01"]))
        let preferences = AllocationPreferences(classes: ["AAA": .bonds], targets: targets)
        XCTAssertTrue(preferences.valid)
        XCTAssertEqual(targets[.equity], 4_001)
        XCTAssertFalse(AllocationPreferences(targets: [.cash: 9_999]).valid)
        XCTAssertTrue(AllocationPreferences().valid)
        for invalid in ["-5", "100.01", "3.123", "10x"] {
            XCTAssertNil(AllocationPreferences.parseTargets([.equity: invalid]))
        }
        let model = PortfolioAnalysis(holdings: [position("AAA", value: 100)], data: PortfolioData(preferences: preferences))
        XCTAssertEqual(model.allocation.map(\.weight), [0, 1])
        XCTAssertEqual(RiskCalculator.drift(current: 0.25, target: 0.3), -0.05, accuracy: 1e-8)
        XCTAssertFalse(PortfolioAnalysis(holdings: [position("AA", value: -10), position("BB", value: 40)],
                                         data: PortfolioData()).supportsWeights)
    }

    func testBenchmarkMatchesDatesAndExcludesGapsFromDailyStatistics() throws {
        let rows = [position("A", value: 50), position("B", value: 25), position("CASH", value: 25)]
        let prices = [100.0, 120.0, 90.0] + (0..<24).map { Double(100 + $0 % 3) }
        let index = MarketDataClient.benchmark
        var quotes = ["A": market("A", closes: prices), "B": market("B", closes: prices),
                      index: market(index, closes: prices)]
        quotes["B"]?.history.removeValue(forKey: day.addingTimeInterval(6 * 86400))
        let analysis = PortfolioAnalysis(holdings: rows, data: PortfolioData(securities: quotes))
        let model = PortfolioPerformance(analysis: analysis, securities: quotes, period: .year)
        XCTAssertEqual(model.points.count, prices.count - 1)
        XCTAssertEqual(model.dailyCount, prices.count - 3)
        XCTAssertEqual(model.points[1].portfolio, 0.15, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(model.points[1].benchmark), 0.2, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(model.maxDrawdown), (0.925 - 1.15) / 1.15, accuracy: 1e-8)
        XCTAssertNotNil(model.riskScore)
        XCTAssertNotNil(model.beta)
        quotes["B"] = nil
        let missing = PortfolioPerformance(analysis: analysis, securities: quotes, period: .year)
        XCTAssertTrue(missing.points.isEmpty)
        XCTAssertNil(missing.beta)
        XCTAssertNil(missing.riskScore)
    }

    func testRiskStatisticsAndShortWindows() throws {
        XCTAssertEqual(try XCTUnwrap(RiskCalculator.beta(returns: [-0.2, 0.4, 0.2], benchmark: [-0.1, 0.2, 0.1])), 2, accuracy: 1e-8)
        XCTAssertNil(RiskCalculator.beta(returns: [1, 2], benchmark: [3, 3]))
        XCTAssertNil(RiskCalculator.beta(returns: [1, 2], benchmark: [1]))
        XCTAssertEqual(RiskCalculator.maxDrawdown(values: [100, 120, 60, 180, 100]), -0.5)
        XCTAssertEqual(try XCTUnwrap(RiskCalculator.annualizedVolatility(returns: [0.01, -0.01, 0])), 0.01 * sqrt(252.0), accuracy: 1e-8)
        XCTAssertEqual(RiskCalculator.riskScore(volatility: 0.2, drawdown: -0.25), 50)
        XCTAssertEqual(RiskCalculator.riskScore(volatility: 2, drawdown: -0.9), 100)
        let quotes = ["A": market("A", closes: [15, 25]), MarketDataClient.benchmark: market("INDEX", closes: [5, 4])]
        let analysis = PortfolioAnalysis(holdings: [position("A", value: 50)], data: PortfolioData())
        let model = PortfolioPerformance(analysis: analysis, securities: quotes, period: .month)
        XCTAssertNil(model.beta)
        XCTAssertNil(model.riskScore)
        XCTAssertEqual(model.maxDrawdown, 0)
    }

    func testRecordSeriesCarriesForwardOnlyAfterAllAccountsHaveData() {
        let other = UUID()
        let rows = [position("A", value: 30), position("B", value: 100, id: other)]
        let records = [
            PortfolioRecord(accountID: account, importedAt: day, value: 20),
            PortfolioRecord(accountID: other, importedAt: day.addingTimeInterval(86400), value: 100),
            PortfolioRecord(accountID: account, importedAt: day.addingTimeInterval(172800), value: 30)
        ]
        let model = PortfolioAnalysis(holdings: rows, data: PortfolioData())
        XCTAssertEqual(model.recordedValues(records).map(\.value), [120, 130])
        XCTAssertEqual(PortfolioAnalysis(holdings: [rows[0]], data: PortfolioData()).recordedValues(records).map(\.value), [20, 30])
    }
}

extension PortfolioAnalysisTests {
    func testCategoryDrilldownGroupsAccountsAndRanksByValue() throws {
        let tech = SecurityProfile(asset: .equity, sectors: ["Technology": 1])
        let fund = MarketSecurity(symbol: "ETF", price: 25, asOf: day, fetchedAt: day, instrument: "ETF",
                              history: [:], profile: tech)
        let data = PortfolioData(securities: ["ABC": market("ABC", profile: tech), "XYZ": market("XYZ", profile: tech),
                                               "ETF": fund])
        let rows = [position("ABC", value: 20), position("abc", value: 80, id: UUID()),
                    position("XYZ", value: 90), position("ETF", value: 150),
                    position("UNKNOWN", value: 15), position("CASH", value: 1000)]
        let groups = PortfolioAnalysis(holdings: rows, data: data).stockCategories
        XCTAssertEqual(groups.map(\.label), ["Technology", "ETFs", "Unclassified"])
        XCTAssertEqual(groups.map(\.value), [190, 150, 15])
        XCTAssertEqual(groups[0].members.map(\.label), ["ABC", "XYZ"])
        XCTAssertEqual(groups[0].members.map(\.value), [100, 90])
        let scoped = PortfolioAnalysis(holdings: rows.filter { $0.accountID == account }, data: data)
        XCTAssertEqual(scoped.stockCategories.first?.label, "ETFs")
        XCTAssertEqual(scoped.stockCategories[1].members.map(\.label), ["XYZ", "ABC"])
    }

    @MainActor func testSliceHitRegions() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        let quarter = RingSlice(start: -90, end: 0).path(in: rect)
        XCTAssertTrue(quarter.contains(CGPoint(x: 155, y: 45)))
        XCTAssertFalse(quarter.contains(CGPoint(x: 45, y: 45)))
        XCTAssertFalse(quarter.contains(CGPoint(x: 100, y: 100)))
        let whole = RingSlice(start: -90, end: 270).path(in: rect)
        XCTAssertTrue(whole.contains(CGPoint(x: 40, y: 150)))
        XCTAssertFalse(whole.contains(CGPoint(x: 100, y: 100)))
    }
}
