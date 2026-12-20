import XCTest
@testable import LocalFinanceApp

final class MarketDataTests: XCTestCase, @unchecked Sendable {
    func testProviderShareClassAliases() {
        let variants = ["BRKB", "brk.b", " BRK/B ", "BRK B", "BRK-B"]
        XCTAssertEqual(Set(variants.compactMap(MarketDataClient.ticker)), ["BRK-B"])
        XCTAssertEqual(MarketDataClient.ticker("BRKA"), "BRK-A")
        XCTAssertEqual(MarketDataClient.ticker("ABB"), "ABB")
        XCTAssertNil(MarketDataClient.ticker("BRK/B/extra"))
    }

    func testShareClassUsesSameQuoteHistoryAndSectorKey() async throws {
        let variants = ["DEMO.B", " demo-b "]
        let client = MarketDataClient { url in
            if url == SecurityProfile.directoryURL {
                return Data(#"{"columns":["ticker","sector"],"stocks":[["DEMO.B","Financials"]]}"#.utf8)
            }
            let symbol = url.lastPathComponent
            XCTAssertTrue(["DEMO-B", MarketDataClient.benchmark].contains(symbol))
            let times = (0...24).map { 1704216600 + 86400 * $0 }
            let prices = (0...24).map { 100 + ($0 % 4) }
            return Data("""
            {"chart":{"result":[{"meta":{"symbol":"\(symbol)","currency":"USD","instrumentType":"EQUITY","regularMarketPrice":100,"regularMarketTime":1706290200},
              "timestamp":\(times),"indicators":{"adjclose":[{"adjclose":\(prices)}]}}]}}
            """.utf8)
        }
        let result = try await client.refresh(symbols: Set(variants))
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.securities.count, 2)
        XCTAssertEqual(result.securities["DEMO-B"]?.profile?.sectors, ["Financials": 1])
        let holding = Holding(accountID: UUID(), symbol: "DEMO.B", name: "Example", quantity: 1,
                              costBasis: 80, marketPrice: 95, currentValue: 95)
        let analysis = PortfolioAnalysis(holdings: [holding], data: PortfolioData(securities: result.securities))
        XCTAssertEqual(analysis.positions.first?.holding.symbol, "DEMO.B")
        let model = PortfolioPerformance(analysis: analysis, securities: result.securities, period: .year)
        XCTAssertNil(model.unavailable)
        XCTAssertEqual(model.dailyCount, 24)
        XCTAssertEqual(try XCTUnwrap(model.beta), 1, accuracy: 1e-8)
        XCTAssertNotNil(model.riskScore)
    }

    func testRefreshUsesOnlyValidSymbolsAndJoinsFundSectorsLocally() async throws {
        let client = MarketDataClient { url in
            let json: String
            switch url.path.removingPercentEncoding {
            case "/v8/finance/chart/AAA", "/v8/finance/chart/^SP500TR":
                let symbol = url.lastPathComponent
                json = """
                {"chart":{"result":[{"meta":{"symbol":"\(symbol)","currency":"USD","instrumentType":"MUTUALFUND","regularMarketPrice":45.35,"regularMarketTime":1704475800},
                  "timestamp":[1704216600,1704303000,1704389400,1704475800],
                  "indicators":{"adjclose":[{"adjclose":[40,null,-20,45]}]}}]}}
                """
            case "/api/v1/ownership-index.json":
                json = #"{"columns":["ticker","sector"],"stocks":[["BBB","Technology"],["CCC",null]]}"#
            case "/api/v1/fund/aaa.json":
                json = #"{"ticker":"AAA","kind":"mutual_fund","stock_pct":97,"holdings":{"BBB":31,"CCC":44.3},"holdings_as_of":"2025-12-31"}"#
            case "/v8/finance/chart/FAIL": throw URLError(.timedOut)
            default: XCTFail("Unexpected request \(url)"); throw URLError(.badURL)
            }
            return Data(json.utf8)
        }
        let result = try await client.refresh(symbols: ["aaa", "AAA", "X/PRIVATE", "12345678", "**", "FAIL"])
        XCTAssertEqual(result.failed, ["FAIL"])
        XCTAssertEqual(result.securities.count, 2)
        let fund = try XCTUnwrap(result.securities["AAA"])
        XCTAssertEqual(fund.price, Decimal(string: "45.35"))
        XCTAssertEqual(fund.history.values.sorted(), [40, 45])
        XCTAssertEqual(fund.profile?.asset, .equity)
        XCTAssertEqual(fund.profile?.sectors, ["Technology": 0.31])
        XCTAssertEqual(fund.profile?.holdingsDate, "2025-12-31")
        XCTAssertEqual(MarketDataClient.ticker("brk.b"), "BRK-B")
    }

    func testRejectsUnexpectedQuotes() async throws {
        for (symbol, currency, price) in [("OTHER", "USD", 10), ("ABC", "EUR", 1), ("ABC", "USD", 0)] {
            let client = MarketDataClient { _ in
                Data("""
                {"chart":{"result":[{"meta":{"symbol":"\(symbol)","currency":"\(currency)","instrumentType":"EQUITY","regularMarketPrice":\(price),"regularMarketTime":1704475800}}]}}
                """.utf8)
            }
            do { _ = try await client.prices(symbol: "ABC"); XCTFail("Invalid quote accepted") }
            catch { XCTAssertEqual((error as? URLError)?.code, .cannotParseResponse) }
        }
    }

    func testPeriodicUpdateOnlyRequestsYahooQuotes() async throws {
        let client = MarketDataClient { url in
            XCTAssertEqual(url.host, "query1.finance.yahoo.com")
            XCTAssertTrue(url.query?.contains("range=1d") == true)
            return Data("""
            {"chart":{"result":[{"meta":{"symbol":"\(url.lastPathComponent)","currency":"USD","instrumentType":"EQUITY","regularMarketPrice":23,"regularMarketTime":1704475800}}]}}
            """.utf8)
        }
        let response = try await client.refresh(symbols: ["ABC"], quotesOnly: true)
        XCTAssertEqual(response.securities["ABC"]?.price, 23)
        XCTAssertEqual(response.failed, [])
        XCTAssertTrue(response.missingProfiles.isEmpty)
        XCTAssertTrue(response.securities["ABC"]?.history.isEmpty == true)
    }

    func testLivePublicExamples() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHEPHERD_MARKET_SMOKE"] == "1")
        let input = ProcessInfo.processInfo.environment["SHEPHERD_MARKET_SYMBOLS"] ?? ""
        let symbols = input.components(separatedBy: ",").compactMap(MarketDataClient.ticker)
        try XCTSkipUnless(symbols.count >= 2)
        let result = try await MarketDataClient().refresh(symbols: Set(symbols))
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.missingProfiles, [])
        for ticker in symbols + [MarketDataClient.benchmark] {
            let item = try XCTUnwrap(result.securities[ticker], ticker)
            XCTAssertGreaterThan(item.history.count, 2_000, ticker)
            XCTAssertGreaterThan(item.price, 0)
            if ticker != MarketDataClient.benchmark {
                XCTAssertFalse(item.profile?.sectors.isEmpty ?? true, ticker)
                if symbols.prefix(2).contains(ticker) { XCTAssertGreaterThan(item.profile?.constituents.count ?? 0, 100, ticker) }
            }
        }
        let example = symbols.map {
            Holding(accountID: UUID(), symbol: $0, name: "Public example", quantity: 1,
                    costBasis: 100, marketPrice: nil, currentValue: 100)
        }
        let portfolio = PortfolioAnalysis(holdings: example, data: PortfolioData(securities: result.securities))
        let model = PortfolioPerformance(analysis: portfolio, securities: result.securities, period: .year)
        XCTAssertGreaterThan(model.dailyCount, 180)
        XCTAssertNotNil(model.beta)
        XCTAssertNotNil(model.riskScore)
        XCTAssertNotNil(model.points.last?.benchmark)
        XCTAssertGreaterThan(try XCTUnwrap(portfolio.overlaps.first).weight, 0)
        XCTAssertEqual(portfolio.sectors.reduce(0) { $0 + $1.weight }, 1, accuracy: 0.0001)
        let updates = try await MarketDataClient().refresh(symbols: Set(symbols), quotesOnly: true)
        XCTAssertEqual(updates.failed, [])
    }
}
