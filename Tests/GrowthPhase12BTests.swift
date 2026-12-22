import AppKit
import SwiftUI
import XCTest
@testable import LocalFinanceApp

private final class NoNetwork: URLProtocol {
    nonisolated(unsafe) static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { requests += 1; return true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

private actor SilentModel: LocalModelProvider {
    private(set) var prompts = 0
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) async throws -> String { prompts += 1; throw ModelError.offline }
}

/// Fictional holdings, prices and stock history. "Today" is 21 December 2026.
@MainActor
final class GrowthPhase12BTests: XCTestCase {
    nonisolated private static let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    nonisolated private static let today = LedgerDay(year: 2026, month: 12, day: 21)!
    nonisolated private static let now = today.startOfDay(in: LedgerCalendar.gmt).addingTimeInterval(43_200)
    nonisolated private static let key = Data(repeating: 7, count: 32)
    nonisolated private static func month(_ year: Int, _ month: Int) -> LedgerYearMonth { LedgerYearMonth(year: year, month: month)! }
    nonisolated private static let last = month(2026, 11).index

    private let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 100_000)
    private let ira = Account(name: "Demo IRA", institution: "Demo", kind: .retirement, balance: 50_000)
    private var directory: URL!

    override func setUp() async throws { directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    // MARK: Fixtures

    /// Random fictional months with an average and a spread.
    nonisolated private static func random(_ months: ClosedRange<Int>, mean: Double, deviation: Double, seed: Int) -> [Int: Double] {
        var random = GoalRandom(seed: seed, trial: 0)
        return Dictionary(uniqueKeysWithValues: months.map { ($0, max(-0.35, mean + deviation * random.normal())) })
    }
    nonisolated private static let stocks = random(month(1950, 1).index...last, mean: 0.009, deviation: 0.043, seed: 5)
    nonisolated private static let file = StockHistory(name: "fictional.csv", importedAt: now, returns: stocks)

    /// One price on the last day of each month.
    private func security(_ symbol: String, _ returns: [Int: Double], asset: AssetClass, price: Decimal = 100) -> MarketSecurity {
        let months = returns.keys.sorted()
        var level = 100.0, history: [Date: Double] = [:]
        func add(_ month: Int) {
            let day = LedgerYearMonth(index: month).lastDay
            history[MarketDay.calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))!] = level
        }
        if let first = months.first { add(first - 1) }
        for month in months { level *= 1 + returns[month]!; add(month) }
        return MarketSecurity(symbol: symbol, price: price, asOf: Self.now, fetchedAt: Self.now, instrument: "ETF", history: history, profile: SecurityProfile(asset: asset))
    }
    private func holding(_ symbol: String, _ value: Decimal, account: Account? = nil, name: String = "Fictional") -> Holding {
        Holding(accountID: (account ?? brokerage).id, symbol: symbol, name: name, quantity: nil, costBasis: nil, marketPrice: nil, currentValue: value)
    }
    private func recent(_ source: [Int: Double], months: Int = 119) -> [Int: Double] { source.filter { $0.key > Self.last - months } }
    private func snapshot(_ holdings: [Holding], _ securities: [MarketSecurity], file: StockHistory? = GrowthPhase12BTests.file, targets: [AssetClass: Int] = [:], currencies: [UUID: String?] = [:]) -> FinancialLedgerSnapshot {
        var data = PortfolioData()
        data.securities = Dictionary(uniqueKeysWithValues: securities.map { ($0.symbol, $0) })
        data.preferences.targets = targets
        data.stockHistory = file
        return FinancialLedgerSnapshot(accounts: [brokerage, ira], holdings: holdings, portfolio: data, accountCurrencies: currencies)
    }
    /// 60% in a stock index fund, 30% in bonds, 10% in cash.
    private func typical(targets: [AssetClass: Int] = [:], file: StockHistory? = GrowthPhase12BTests.file) -> FinancialLedgerSnapshot {
        let bonds = recent(PublicMarketHistory.bundled.bonds)
        return snapshot([holding("STK", 60_000), holding("BND", 30_000), holding("SPAXX", 10_000)], [security("STK", recent(Self.stocks), asset: .equity), security("BND", bonds, asset: .bonds)], file: file, targets: targets)
    }
    private func estimate(_ snapshot: FinancialLedgerSnapshot, _ overrides: GrowthOverrides = GrowthOverrides(), accounts: Set<UUID>? = nil, history: PublicMarketHistory = .bundled) throws -> GrowthEstimate {
        try GrowthEstimate.read(snapshot, accountIDs: accounts, overrides: overrides, now: Self.now, policy: Self.policy, publicHistory: history)
    }
    private func ask(_ amount: Decimal = 20_000, _ date: LedgerYearMonth = GrowthPhase12BTests.month(2031, 12), monthly: Decimal = 0) -> GrowthRequest {
        GrowthRequest(amount: amount, date: date, monthly: monthly, trials: 2_000, seed: 7)
    }
    /// The same change every month, for stocks, bonds, bills and prices.
    private func flat(stock: Double, yield: Double, inflation: Double) -> (StockHistory, PublicMarketHistory) {
        let first = Self.month(1990, 1).index
        let rows = (first...Self.last).map { month in "\(LedgerYearMonth(index: month)) \(100 * pow(1 + inflation, Double(month - first))) \(yield) 0" }
        return (StockHistory(name: "flat.csv", importedAt: Self.now, returns: Dictionary(uniqueKeysWithValues: (first...Self.last).map { ($0, stock) })), PublicMarketHistory(table: rows.joined(separator: "\n")))
    }
    private func refusal(_ snapshot: FinancialLedgerSnapshot, _ overrides: GrowthOverrides = GrowthOverrides(), line: UInt = #line) -> GrowthError? {
        do { _ = try estimate(snapshot, overrides); XCTFail("Expected a refusal", line: line); return nil } catch { return error as? GrowthError }
    }

    // MARK: Data

    func testBundledDataIsCompleteAndMatchesKnownValues() throws {
        let data = PublicMarketHistory.bundled, gap = Self.month(2025, 10).index
        XCTAssertEqual(BundledMarketData.table.split(separator: "\n").count, 884)
        XCTAssertEqual(data.bonds.count, 883); XCTAssertEqual(data.cash.count, 883)
        // BLS published nothing for October 2025, so neither that month nor the next has a change.
        XCTAssertEqual(data.inflation.count, 881)
        XCTAssertNil(data.inflation[gap]); XCTAssertNil(data.inflation[gap + 1])
        XCTAssertEqual(try XCTUnwrap(data.inflation[Self.month(2026, 11).index]), 336.040 / 337.511 - 1, accuracy: 1e-12)
        // A steady yield earns its coupon. A rising one loses about its duration.
        XCTAssertEqual(PublicMarketHistory.bondReturn(from: 0.06, to: 0.06), 0.005, accuracy: 1e-12)
        XCTAssertEqual(PublicMarketHistory.bondReturn(from: 0.05, to: 0.06), 0.05 / 12 - 0.0738, accuracy: 0.0005)
        XCTAssertEqual(pow(1 + PublicMarketHistory.billReturn(0.05), 12) - 1, 0.0525, accuracy: 0.0005)
        XCTAssertEqual(MonthlyMath.monthlyDeviation(yearlyReturn: 0.07, volatility: MonthlyMath.yearlyVolatility(mean: MonthlyMath.monthlyReturn(0.07), deviation: 0.04)), 0.04, accuracy: 1e-9)
    }

    func testStockFilesAreReadStrictly() throws {
        func read(_ text: String) throws -> StockHistory { try StockHistoryFile.parse(Data(text.utf8), name: "f.csv", now: Self.now) }
        let months = (0..<300).map { LedgerYearMonth(index: Self.month(1995, 1).index + $0) }
        let french = "Notes about the file\n\n,Mkt-RF,SMB,HML,RF\n" + months.map { "\($0.year)\(String(format: "%02d", $0.month)),  1.00,  0.1, 0.2,  0.25" }.joined(separator: "\n") + "\n\n Annual Factors\n,Mkt-RF,SMB,HML,RF\n1995,30,1,1,5\n"
        let one = try read(french)
        XCTAssertEqual(one.returns.count, 300)
        XCTAssertEqual(try XCTUnwrap(one.returns[months[0].index]), 0.0125, accuracy: 1e-12)
        let percent = try read("month,return_percent\n" + months.map { "\($0),1.25" }.joined(separator: "\n"))
        XCTAssertEqual(percent.returns, one.returns)
        let index = try read("month,total_return_index\n" + months.enumerated().map { "\($1)-28,\(pow(1.0125, Double($0)))" }.joined(separator: "\r\n"))
        XCTAssertEqual(index.returns.count, 299)
        XCTAssertEqual(try XCTUnwrap(index.returns[months[9].index]), 0.0125, accuracy: 1e-9)
        for (name, text) in [("short", "month,return_percent\n1995-01,1\n1995-02,2"), ("gap", "month,return_percent\n" + months.filter { $0 != months[50] }.map { "\($0),1.25" }.joined(separator: "\n")),
                             ("fractions", "month,return_percent\n" + months.map { "\($0),0.0125" }.joined(separator: "\n")), ("layout", "date,price\n1995-01-01,5"), ("wild", "month,return_percent\n" + months.map { "\($0),90" }.joined(separator: "\n")),
                             ("missing", french.replacingOccurrences(of: "199505,  1.00", with: "199505,-99.99")), ("words", "month,return_percent\n1995-01,abc"), ("empty", "")] {
            XCTAssertThrowsError(try read(text), name) { XCTAssertTrue($0 is HistoryFileError, name) }
        }
    }

    func testCompoundedReturnIsBelowTheAverageWhenReturnsSwing() {
        let start = Self.month(2000, 1).index
        // Up 10%, down 10%, for two years: 0.99 multiplied 12 times over 24 months.
        let history = StockHistory(name: "swing", importedAt: Self.now, returns: Dictionary(uniqueKeysWithValues: (0..<24).map { (start + $0, $0.isMultiple(of: 2) ? 0.1 : -0.1) }))
        XCTAssertEqual(history.compoundYear, pow(0.99, 6) - 1, accuracy: 1e-12)
        XCTAssertEqual(history.averageYear, 0, accuracy: 1e-12)
    }

    func testMonthlyReturnsSkipUnfinishedAndMissingMonths() {
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date { MarketDay.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))! }
        let prices = [date(2026, 6, 30): 100.0, date(2026, 7, 10): 1, date(2026, 7, 31): 110, date(2026, 8, 12): 500, date(2026, 9, 30): 120, date(2026, 10, 30): 132, date(2026, 11, 30): 66, date(2026, 12, 18): 999]
        let found = MonthlyMath.returns(prices, before: Self.today.yearMonth)
        XCTAssertEqual(found.keys.sorted(), [Self.month(2026, 7).index, Self.month(2026, 10).index, Self.month(2026, 11).index])
        XCTAssertEqual(found[Self.month(2026, 11).index]!, -0.5, accuracy: 1e-12)
    }

    // MARK: Engine

    func testConstantHistoryMatchesHandCalculation() throws {
        let (file, history) = flat(stock: 0.01, yield: 6, inflation: 0.002)
        let own = Dictionary(uniqueKeysWithValues: ((Self.last - 59)...Self.last).map { ($0, 0.01) })
        let ledger = snapshot([holding("STK", 60_000), holding("BND", 40_000)], [security("STK", own, asset: .equity), security("BND", own.mapValues { _ in 0.005 }, asset: .bonds)], file: file)
        let found = try estimate(ledger, history: history)
        // 60% at 1% and 40% at 0.5% is 0.8% a month.
        let g = 1.008, n = 24.0, start = 100_000 * pow(g, n), added = 500 * (pow(g, n) - 1) / (g - 1), growth = start + added - 100_000 - 12_000
        var request = ask(Decimal(growth.rounded(.down)), Self.month(2028, 12), monthly: 500)
        var result = try GrowthComparison.run(request, estimate: found)
        XCTAssertEqual(result.averageReturn, pow(g, 12) - 1, accuracy: 1e-9)
        XCTAssertEqual(result.volatility, 0, accuracy: 1e-5)
        for band in result.current.end.bands { XCTAssertEqual(band, start + added, accuracy: 0.01) }
        XCTAssertEqual(result.current.middleGrowth, growth, accuracy: 0.01)
        XCTAssertEqual([result.current.successes, result.current.losses], [2_000, 0])
        XCTAssertEqual([result.current.low, result.current.high, result.current.typicalFall], [1, 1, 0])
        XCTAssertEqual(result.current.end.putIn, 112_000, accuracy: 1e-6)
        XCTAssertEqual(result.secondMethod, GrowthComparison.SecondMethod(odds: 1, disagrees: false))
        request.amount = Decimal(growth.rounded(.down)) + 1
        XCTAssertEqual(try GrowthComparison.run(request, estimate: found).current.successes, 0)
        // Today’s money divides by prices, and contributions by prices when they were made.
        request.todaysMoney = true
        result = try GrowthComparison.run(request, estimate: found)
        let real = (start + added) / pow(1.002, n), putIn = 100_000 + (1...24).reduce(0) { $0 + 500 / pow(1.002, Double($1)) }
        XCTAssertEqual(result.current.end.bands[2], real, accuracy: 0.01)
        XCTAssertEqual(result.current.end.putIn, putIn, accuracy: 0.01)
        XCTAssertEqual(result.current.middleGrowth, real - putIn, accuracy: 0.01)
        XCTAssertTrue(result.headline.contains("in today’s money"))
    }

    func testContributionsNeverCountAsGrowth() throws {
        // Nothing earns anything, so contributions alone can’t reach a growth amount.
        let (file, history) = flat(stock: 0, yield: 0, inflation: 0)
        let own = Dictionary(uniqueKeysWithValues: ((Self.last - 59)...Self.last).map { ($0, 0.0) })
        let ledger = snapshot([holding("STK", 10_000)], [security("STK", own, asset: .equity)], file: file), found = try estimate(ledger, history: history)
        var request = ask(1, monthly: 1_000)
        var result = try GrowthComparison.run(request, estimate: found)
        XCTAssertEqual(result.current.successes, 0)
        XCTAssertEqual(result.contributed, 60_000)
        XCTAssertTrue(result.headline.contains("which isn’t counted as growth"))
        // They do help reach a total.
        (request.kind, request.amount) = (.balance, 70_000)
        result = try GrowthComparison.run(request, estimate: found)
        XCTAssertEqual(result.current.successes, 2_000)
        XCTAssertEqual(result.current.middleGrowth, 0, accuracy: 1e-6)
    }

    func testSeedsRepeatAndContributionsAreSeparate() throws {
        let found = try estimate(typical()), first = try GrowthComparison.run(ask(), estimate: found), again = try GrowthComparison.run(ask(), estimate: estimate(typical()))
        for (one, two) in zip(first.mixes, again.mixes) { XCTAssertEqual(one.run, two.run); XCTAssertEqual(one.weights, two.weights) }
        XCTAssertEqual(first.headline, again.headline)
        var other = ask()
        other.seed = 8
        XCTAssertNotEqual(try GrowthComparison.run(other, estimate: found).current.end.bands, first.current.end.bands)
        let run = first.current
        XCTAssertLessThan(run.low, run.odds); XCTAssertGreaterThan(run.high, run.odds)
        XCTAssertEqual(run.end.bands, run.end.bands.sorted())
        XCTAssertGreaterThan(run.badFall, run.typicalFall)
        // Falls are measured before contributions, so adding money can’t hide them.
        let saving = try GrowthComparison.run(ask(monthly: 1_000), estimate: found).current
        XCTAssertEqual(saving.typicalFall, run.typicalFall)
        XCTAssertGreaterThan(saving.end.bands[2] - run.end.bands[2], 60_000)
        XCTAssertGreaterThan(saving.successes, run.successes)
        // A typed average with no swings around it gives certainty in the first method and the second.
        XCTAssertNotNil(first.secondMethod)
    }

    func testHoldingsThatFallTogetherStillDo() throws {
        // Two funds with their own shared swings, against a pair whose swings cancel.
        let months = (Self.last - 118)...Self.last, noise = Self.random(months, mean: 0, deviation: 0.05, seed: 9), base = recent(Self.stocks)
        let up = security("UPA", base.merging(noise) { $0 + $1 }, asset: .equity), twin = security("UPB", base.merging(noise) { $0 + $1 }, asset: .equity), mirror = security("DNB", base.merging(noise) { $0 - $1 }, asset: .equity)
        let together = try estimate(snapshot([holding("UPA", 500), holding("UPB", 500)], [up, twin])), apart = try estimate(snapshot([holding("UPA", 500), holding("DNB", 500)], [up, mirror]))
        let both = try together.returns(for: [.equity: 1]), hedged = try apart.returns(for: [.equity: 1])
        XCTAssertEqual(MonthlyMath.deviation(both.own), 0.05, accuracy: 0.008)
        XCTAssertLessThan(MonthlyMath.deviation(hedged.own), 0.002)
        let one = try GrowthComparison.run(ask(100), estimate: together).current, two = try GrowthComparison.run(ask(100), estimate: apart).current
        XCTAssertGreaterThan(one.typicalFall, two.typicalFall + 0.05)
        // Stocks and bonds keep the months they shared.
        let mixed = try estimate(typical()), returns = try mixed.returns(for: [.equity: 0.5, .bonds: 0.5]), pick = 300
        let month = mixed.months[pick], stock = Self.stocks[month]!, bond = PublicMarketHistory.bundled.bonds[month]!
        let averages = mixed.positions.filter { $0.asset != .cash }.map { MonthlyMath.monthlyReturn($0.usedAverage) - MonthlyMath.monthlyReturn(mixed.classes.first { $0.kind == ($0.kind == .cash ? .cash : $0.kind) }!.average) }
        XCTAssertEqual(averages.count, 2)
        let classMeans = [LongClass.stocks, .bonds].map { kind in MonthlyMath.monthlyReturn(mixed.classes.first { $0.kind == kind }!.average) }
        let usedMeans = [AssetClass.equity, .bonds].map { asset in MonthlyMath.monthlyReturn(mixed.positions.first { $0.asset == asset }!.usedAverage) }
        XCTAssertEqual(returns.market[pick], 0.5 * (stock + usedMeans[0] - classMeans[0]) + 0.5 * (bond + usedMeans[1] - classMeans[1]), accuracy: 1e-6)
    }

    func testAveragesArePulledTowardTheClass() throws {
        // An index fund keeps its own record. A noisy stock that beat the market by 24% a year barely does.
        let months = (Self.last - 118)...Self.last, swings = Self.random(months, mean: 0, deviation: 0.09, seed: 11), center = MonthlyMath.mean(swings), noise = swings.mapValues { $0 - center + 0.018 }, base = recent(Self.stocks)
        let found = try estimate(snapshot([holding("STK", 900), holding("HOT", 100)], [security("STK", base, asset: .equity), security("HOT", base.merging(noise) { $0 + $1 }, asset: .equity)]))
        let index = found.positions[0], hot = found.positions[1], market = found.classes.first { $0.kind == .stocks }!.average
        XCTAssertEqual(index.trust, 1, accuracy: 1e-6); XCTAssertEqual(index.usedAverage, market, accuracy: 1e-6); XCTAssertEqual(index.sensitivity, 1, accuracy: 1e-6)
        XCTAssertLessThan(hot.trust, 0.1)
        XCTAssertGreaterThan(hot.ownAverage!, hot.classAverage! + 0.1)
        XCTAssertLessThan(hot.usedAverage, market + 0.03)
        // A balanced fund is matched to a blend of stocks and bonds.
        let bonds = PublicMarketHistory.bundled.bonds, blend = base.reduce(into: [Int: Double]()) { $0[$1.key] = 0.6 * $1.value + 0.4 * bonds[$1.key]! }
        let mixed = try estimate(snapshot([holding("BAL", 1_000)], [security("BAL", blend, asset: .mixed)])).positions[0]
        XCTAssertEqual(mixed.stockShare, 0.6, accuracy: 1e-6)
    }

    // MARK: Gaps

    func testMissingAndShortHistoriesAreReportedOrRefused() throws {
        let stock = security("STK", recent(Self.stocks), asset: .equity), new = security("NEW", recent(Self.stocks, months: 11), asset: .equity)
        let found = try estimate(snapshot([holding("STK", 8_500), holding("NEW", 1_000), holding("ODD/1", 500)], [stock, new]))
        XCTAssertEqual(found.missingShare, 0.15, accuracy: 1e-9)
        XCTAssertEqual(found.covered, 8_500)
        guard case .leftOut(let why) = found.positions[1].status else { return XCTFail() }
        XCTAssertTrue(why.contains("Only 11 months"), why)
        XCTAssertTrue(found.notes.contains { $0.contains("15%") && $0.contains("NEW") && $0.contains("ODD/1") }, "\(found.notes)")
        let result = try GrowthComparison.run(ask(1_000), estimate: found)
        XCTAssertTrue(result.headline.contains("covering 85% of the portfolio") && result.headline.contains("to Nov 2026"), result.headline)
        XCTAssertEqual(result.current.points[0].bands[2], 8_500)
        // Past the limit, there is no result at all.
        let error = refusal(snapshot([holding("STK", 7_000), holding("NEW", 3_000)], [stock, new]))
        XCTAssertTrue(error?.errorDescription?.contains("30% of this portfolio has no usable history") ?? false)
        XCTAssertEqual(error?.needsStockHistory, false)
        // Funds that never overlapped can’t be drawn together. The older one is left out.
        let old = security("OLD", Self.stocks.filter { $0.key < Self.last - 118 && $0.key > Self.last - 200 }, asset: .equity)
        let split = try estimate(snapshot([holding("STK", 9_000), holding("OLD", 1_000)], [stock, old]))
        XCTAssertEqual(split.positions.map { $0.status == .used }, [true, false])
    }

    func testCashUnsupportedAndCurrencies() throws {
        // Cash needs no prices and no stock file.
        let cash = try estimate(snapshot([holding("SPAXX", 10_000)], [], file: nil)), result = try GrowthComparison.run(ask(500), estimate: cash)
        XCTAssertEqual(result.current.typicalFall, 0); XCTAssertEqual(result.current.losses, 0)
        XCTAssertNil(result.mixes[2].run); XCTAssertNotNil(result.mixes[2].problem)
        XCTAssertEqual(result.stresses[0].fall, 0)
        let gold = security("GLDX", recent(Self.stocks), asset: .other), unknown = security("WHAT", recent(Self.stocks), asset: .unknown)
        XCTAssertTrue(refusal(snapshot([holding("GLDX", 100)], [gold]))?.errorDescription?.contains("no long-run history for this kind") ?? false)
        XCTAssertTrue(refusal(snapshot([holding("WHAT", 100)], [unknown]))?.errorDescription?.contains("asset class is unknown") ?? false)
        let stock = security("STK", recent(Self.stocks), asset: .equity), rows = [holding("STK", 100), holding("STK", 100, account: ira)]
        XCTAssertTrue(refusal(snapshot(rows, [stock], currencies: [brokerage.id: "USD", ira.id: "EUR"]))?.errorDescription?.contains("mixed") ?? false)
        XCTAssertTrue(refusal(snapshot(rows, [stock], currencies: [brokerage.id: "EUR", ira.id: "EUR"]))?.errorDescription?.contains("US dollars") ?? false)
        // One account alone is fine, and the same fund in two accounts is one holding.
        XCTAssertEqual(try estimate(snapshot(rows, [stock], currencies: [brokerage.id: "USD", ira.id: "EUR"]), accounts: [brokerage.id]).total, 100)
        XCTAssertEqual(try estimate(snapshot(rows, [stock])).positions.map(\.value), [200])
        XCTAssertNotNil(refusal(snapshot([], [])))
        XCTAssertNotNil(refusal(snapshot([holding("STK", 100), holding("SHRT", -50)], [stock])))
        var blank = holding("NOVAL", 1); blank.currentValue = nil
        XCTAssertTrue(refusal(snapshot([holding("STK", 100), blank], [stock]))?.errorDescription?.contains("NOVAL") ?? false)
    }

    func testStalePricesAreFlagged() throws {
        let old = Self.stocks.filter { $0.key <= Self.last - 6 && $0.key > Self.last - 120 }, ledger = snapshot([holding("STK", 100)], [security("STK", old, asset: .equity)]), found = try estimate(ledger)
        XCTAssertTrue(found.isStale)
        XCTAssertTrue(found.notes.contains { $0.contains("saved prices end in May 2026") }, "\(found.notes)")
        XCTAssertFalse(try estimate(typical()).isStale)
        var request = ask(10); request.trials = 400
        let evidence = FinancialToolRunner(read: LedgerSnapshotRead(snapshot: ledger, revision: 1), policy: Self.policy, now: Self.now).run(FinancialToolRequest(tool: .growth, growth: request)).evidence
        XCTAssertTrue(evidence.hasStaleInputs)
    }

    func testMissingStockHistoryIsExplainedAndCanBeOverridden() throws {
        let error = refusal(typical(file: nil))
        XCTAssertEqual(error?.needsStockHistory, true)
        XCTAssertTrue(error?.errorDescription?.contains("Import a history file, or type your own") ?? false)
        XCTAssertTrue(refusal(typical(file: nil), GrowthOverrides(stockReturn: 6))?.errorDescription?.contains("fewer than five years") ?? false)
        var ledger = typical(file: nil)
        ledger.portfolio.securities[MarketDataClient.benchmark] = security(MarketDataClient.benchmark, recent(Self.stocks), asset: .equity)
        let found = try estimate(ledger, GrowthOverrides(stockReturn: 6))
        XCTAssertTrue(found.usesShortStocks)
        XCTAssertEqual(found.classes[0].average, 0.06, accuracy: 1e-9)
        XCTAssertTrue(found.notes.contains { $0.contains("No long-run stock file") })
        // Bonds keep the average of their whole record, not of the last ten years.
        XCTAssertEqual(found.classes[1].average, MonthlyMath.yearlyReturn(MonthlyMath.mean(PublicMarketHistory.bundled.bonds)), accuracy: 1e-9)
    }

    func testOverridesReplaceEstimatesAndSaySo() throws {
        let plain = try estimate(typical()), typed = try estimate(typical(), GrowthOverrides(stockReturn: 4, stockVolatility: 25, inflation: 5))
        let stock = typed.classes[0]
        XCTAssertTrue(stock.isOverridden); XCTAssertFalse(typed.classes[1].isOverridden)
        XCTAssertEqual([stock.average, stock.volatility, typed.inflationAverage], [0.04, 0.25, 0.05])
        let index = try typed.returns(for: [.equity: 1])
        XCTAssertEqual(index.yearlyReturn, 0.04, accuracy: 0.002); XCTAssertEqual(index.yearlyVolatility, 0.25, accuracy: 0.005)
        XCTAssertLessThan(try GrowthComparison.run(ask(), estimate: typed).current.odds, try GrowthComparison.run(ask(), estimate: plain).current.odds)
        XCTAssertTrue(try GrowthComparison.run(ask(), estimate: typed).notes.contains { $0.contains("US stocks: 4% average, with a value you typed") })
        XCTAssertNotNil(refusal(typical(), GrowthOverrides(stockReturn: 90)))
        XCTAssertNotNil(refusal(typical(), GrowthOverrides(inflation: .nan)))
    }

    func testInvalidInputsAreRefused() throws {
        let now = Self.today.yearMonth, found = try estimate(typical())
        XCTAssertEqual(ask().problems(today: now), [])
        let bad: [(String, (inout GrowthRequest) -> Void)] = [("amount", { $0.amount = nil }), ("zero", { $0.amount = 0 }), ("nan", { $0.amount = .nan }), ("no date", { $0.date = nil }), ("now", { $0.date = now }), ("far", { $0.date = Self.month(2067, 1) }),
            ("monthly", { $0.monthly = nil }), ("negative", { $0.monthly = -5 }), ("odds", { $0.chosenOdds = 100 }), ("no odds", { $0.chosenOdds = nil }), ("trials", { $0.trials = 0 }), ("uneven", { $0.trials = 1_001 }), ("seed", { $0.seed = -1 }), ("override", { $0.overrides.cashReturn = 99 })]
        for (name, change) in bad {
            var request = ask(); change(&request)
            XCTAssertFalse(request.problems(today: now).isEmpty, name)
            XCTAssertThrowsError(try GrowthComparison.run(request, estimate: found), name)
        }
    }

    // MARK: Mixes and stresses

    func testMixesTotalOneHundredPercentAndAreOnlyCompared() throws {
        let third = GrowthComparison.roundedWeights([.equity: 1.0 / 3, .bonds: 1.0 / 3, .cash: 1.0 / 3])
        XCTAssertEqual(third.values.reduce(0, +), 10_000)
        XCTAssertEqual(GrowthComparison.shifted([.equity: 6_000, .bonds: 3_000, .cash: 1_000], calmer: true), [.equity: 4_000, .bonds: 5_000, .cash: 1_000])
        XCTAssertEqual(GrowthComparison.shifted([.equity: 8_500, .bonds: 1_000, .cash: 500], calmer: false), [.equity: 10_000])
        XCTAssertNil(GrowthComparison.shifted([.equity: 10_000], calmer: false)); XCTAssertNil(GrowthComparison.shifted([.bonds: 10_000], calmer: true))
        let found = try estimate(typical(targets: [.equity: 2_000, .bonds: 7_000, .cash: 1_000]))
        var request = ask()
        request.chosenOdds = 1
        let result = try GrowthComparison.run(request, estimate: found)
        XCTAssertEqual(result.mixes.map(\.role), [.current, .calmer, .riskier, .target])
        for mix in result.mixes { XCTAssertEqual(mix.weights.values.reduce(0, +), 10_000); XCTAssertNotNil(mix.run) }
        let falls = result.mixes.map { $0.run!.typicalFall }
        XCTAssertLessThan(falls[1], falls[0]); XCTAssertGreaterThan(falls[2], falls[0]); XCTAssertLessThan(falls[3], falls[1])
        XCTAssertEqual(result.calmestThatReaches?.role, .target)
        XCTAssertTrue(result.choice.contains("isn’t a suggestion"))
        for word in ["should", "recommend", "sell your", "buy more"] { XCTAssertFalse((result.notes + [result.headline]).joined().lowercased().contains(word), word) }
        XCTAssertThrowsError(try found.returns(for: [.equity: 0.5, .bonds: 0.4]))
        // Out of reach for all of them.
        (request.amount, request.chosenOdds) = (5_000_000, 90)
        let none = try GrowthComparison.run(request, estimate: found)
        XCTAssertNil(none.calmestThatReaches)
        XCTAssertEqual(none.choice, "None of these mixes reaches 90% odds.")
        XCTAssertNil(try GrowthComparison.run(ask(), estimate: estimate(typical())).mixes[3].run)
        // A target class with no history is refused by name.
        let odd = try GrowthComparison.run(ask(), estimate: estimate(typical(targets: [.equity: 5_000, .other: 5_000]))).mixes[3]
        XCTAssertNil(odd.run); XCTAssertTrue(odd.problem?.contains("other") ?? false)
    }

    func testStressTestsShowDamageWithoutOdds() throws {
        // Without file data for those years, the rounded paths apply.
        let recentOnly = StockHistory(name: "recent.csv", importedAt: Self.now, returns: Self.stocks.filter { $0.key > Self.last - 200 })
        let all = GrowthStress.all(try estimate(snapshot([holding("STK", 1_000)], [security("STK", recent(Self.stocks), asset: .equity)], file: recentOnly)))
        XCTAssertEqual(all.map(\.name), ["2008-style fall", "1970s-style inflation", "Lost decade, 2000s-style"])
        XCTAssertEqual(all[0].fall, 0.51, accuracy: 1e-6); XCTAssertEqual(all[0].lost, 510, accuracy: 0.001)
        XCTAssertEqual(all[1].fall, 0.43, accuracy: 1e-6); XCTAssertEqual(all[1].change, 0.57, accuracy: 1e-6)
        XCTAssertLessThan(all[1].realChange, -0.25)
        XCTAssertEqual(all[2].change, -0.09, accuracy: 1e-6)
        XCTAssertTrue(all.allSatisfy { $0.stockSource.contains("rounded") })
        let mixed = GrowthStress.all(try estimate(typical()))
        XCTAssertTrue(mixed.allSatisfy { $0.stockSource.contains("your file") })
        XCTAssertTrue(try GrowthComparison.run(ask(), estimate: estimate(typical())).notes.filter { $0.contains("-style") }.allSatisfy { $0.contains("no odds") })
    }

    func testMethodsThatDisagreeSaySo() throws {
        // Long good and bad spells, which independent months can’t see.
        let spells = Dictionary(uniqueKeysWithValues: (Self.month(1950, 1).index...Self.last).map { ($0, ($0 / 12) % 2 == 0 ? 0.035 : -0.018) })
        let file = StockHistory(name: "spells.csv", importedAt: Self.now, returns: spells)
        let found = try estimate(snapshot([holding("STK", 10_000)], [security("STK", recent(spells), asset: .equity)], file: file))
        let result = try GrowthComparison.run(ask(100, Self.month(2027, 12)), estimate: found)
        XCTAssertEqual(result.secondMethod?.disagrees, true)
        XCTAssertTrue(result.methodNote.contains("disagree"))
    }

    // MARK: Out of sample

    func testMethodOnPastDataItHasNotSeen() throws {
        // Real Treasury returns that ship with the app. Each start uses earlier months only.
        var lines: [String] = []
        for (name, series) in [("10-year Treasuries", PublicMarketHistory.bundled.bonds), ("Treasury bills", PublicMarketHistory.bundled.cash), ("Fictional stocks", Self.stocks)] {
            for years in [5, 10, 20] {
                let check = try XCTUnwrap(GrowthBacktest.run(series, years: years, trials: 400))
                XCTAssertEqual(check.inside + check.below + check.above, check.tests)
                XCTAssertEqual(check.misses.count, check.below)
                if years == 10, name != "Fictional stocks" { XCTAssertTrue(GrowthComparison.trackRecord.contains("\(check.inside) of \(check.tests)"), "\(name) now lands inside \(check.inside) of \(check.tests) times") }
                lines.append("BACKTEST \(name), \(years) years: \(check.inside)/\(check.tests) inside (\(GrowthRun.percent(check.insideShare))%), \(check.below) below, \(check.above) above, \(check.firstStart) to \(check.lastStart); below from \(check.misses.map(\.description).joined(separator: " "))")
            }
        }
        print(lines.joined(separator: "\n"))
        // Later months can’t leak into an earlier start.
        let cut = Self.stocks.filter { $0.key < Self.month(1980, 1).index }
        let short = try XCTUnwrap(GrowthBacktest.run(cut, years: 5, trials: 400)), long = try XCTUnwrap(GrowthBacktest.run(cut.merging(Self.stocks.filter { $0.key >= Self.month(1980, 1).index }.mapValues { _ in 0.3 }) { a, _ in a }, years: 5, trials: 400))
        XCTAssertEqual(long.misses.filter { $0 < short.lastStart }, short.misses.filter { $0 < short.lastStart })
        XCTAssertNil(try GrowthBacktest.run(cut, years: 40))
    }

    /// Opt-in, because stock files can't be kept in the repository. Set SHEPHERD_STOCK_HISTORY to a file's path. Only summaries are printed.
    func testMethodOnYourStockFile() throws {
        guard let path = ProcessInfo.processInfo.environment["SHEPHERD_STOCK_HISTORY"] else { throw XCTSkip("Set SHEPHERD_STOCK_HISTORY to a stock history file.") }
        let file = try StockHistoryFile.parse(Data(contentsOf: URL(fileURLWithPath: path)), name: "stocks", now: Self.now)
        print("FILE \(file.returns.count) months, \(file.first) to \(file.last), average \(file.averageYear), compounded \(file.compoundYear), worst \(String(describing: file.worstMonth))")
        for years in [5, 10, 20] {
            guard let check = try GrowthBacktest.run(file.returns, years: years) else { continue }
            XCTAssertEqual(check.inside + check.below + check.above, check.tests)
            print("BACKTEST file, \(years) years: \(check.inside)/\(check.tests) inside (\(GrowthRun.percent(check.insideShare))%), \(check.below) below, \(check.above) above, \(check.firstStart) to \(check.lastStart); below from \(check.misses.map(\.description).joined(separator: " "))")
        }
        // A fund that follows the file exactly should be read as the market itself, and its stress tests should use the file.
        let fund = snapshot([holding("STK", 100_000)], [security("STK", recent(file.returns), asset: .equity)], file: file)
        let result = try GrowthComparison.run(ask(20_000), estimate: estimate(fund)), row = try XCTUnwrap(result.estimate.positions.first)
        XCTAssertEqual(row.sensitivity, 1, accuracy: 0.001)
        XCTAssertTrue(result.stresses.allSatisfy { $0.stockSource == "stock returns from your file" })
        XCTAssertGreaterThan(result.current.odds, result.current.low - 1e-9); XCTAssertLessThan(result.current.odds, result.current.high + 1e-9)
        print("RESULT \(result.headline)\nRESULT \(result.methodNote)\nRESULT average \(result.averageReturn), volatility \(result.volatility)")
        for row in result.stresses { print("STRESS \(row.name): fall \(row.fall), change \(row.change), real \(row.realChange)") }
    }

    /// Many separate fictional histories, one test in each, so nothing overlaps.
    func testRangesHoldOnIndependentHistories() throws {
        for years in [5, 20] {
            var inside = 0, below = 0
            for seed in 0..<300 {
                let series = Self.random(0...(299 + years * 12), mean: 0.008, deviation: 0.043, seed: 1_000 + seed)
                let check = try XCTUnwrap(GrowthBacktest.run(series, years: years, training: 300, trials: 400, seed: seed))
                XCTAssertEqual(check.tests, 1)
                inside += check.inside; below += check.below
            }
            print("CALIBRATION \(years) years: \(inside)/300 inside, \(below) below")
            // The aim is 240. Chance alone moves this by about 14 either way at 95%.
            XCTAssertGreaterThan(inside, 215); XCTAssertLessThan(inside, 268)
        }
    }

    // MARK: Affording something

    private func want(_ target: Decimal = 150_000, monthly: Decimal = 300, into place: NewMoney = .sameMix, accounts: Set<UUID>? = nil) -> AffordRequest {
        AffordRequest(accountIDs: accounts, target: target, date: Self.month(2031, 12), monthly: monthly, newMoney: place, trials: 2_000, seed: 7)
    }
    private func afford(_ request: AffordRequest, _ ledger: FinancialLedgerSnapshot? = nil, history: PublicMarketHistory = .bundled) throws -> Affordability {
        try Affordability.run(request, snapshot: ledger ?? typical(), now: Self.now, policy: Self.policy, publicHistory: history)
    }

    /// New money in the same mix is the calculation Growth odds already does, so both must agree trial for trial.
    func testNewMoneyInTheSameMixMatchesGrowthOdds() throws {
        for todaysMoney in [false, true] {
            var request = want(), growth = ask(150_000, monthly: 300)
            request.todaysMoney = todaysMoney; growth.todaysMoney = todaysMoney; growth.kind = .balance
            let one = try afford(request).chosen, two = try GrowthComparison.run(growth, estimate: estimate(typical())).current
            XCTAssertEqual(one.successes, two.successes); XCTAssertEqual(one.losses, two.losses)
            XCTAssertEqual(one.low, two.low, accuracy: 1e-9); XCTAssertEqual(one.high, two.high, accuracy: 1e-9)
            for (a, b) in zip(one.points, two.points) {
                XCTAssertEqual(a.step, b.step); XCTAssertEqual(a.putIn, b.putIn, accuracy: 1e-6)
                for (x, y) in zip(a.bands, b.bands) { XCTAssertEqual(x, y, accuracy: 1e-6) }
            }
        }
    }

    /// Constant returns, so the answer can be worked out by hand.
    func testAffordingMatchesHandCalculation() throws {
        let (file, history) = flat(stock: 0.01, yield: 4, inflation: 0.002)
        let own = Dictionary(uniqueKeysWithValues: (Self.last - 60...Self.last).map { ($0, 0.01) })
        let ledger = snapshot([holding("STK", 10_000)], [security("STK", own, asset: .equity)], file: file)
        var request = want(40_000, monthly: 200, into: .cash)
        (request.contributionGrowth, request.fee) = (10, 1)
        let result = try afford(request, ledger, history: history), fee = pow(0.99, 1.0 / 12), bill = try XCTUnwrap(history.cash.values.first)
        var kept = 10_000.0, added = 0.0, unit = 0.0
        for step in 1...60 {
            kept *= 1.01 * fee
            let raise = pow(1.1, Double((step - 1) / 12))
            unit = unit * (1 + bill) * fee + raise; added += 200 * raise
        }
        let end = kept + 200 * unit
        for band in result.chosen.end.bands { XCTAssertEqual(band, end, accuracy: 0.01) }
        XCTAssertEqual(result.chosen.end.putIn, 10_000 + added, accuracy: 0.001)
        for need in result.chosen.needed { XCTAssertEqual(need.monthly, (40_000 - kept) / unit, accuracy: 0.01) }
        // Moving only the new money into stocks uses the stock return for it.
        let stocks = try XCTUnwrap(result.options.first { $0.choice == .stocks }?.result)
        XCTAssertGreaterThan(stocks.end.bands[2], end)
        XCTAssertEqual(result.withoutNewMoney, 0)
    }

    func testMonthlyAmountNeededReachesTheChosenShare() throws {
        for todaysMoney in [false, true] {
            var request = want(into: .stocks)
            request.todaysMoney = todaysMoney
            let result = try afford(request)
            XCTAssertEqual(result.chosen.needed.map(\.monthly), result.chosen.needed.map(\.monthly).sorted())
            for need in result.chosen.needed where need.monthly > 0 {
                var next = request
                next.monthly = FinancialToolRunner.roundedUp(need.monthly)
                XCTAssertGreaterThanOrEqual(try afford(next).chosen.odds, Double(need.percent) / 100 - 1e-9)
                next.monthly = FinancialToolRunner.roundedUp(need.monthly) - 2
                XCTAssertLessThanOrEqual(try afford(next).chosen.odds, Double(need.percent) / 100 + 0.002)
            }
            var none = request; none.monthly = 0
            XCTAssertEqual(try afford(none).chosen.successes, result.withoutNewMoney)
            // Waiting is the same question with a later month.
            var later = request; later.date = Self.month(2033, 12)
            XCTAssertEqual(try afford(later).chosen.successes, result.chosen.waits.first { $0.years == 2 }?.successes)
        }
    }

    func testNewMoneyPlacesAreKeptApartFromHoldings() throws {
        // A few failed trials never read as certain.
        let nearly = GrowthRun.range(1_990, of: 2_000, low: 0.98, high: 1)
        XCTAssertEqual(nearly.low, 98); XCTAssertEqual(nearly.high, 99)
        XCTAssertEqual(GrowthRun.range(2_000, of: 2_000, low: 1, high: 1).high, 100)
        let base = try afford(want(monthly: 1_000)), first = base.options.map(\.choice)
        XCTAssertEqual(first, [.sameMix, .stocks, .bonds, .cash])
        let owned = try afford(want(monthly: 1_000, into: .holding("STK")))
        XCTAssertEqual(owned.options.map(\.choice), [.holding("STK"), .sameMix, .stocks, .bonds, .cash])
        XCTAssertEqual(owned.options[1].result, base.options[0].result)
        XCTAssertEqual(owned.withoutNewMoney, base.withoutNewMoney)
        let spread = base.options.compactMap(\.result).map { $0.end.bands[4] - $0.end.bands[0] }
        XCTAssertLessThan(spread[3], spread[1])
        XCTAssertThrowsError(try afford(want(into: .holding("ZZZ")))) { XCTAssertTrue($0.localizedDescription.contains("ZZZ")) }
        // A bank account has no holdings, so its money is counted flat and named.
        let bank = Account(name: "Emergency", institution: "Demo", kind: .savings, balance: 5_000)
        var ledger = typical(); ledger.accounts.append(bank)
        let mixed = try afford(want(accounts: [brokerage.id, bank.id]), ledger), alone = try afford(want(accounts: [brokerage.id]), ledger)
        XCTAssertEqual(mixed.idle, 5_000)
        XCTAssertEqual(mixed.chosen.end.bands[2], alone.chosen.end.bands[2] + 5_000, accuracy: 0.001)
        XCTAssertTrue(mixed.notes.contains { $0.contains("Emergency") && $0.contains("no growth") })
        for (request, words) in [(want(accounts: [bank.id]), "imported positions"), (want(accounts: []), "typed amount"), (want(0), "more than zero"), (want(monthly: -1), "zero or more")] {
            XCTAssertThrowsError(try afford(request, ledger)) { XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription) }
        }
        XCTAssertThrowsError(try afford(want(), typical(file: nil))) { XCTAssertEqual(($0 as? GrowthError)?.needsStockHistory, true) }
    }

    func testAffordabilityQuestionsAreReadFromTheUsersWords() throws {
        var ledger = typical()
        func parse(_ text: String, last: AffordRequest? = nil) -> AffordIntent? {
            let scope = ConversationScope(lastTool: last.map { FinancialToolRequest(tool: .afford, afford: $0) })
            return AffordIntent.mayApply(text, scope: scope) ? AffordIntent.parse(text, snapshot: ledger, scope: scope, today: Self.today) : nil
        }
        func read(_ request: AffordRequest, goal: UUID? = nil) -> AffordIntent { .read(FinancialToolRequest(tool: .afford, goalID: goal, afford: request)) }
        var base = AffordRequest(target: 60_000, date: Self.month(2031, 12), monthly: 500, newMoney: .stocks)
        XCTAssertEqual(parse("If I invest $500 a month in the S&P 500, can I afford a $60,000 car by December 2031?"), read(base))
        XCTAssertEqual(parse("Can I afford a $60k boat in 5 years if I put $500 a month into index funds?"), read(base))
        base.newMoney = .sameMix
        XCTAssertEqual(parse("Can I afford a $60,000 car by 2031 if I save $500 a month?"), read(base))
        XCTAssertEqual(parse("If I put $500 a month into my current investments, can I afford a $60,000 car by 2031?"), read(base))
        base.newMoney = .holding("BND")
        XCTAssertEqual(parse("If I put $500 a month into BND can I afford a $60,000 car by 2031?"), read(base))
        var next = base; next.monthly = 800
        XCTAssertEqual(parse("What if I put in $800 a month?", last: base), read(next))
        next = base; next.newMoney = .cash
        XCTAssertEqual(parse("What about in cash?", last: base), read(next))
        for unclear in ["If I invest $500 a month in stocks can I afford a car by 2031?", "If I invest $500 a month in bitcoin can I afford a $60,000 car by 2031?", "If I invest $500 a month in stocks can I afford a $60,000 car?"] {
            guard case .clarify? = parse(unclear) else { XCTFail("\(unclear): \(String(describing: parse(unclear)))"); continue }
        }
        for other in ["Can I afford a $500 a month car payment?", "Can I afford to buy a house?", "If I invest $500 a month in stocks can I buy a second home by 2031?", "How much did I put in stocks last month?", "What if I save $50 more a month for my house goal?", "Can I retire if I invest $500 a month in stocks?"] {
            XCTAssertNil(parse(other), other)
        }
        var goal = FinancialGoal(name: "Boat", target: 80_000, date: Self.month(2030, 6), accountIDs: [brokerage.id], monthlyContribution: 100)
        goal.newMoney = .stocks
        ledger.goals = [goal]
        next = AffordRequest(goal); next.monthly = 700; next.newMoney = .bonds
        XCTAssertEqual(parse("Can I afford the boat if I put $700 a month into bonds?"), read(next, goal: goal.id))
        let router = QuestionRouter(snapshot: typical(), policy: Self.policy, now: Self.now)
        XCTAssertThrowsError(try router.request(plan: ["tool": "affordability", "amount": 5_000], scope: ConversationScope()))
    }

    /// Saved with no return, volatility or inflation, and still answered on screen, in chat and in a report.
    func testGoalsNeedNoTypedAssumptions() async throws {
        let database = try await seeded(), session = GoalsSession(store: database, toolbox: toolbox(database))
        var draft = FinancialGoal(name: "Boat", target: 150_000, date: Self.month(2031, 12), accountIDs: [brokerage.id], monthlyContribution: 300)
        draft.newMoney = .stocks
        XCTAssertEqual(draft.problems(today: Self.today), [])
        let goal = try await database.saveGoal(draft, standing: nil, today: Self.today)
        let before = try await database.readLedgerSnapshot()
        await session.load(); await session.settle()
        XCTAssertNil(session.comparison); XCTAssertNil(session.runError)
        let shown = try XCTUnwrap(session.afford.result)
        XCTAssertEqual(shown.request.newMoney, .stocks)
        XCTAssertEqual(session.symbols(for: [brokerage.id]), ["BND", "STK"])
        session.afford.request.monthly = 900
        XCTAssertTrue(session.afford.isOutdated && session.afford.differsFromGoal)
        session.afford.run(); await session.settle()
        XCTAssertGreaterThan(try XCTUnwrap(session.afford.result).chosen.successes, shown.chosen.successes)
        XCTAssertEqual(session.afford.changedGoal?.monthlyContribution, 900)
        session.afford.run(); session.afford.stop()
        XCTAssertTrue(session.afford.wasStopped)
        let after = try await database.readLedgerSnapshot()
        XCTAssertEqual(after.snapshot.goals, before.snapshot.goals); XCTAssertEqual(after.snapshot.holdings, before.snapshot.holdings); XCTAssertEqual(after.revision, before.revision)
        // Goals saved before this change have no place for new money and still open.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(goal)) as? [String: Any])
        old["newMoney"] = nil
        XCTAssertNil(try JSONDecoder().decode(FinancialGoal.self, from: JSONSerialization.data(withJSONObject: old)).newMoney)

        let model = SilentModel()
        let chat = AnalystSession(provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { try await database.executeReadOnly(sql: $0) }, store: database, clock: { Self.now }, toolbox: toolbox(database), changes: database, goals: database)
        await chat.refreshModels()
        chat.selectModel("fake:9b")
        for question in ["Can I afford the boat if I put $500 a month into stocks?", "Am I on track for my Boat goal?"] {
            chat.question = question
            await chat.ask(clearDraftOnSuccess: true)
            let turn = try XCTUnwrap(chat.turns.last)
            for part in ["For Boat:", "of trials have at least $150,000", "could be from", "covering 100%", "not a promise"] { XCTAssertTrue(turn.answer.contains(part), "\(question) \(part): \(turn.answer)") }
            let read = try await database.readLedgerSnapshot(), report = try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now)
            XCTAssertEqual(report.sections[0].tables.map(\.id), ["figures", "projection", "outcomes", "needed", "waiting", "places"])
        }
        let prompts = await model.prompts
        XCTAssertEqual(prompts, 0)

        session.afford.show(goal); await session.settle()
        try render("afford", GoalsView(session: session), width: 1_000, height: 2_100)
        try render("afford-narrow", GoalsView(session: session), width: 640, height: 2_400)
        try render("afford-form", GoalFields(goal: .constant(goal), accounts: [brokerage, ira], today: Self.today, symbols: ["BND", "STK"]).padding(), width: 720, height: 620)
    }

    // MARK: Retirement

    private func retire(_ date: LedgerYearMonth = GrowthPhase12BTests.month(2036, 1), spending: Decimal = 14_000, income: Decimal = 4_000, monthly: Decimal = 500, into place: NewMoney = .stocks) -> AffordRequest {
        AffordRequest(todaysMoney: true, date: date, monthly: monthly, newMoney: place, retirement: .init(planThrough: Self.month(2056, 12), spending: spending, income: income), trials: 2_000, seed: 7)
    }

    /// With constant returns, this must match the separate Phase 12 engine and a month-by-month walk.
    func testRetirementMatchesTheOtherEngineAndAHandWalk() throws {
        let (file, history) = flat(stock: 0.006, yield: 3, inflation: 0.002)
        let own = Dictionary(uniqueKeysWithValues: (Self.last - 60...Self.last).map { ($0, 0.006) })
        let ledger = snapshot([holding("STK", 100_000)], [security("STK", own, asset: .equity)], file: file)
        func yearly(_ monthly: Double) -> Decimal { Decimal((pow(1 + monthly, 12) - 1) * 100) }
        for (date, spending) in [(Self.month(2036, 1), Decimal(14_000)), (Self.month(2036, 1), 40_000), (Self.month(2026, 12), 14_000)] {
            var request = retire(date, spending: spending)
            (request.contributionGrowth, request.fee) = (3, 1)
            let result = try afford(request, ledger, history: history), run = result.chosen, kept = try XCTUnwrap(run.retirement)
            var goal = FinancialGoal(name: "R", kind: .retirement, date: date, planThrough: Self.month(2056, 12), yearlySpending: spending, yearlyIncome: 4_000, enteredStart: 100_000, monthlyContribution: 500, contributionGrowth: 3)
            (goal.annualReturn, goal.volatility, goal.inflation, goal.fee) = (yearly(0.006), 0, yearly(0.002), 1)
            let other = try GoalProjection.run(GoalPlan(goal, start: 100_000, today: Self.today), trials: 100, seed: 1)
            XCTAssertEqual(run.successes, other.steadySucceeds ? 2_000 : 0)
            for point in run.points { if let same = other.points.first(where: { $0.step == point.step }) { XCTAssertEqual(point.bands[2], same.value(same.steady, real: true), accuracy: 0.05) } }
            XCTAssertEqual(kept.runsOut[2].map { Self.today.yearMonth.addingMonths($0) }, other.steadyRunsOut)
            if let needed = other.steadyContributionNeeded { for need in run.needed { XCTAssertEqual(need.monthly, needed, accuracy: 0.01) } } else { XCTAssertTrue(run.needed.isEmpty) }
            XCTAssertEqual(run.needed.isEmpty, result.isRetired); XCTAssertEqual(result.options.count, result.isRetired ? 1 : 4)
        }
        // New money at another return, with every withdrawal taken from both parts in proportion.
        let result = try afford(retire(into: .cash), ledger, history: history), bill = try XCTUnwrap(history.cash.values.first)
        var parts = [100_000.0, 0.0], level = 1.0
        for step in 1...360 {
            if step >= 109 { let whole = parts[0] + parts[1], share = 1 - 10_000 / 12 * level / whole; parts = parts.map { $0 * share } }
            parts = [parts[0] * 1.006, parts[1] * (1 + bill) + (step < 109 ? 500 : 0)]
            level *= 1.002
        }
        XCTAssertGreaterThan(parts[0], 0)
        for band in result.chosen.end.bands { XCTAssertEqual(band, (parts[0] + parts[1]) / level, accuracy: 0.05) }
    }

    /// Every solved amount is put back in and run again.
    func testRetirementAmountsReachTheChosenShare() throws {
        let request = retire(), result = try afford(request), run = result.chosen, retirement = try XCTUnwrap(run.retirement)
        XCTAssertTrue((100..<1_950).contains(run.successes), "\(run.successes)")
        XCTAssertLessThanOrEqual(run.low, run.odds); XCTAssertGreaterThanOrEqual(run.high, run.odds)
        XCTAssertEqual(run.needed.map(\.monthly), run.needed.map(\.monthly).sorted())
        for need in run.needed where need.monthly > 0 {
            var next = request
            next.monthly = FinancialToolRunner.roundedUp(need.monthly)
            XCTAssertGreaterThanOrEqual(try afford(next).chosen.odds, Double(need.percent) / 100 - 1e-9)
            next.monthly = max(0, FinancialToolRunner.roundedUp(need.monthly) - 3)
            XCTAssertLessThanOrEqual(try afford(next).chosen.odds, Double(need.percent) / 100 + 0.002)
        }
        for item in retirement.spending {
            var next = request
            next.retirement?.spending = result.spendable(item.yearly)
            XCTAssertGreaterThanOrEqual(try afford(next).chosen.odds, Double(item.percent) / 100 - 1e-9)
            next.retirement?.spending = result.spendable(item.yearly) + 5
            XCTAssertLessThanOrEqual(try afford(next).chosen.odds, Double(item.percent) / 100 + 0.002)
        }
        var none = request; none.monthly = 0
        XCTAssertEqual(try afford(none).chosen.successes, result.withoutNewMoney)
        var later = request; later.date = Self.month(2038, 1)
        let wait = try XCTUnwrap(run.waits.first { $0.years == 2 }), moved = try afford(later).chosen
        XCTAssertEqual(wait.month, later.date); XCTAssertEqual(moved.successes, wait.successes); XCTAssertEqual(moved.end.bands[2], wait.middle, accuracy: 0.01)
        XCTAssertGreaterThan(wait.successes, run.successes)
        // Money that runs out is not left over, and the first bands are the balance on the way in.
        XCTAssertEqual(run.points.first { $0.step == 108 }?.bands, retirement.atStart)
        XCTAssertEqual(retirement.runsOut.last, .some(nil)); XCTAssertNotNil(retirement.runsOut[0]); XCTAssertEqual(run.end.bands[0], 0)
        // Before retirement it is the same path the savings goals and Growth odds use.
        var saving = want(100_000, monthly: 500, into: .stocks); (saving.date, saving.todaysMoney) = (Self.month(2035, 12), true)
        for (a, b) in zip(try afford(saving).chosen.end.bands, retirement.atStart) { XCTAssertEqual(a, b, accuracy: 1e-6) }

        var covered = request; covered.retirement?.income = 14_000
        XCTAssertEqual(try afford(covered).chosen.successes, 2_000)
        XCTAssertTrue(try afford(covered).notes.contains { $0.contains("nothing is withdrawn") })
        for (change, words) in [({ $0.retirement?.planThrough = Self.month(2036, 1) }, "must continue"), ({ $0.retirement?.spending = 0 }, "more than zero"), ({ $0.date = nil }, "retirement month"), ({ $0.retirement?.planThrough = Self.month(2110, 1) }, "80 years")] as [((inout AffordRequest) -> Void, String)] {
            var bad = request; change(&bad)
            XCTAssertThrowsError(try afford(bad)) { XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription) }
        }
    }

    func testLongRetirementFinishesAndStops() async throws {
        var request = retire(Self.month(2061, 1)); request.trials = 10_000; request.retirement?.planThrough = Self.month(2090, 12)
        let long = request, ledger = typical(), clock = ContinuousClock()
        var started = clock.now
        _ = try afford(long)
        print("Long retirement: \(started.duration(to: clock.now))")
        let task = Task.detached { try Affordability.run(long, snapshot: ledger, now: Self.now, policy: Self.policy) }
        try await Task.sleep(for: .milliseconds(50))
        started = clock.now; task.cancel()
        let result = await task.result
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(2))
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testRetirementQuestionsAreReadFromTheUsersWords() throws {
        var ledger = typical()
        let goal = FinancialGoal(name: "Later life", kind: .retirement, date: Self.month(2036, 1), planThrough: Self.month(2056, 12), yearlySpending: 14_000, yearlyIncome: 4_000, accountIDs: [brokerage.id], monthlyContribution: 500)
        ledger.goals = [goal]
        func parse(_ text: String, last: AffordRequest? = nil) -> AffordIntent? {
            let scope = ConversationScope(lastTool: last.map { FinancialToolRequest(tool: .afford, goalID: goal.id, afford: $0) })
            return AffordIntent.mayApply(text, scope: scope) ? AffordIntent.parse(text, snapshot: ledger, scope: scope, today: Self.today) : nil
        }
        func read(_ request: AffordRequest) -> AffordIntent { .read(FinancialToolRequest(tool: .afford, goalID: goal.id, afford: request)) }
        var next = AffordRequest(goal)
        XCTAssertNil(next.target); XCTAssertTrue(next.todaysMoney)
        (next.monthly, next.newMoney) = (900, .stocks)
        XCTAssertEqual(parse("What if I put $900 a month into stocks for retirement?"), read(next))
        let stocks = next
        next.date = Self.month(2038, 1)
        XCTAssertEqual(parse("Can I retire in 2038 if I put $900 a month into an index fund?"), read(next))
        next = stocks; next.newMoney = .bonds
        XCTAssertEqual(parse("What about in bonds?", last: stocks), read(next))
        next = stocks; next.monthly = 1_200
        XCTAssertEqual(parse("What about $1,200 a month?", last: stocks), read(next))
        next = stocks; next.date = Self.month(2040, 1); next.retirement?.spending = 20_000
        XCTAssertEqual(parse("What if I retire in 2040 and spend $20,000 a year?", last: stocks), read(next))
        guard case .clarify? = parse("What if I put $900 a month into bitcoin for retirement?") else { return XCTFail() }
        // Without a place, or about something else, these are read elsewhere.
        for other in ["What if I put $900 a month into my retirement?", "What if I retire in early 2050?", "Should I put my retirement money into stocks?", "How much did I put in my retirement account?"] { XCTAssertNil(parse(other), other) }
        for other in ["What about groceries?", "What if I spend $50 less on dining?"] { XCTAssertNil(parse(other, last: stocks), other) }
    }

    func testRetirementGoalsNeedNoTypedAssumptions() async throws {
        let database = try await seeded(), session = GoalsSession(store: database, toolbox: toolbox(database))
        var draft = FinancialGoal(name: "Later life", kind: .retirement, date: Self.month(2036, 1), planThrough: Self.month(2056, 12), yearlySpending: 14_000, yearlyIncome: 4_000, accountIDs: [brokerage.id], monthlyContribution: 500)
        draft.newMoney = .stocks
        XCTAssertEqual(draft.problems(today: Self.today), [])
        let goal = try await database.saveGoal(draft, standing: nil, today: Self.today)
        let before = try await database.readLedgerSnapshot()
        await session.load(); await session.settle()
        XCTAssertNil(session.comparison); XCTAssertNil(session.runError)
        XCTAssertNotNil(try XCTUnwrap(session.afford.result).chosen.retirement)
        session.afford.request.date = Self.month(2038, 1); session.afford.request.retirement?.spending = 13_000
        XCTAssertEqual(session.afford.changedGoal?.date, Self.month(2038, 1)); XCTAssertEqual(session.afford.changedGoal?.yearlySpending, 13_000)

        let model = SilentModel()
        let chat = AnalystSession(provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { try await database.executeReadOnly(sql: $0) }, store: database, clock: { Self.now }, toolbox: toolbox(database), changes: database, goals: database)
        await chat.refreshModels()
        chat.selectModel("fake:9b")
        for (question, words) in [("Am I on track for retirement?", "from Jan 2036"), ("What if I retire in 2040 and spend $20,000 a year?", "from Jan 2040"), ("What if I put $900 a month into bonds for retirement?", "$900 a month in 10-year Treasuries")] {
            chat.question = question
            await chat.ask(clearDraftOnSuccess: true)
            let turn = try XCTUnwrap(chat.turns.last)
            for part in ["For Later life:", "of trials pay every planned withdrawal", words, "could be from", "a year lasts in 80% of trials", "not a promise"] { XCTAssertTrue(turn.answer.contains(part), "\(question) \(part): \(turn.answer)") }
            let read = try await database.readLedgerSnapshot(), report = try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now)
            XCTAssertEqual(report.sections[0].tables.map(\.id), ["figures", "projection", "outcomes", "needed", "spending", "waiting", "places"])
            XCTAssertNoThrow(try report.validated())
            for format in ReportFormat.allCases { XCTAssertFalse(try XCTUnwrap(ReportSession.data(report, format, ReportExportOptions())).isEmpty) }
        }
        let prompts = await model.prompts
        XCTAssertEqual(prompts, 0)
        let after = try await database.readLedgerSnapshot()
        XCTAssertEqual(after.snapshot.goals, before.snapshot.goals); XCTAssertEqual(after.snapshot.holdings, before.snapshot.holdings); XCTAssertEqual(after.revision, before.revision)

        session.afford.show(nil); session.afford.show(goal); await session.settle()
        try render("retire", GoalsView(session: session), width: 1_000, height: 2_350)
        try render("retire-narrow", GoalsView(session: session), width: 640, height: 2_650)
        try render("retire-form", GoalFields(goal: .constant(goal), accounts: [brokerage, ira], today: Self.today, symbols: ["BND", "STK"]).padding(), width: 720, height: 680)
        var now = goal; now.date = Self.month(2026, 12)
        await session.save(now); await session.settle()
        XCTAssertEqual(session.afford.result?.isRetired, true)
        try render("retired", GoalsView(session: session), width: 1_000, height: 1_700)
    }

    // MARK: Cancellation

    func testLongRunStopsQuickly() async throws {
        let found = try estimate(typical())
        var request = ask(20_000, Self.month(2066, 1)); request.trials = 40_000
        let long = request, task = Task.detached { try GrowthComparison.run(long, estimate: found) }
        try await Task.sleep(for: .milliseconds(30))
        let clock = ContinuousClock(), started = clock.now
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(2))
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    // MARK: Storage, screen and chat

    private func seeded(history: Bool = true) async throws -> DatabaseManager {
        let database = DatabaseManager(directory: directory)
        try await database.open(key: Self.key)
        try await database.save(accounts: [brokerage, ira])
        try await database.save(holdings: typical().holdings)
        try await database.saveMarketData(Array(typical().portfolio.securities.values))
        if history { try await database.saveStockHistory(Self.file) }
        return database
    }
    private func toolbox(_ database: DatabaseManager) -> FinancialToolbox {
        FinancialToolbox(load: { try await database.readLedgerSnapshot() }, policy: Self.policy, clock: { Self.now }, revision: { try await database.fetchLedgerRevision() }, goalsRevision: { try await database.goalsRevision() })
    }

    func testScreenChangesNothingAndSendsNothing() async throws {
        NoNetwork.requests = 0
        URLProtocol.registerClass(NoNetwork.self)
        defer { URLProtocol.unregisterClass(NoNetwork.self) }
        let database = try await seeded()
        let goal = FinancialGoal(name: "House", target: 200_000, date: Self.month(2032, 1), accountIDs: [brokerage.id], monthlyContribution: 100, contributionGrowth: 0, annualReturn: 5, volatility: 10, inflation: 3, fee: 0)
        _ = try await database.saveGoal(goal, standing: nil, today: Self.today)
        func state() async throws -> [String] {
            let read = try await database.readLedgerSnapshot()
            return ["\(read.snapshot.accounts)", "\(read.snapshot.holdings)", "\(read.snapshot.goals)", "\(read.revision)", "\(read.snapshot.goalsRevision)", "\(read.snapshot.portfolio.securities.values.map(\.history.count).sorted())"]
        }
        let before = try await state(), session = GrowthSession(store: database, toolbox: toolbox(database))
        await session.load()
        XCTAssertEqual(session.history, Self.file)
        session.request = ask(20_000, Self.month(2066, 1)); session.request.trials = 40_000
        session.run()
        XCTAssertTrue(session.isRunning)
        session.stop()
        XCTAssertTrue(session.wasStopped); XCTAssertNil(session.result)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.result)
        session.request = ask()
        session.run(); await session.settle()
        XCTAssertNotNil(session.result); XCTAssertFalse(session.isOutdated)
        session.request.amount = 5
        XCTAssertTrue(session.isOutdated)
        session.use(accountIDs: [ira.id])
        XCTAssertNil(session.result)
        session.run(); await session.settle()
        XCTAssertTrue(session.error?.errorDescription?.contains("no holdings") ?? false)

        let after = try await state()
        XCTAssertEqual(before, after)
        XCTAssertEqual(NoNetwork.requests, 0)
    }

    func testHistoryFileIsPreviewedSavedAndRemoved() async throws {
        let database = try await seeded(history: false), session = GrowthSession(store: database, toolbox: toolbox(database))
        await session.load()
        XCTAssertNil(session.history)
        session.request = ask()
        session.run(); await session.settle()
        XCTAssertEqual(session.error?.needsStockHistory, true)
        let url = directory.appendingPathComponent("returns.csv")
        try Data("nonsense".utf8).write(to: url)
        session.open(url)
        XCTAssertNil(session.preview); XCTAssertNotNil(session.fileError)
        try Data(("month,return_percent\n" + Self.stocks.keys.sorted().map { "\(LedgerYearMonth(index: $0)),\(Self.stocks[$0]! * 100)" }.joined(separator: "\n")).utf8).write(to: url)
        session.open(url)
        XCTAssertEqual(session.preview?.returns.count, Self.stocks.count)
        var stored = try await database.fetchFinancialSnapshot().portfolio.stockHistory
        XCTAssertNil(stored)
        await session.savePreview()
        XCTAssertEqual(session.history?.name, "returns.csv")
        session.run(); await session.settle()
        XCTAssertNotNil(session.result)
        await session.check()
        XCTAssertEqual(session.checks?.map(\.years), [5, 10, 20])
        // Public data stays when the ledger is erased, and leaves when removed.
        try await database.resetLedgerData()
        stored = try await database.fetchFinancialSnapshot().portfolio.stockHistory
        XCTAssertNotNil(stored)
        await session.removeHistory()
        XCTAssertNil(session.history); XCTAssertNil(session.checks)
        do { _ = try await database.executeReadOnly(sql: "SELECT * FROM market_history"); XCTFail("The model could read it.") } catch {}
    }

    func testQuestionsAreReadFromTheUsersWords() throws {
        var ledger = typical()
        func parse(_ text: String, last: GrowthRequest? = nil) -> GrowthIntent? {
            let scope = ConversationScope(lastTool: last.map { FinancialToolRequest(tool: .growth, growth: $0) })
            return GrowthIntent.mayApply(text, scope: scope) ? GrowthIntent.parse(text, snapshot: ledger, scope: scope, today: Self.today) : nil
        }
        func read(_ request: GrowthRequest) -> GrowthIntent { .read(FinancialToolRequest(tool: .growth, growth: request)) }
        let base = GrowthRequest(amount: 20_000, date: Self.month(2031, 12))
        XCTAssertEqual(parse("What are the odds my investments grow by $20,000 by December 2031?"), read(base))
        XCTAssertEqual(parse("How likely is my portfolio to grow $20k in 5 years?"), read(base))
        var other = base
        (other.kind, other.amount, other.monthly) = (.balance, 150_000, 500)
        XCTAssertEqual(parse("What are the chances my portfolio reaches $150k by 2031 if I add $500 a month?"), read(other))
        XCTAssertEqual(parse("What are the chances of my portfolio reaching $150k by 2031 if I add $500 a month?"), read(other))
        other = base; other.accountIDs = [brokerage.id]; other.todaysMoney = true
        XCTAssertEqual(parse("Could my Brokerage grow by $20,000 after inflation by 2031?"), read(other))
        other = base; other.monthly = 200
        XCTAssertEqual(parse("What if I add $200 a month?", last: base), read(other))
        for unclear in ["What are the odds my investments grow by 2031?", "What are the odds my investments grow by $5,000?", "What are the odds my portfolio grows 20% by 2031?", "Will my investments grow by $5,000 by 2020?"] {
            guard case .clarify? = parse(unclear) else { XCTFail("\(unclear): \(String(describing: parse(unclear)))"); continue }
        }
        for question in ["How much did my portfolio grow last year?", "How much are my investments worth?", "What are the odds I overspend?", "Am I on track for my house goal?", "Can I retire at 60?", "How did groceries grow?", "What if I spend $50 less on dining?"] { XCTAssertNil(parse(question, last: base), question) }
        ledger.goals = [FinancialGoal(name: "Portfolio")]
        XCTAssertNil(parse("What are the odds my portfolio grows by $5 by 2030?"))
        let router = QuestionRouter(snapshot: typical(), policy: Self.policy, now: Self.now)
        XCTAssertThrowsError(try router.request(plan: ["tool": "growth_odds", "amount": 5_000], scope: ConversationScope()))
    }

    func testChatAndReportsUseFixedWords() async throws {
        let database = try await seeded(), model = SilentModel()
        let session = AnalystSession(provider: model, defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { try await database.executeReadOnly(sql: $0) }, store: database, clock: { Self.now }, toolbox: toolbox(database), changes: database, goals: database)
        await session.refreshModels()
        session.selectModel("fake:9b")
        session.question = "What are the odds my investments grow by $20,000 by December 2031?"
        await session.ask(clearDraftOnSuccess: true)
        let turn = try XCTUnwrap(session.turns.last), evidence = try XCTUnwrap(turn.evidence.first)
        for part in ["of trials grow by at least $20,000", "the odds could be from", "Based on", "covering 100%", "not a promise"] { XCTAssertTrue(turn.answer.contains(part), "\(part): \(turn.answer)") }
        let prompts = await model.prompts
        XCTAssertEqual(prompts, 0)
        XCTAssertTrue(evidence.figures.contains { $0.label == "Current mix: odds, low end" } && evidence.figures.allSatisfy { $0.basis != .recorded })
        let read = try await database.readLedgerSnapshot(), report = try ReportBuilder(read: read, policy: Self.policy).report(for: turn, createdAt: Self.now), section = report.sections[0]
        XCTAssertEqual(section.tables.map(\.id), ["figures", "projection", "mixes", "stresses", "sources"])
        XCTAssertEqual(section.chart?.y, ["p10", "net", "p90"])
        XCTAssertNoThrow(try report.validated())
        for format in ReportFormat.allCases { XCTAssertFalse(try XCTUnwrap(ReportSession.data(report, format, ReportExportOptions())).isEmpty) }
        XCTAssertEqual(try JSONDecoder().decode(ToolEvidence.self, from: JSONEncoder().encode(evidence)).request, evidence.request)
        // Without a stock file, chat says what is missing instead of giving odds.
        try await database.removeStockHistory()
        session.question = "What are the odds my investments grow by $30,000 by December 2031?"
        await session.ask(clearDraftOnSuccess: true)
        let refused = try XCTUnwrap(session.turns.last)
        XCTAssertTrue(refused.answer.contains("can’t estimate these odds") && refused.answer.contains("Growth odds"), refused.answer)
        XCTAssertEqual(refused.evidence.first?.figures.count, 0)
    }

    private func render(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).foregroundStyle(ShepherdPalette.ink).background(ShepherdPalette.canvas))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0, name)
            guard let directory = ProcessInfo.processInfo.environment["SHEPHERD_RENDER_DIR"], let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(scheme).png"))
        }
    }

    func testScreensLayOut() async throws {
        let database = try await seeded(history: false), session = GrowthSession(store: database, toolbox: toolbox(database))
        await session.load()
        session.request = ask(monthly: 300)
        session.run(); await session.settle()
        try render("growth-missing", GrowthView(session: session, accountIDs: nil), width: 960, height: 720)
        try await database.saveStockHistory(Self.file)
        await session.load()
        session.run(); await session.settle()
        try render("growth", GrowthView(session: session, accountIDs: nil), width: 1_000, height: 1_750)
        try render("growth-narrow", GrowthView(session: session, accountIDs: nil), width: 620, height: 1_950)
        let goal = FinancialGoal(name: "House", accountIDs: [brokerage.id])
        try render("growth-goal-form", GoalEditor(goal: goal, session: GoalsSession(store: database, toolbox: toolbox(database))), width: 720, height: 1_100)
    }
}
