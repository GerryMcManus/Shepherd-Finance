import XCTest
@testable import LocalFinanceApp

final class InvestmentHistoryTests: XCTestCase, @unchecked Sendable {
    private let id = UUID()
    private let start = MarketDay.date(Date(timeIntervalSince1970: 1_577_898_000))

    private func date(_ offset: Int) -> Date {
        MarketDay.calendar.date(byAdding: .day, value: offset, to: start)!
    }

    private func trade(_ kind: InvestmentTrade.Kind, _ offset: Int, _ shares: Decimal, _ amount: Decimal) throws -> InvestmentTrade {
        try InvestmentTrade(accountID: id, symbol: "ABC", day: date(offset), kind: kind, shares: shares, amount: amount)
    }

    private func performance(_ trades: [InvestmentTrade], shares: Decimal, value: Decimal, days: Int = 365) -> InvestmentPerformance {
        let holding = Holding(accountID: id, symbol: "ABC", name: "Example", quantity: shares, costBasis: nil, marketPrice: nil, currentValue: value)
        let rows = PortfolioAnalysis(holdings: [holding], data: PortfolioData()).positions
        return InvestmentPerformance(positions: rows, trades: trades,
                                     records: [PortfolioRecord(accountID: id, importedAt: date(days), value: value)])
    }

    private func parse(_ text: String) throws -> InvestmentHistoryImport {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try InvestmentHistoryParser.parse(url, accountID: id)
    }

    func testCSVNormalizesShareClassesAndUsesTradeDateBeforeRunDate() throws {
        let result = try parse("""

        Run Date,Trade Date,Account Number,Action,Symbol,Quantity,Amount ($),Currency
        01/06/2020,01/03/2020,TEST,YOU BOUGHT Example (Cash),DEMO,5,"-$1,000.00",USD
        01/10/2020,,TEST,YOU SOLD Example (Cash),DEMO,-1,230.25,USD
        01/16/2020,,TEST,DIVIDEND RECEIVED,ABC,,10,USD
        01/16/2020,,TEST,REINVESTMENT,ABC,0.05,-10,USD
        01/20/2020,,TEST,ELECTRONIC FUNDS TRANSFER RECEIVED,,,300,USD
        01/30/2020,,TEST,DIVIDEND RECEIVED,CASH,,2,USD
        "Date downloaded 02/01/2020"
        """)
        XCTAssertEqual(result.accountNumber, "TEST")
        XCTAssertEqual(result.trades.map(\.key.symbol), ["DEMO", "DEMO", "ABC", "ABC"])
        XCTAssertEqual(result.trades.map(\.cashFlow), [-1000, 230.25, 10, -10])
        XCTAssertEqual(result.trades.map(\.shareChange), [5, -1, 0, 0.05])
        XCTAssertEqual(result.trades[0].day, date(2))
        XCTAssertEqual(result.trades[1].day, date(9))
        XCTAssertEqual(result.skipped.count, 2)
    }

    func testFullActivityExportSelectsLinkedAccountAndKeepsFractionalReinvestments() throws {
        let text = """
        Run Date,Account,Account Number,Action,Symbol,Description,Type,Price ($),Quantity,Commission ($),Fees ($),Accrued Interest ($),Amount ($),Settlement Date
        02/12/2024,Example,A01,REINVESTMENT EXAMPLE FUND (EXMPL) (Cash),EXMPL,Example Fund,Cash,50,0.213,,,,-10.65,
        02/12/2024,Example,A01,DIVIDEND RECEIVED EXAMPLE FUND (EXMPL) (Cash),EXMPL,Example Fund,Cash,0,,,,,10.65,
        02/12/2024,Other,B02,REINVESTMENT EXAMPLE FUND (EXMPL) (Cash),EXMPL,Example Fund,Cash,50,0.4,,,,-20,
        02/12/2024,Other,B02,DIVIDEND RECEIVED EXAMPLE FUND (EXMPL) (Cash),EXMPL,Example Fund,Cash,0,,,,,20,
        02/08/2024,Example,A01,YOU BOUGHT EXAMPLE (ABC) (Cash),ABC,Example,Cash,100,0.073,,,,-7.30,02/09/2024
        02/05/2024,Example,A01,DIRECT DEPOSIT (Cash),,No Description,Cash,0,,,,,75,
        02/01/2024,Example,A01,DIVIDEND RECEIVED MONEY MARKET (CASH) (Cash),CASH,Money Market,Cash,0,,,,,2.40,
        02/01/2024,Example,A01,REINVESTMENT MONEY MARKET (CASH) (Cash),CASH,Money Market,Cash,1,2.4,,,,-2.40,
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let other = UUID()
        let links = [id: "A01", other: "B02"]
        for separator in [",", "\t"] {
            let input = text.replacingOccurrences(of: ",", with: separator)
                .replacingOccurrences(of: " ", with: "\u{a0}")
                .replacingOccurrences(of: "\n", with: "\r\n")
            try input.write(to: url, atomically: true, encoding: .utf8)
            let file = try XCTUnwrap(ActivityFile(url))
            XCTAssertEqual(file.matchingAccounts(links, allowed: [id, other]), [id, other])
            let a = try InvestmentHistoryParser.parse(file, accountID: id, linkedNumber: links[id])
            XCTAssertEqual(a.trades.map(\.shareChange), [Decimal(213) / 1000, 0, Decimal(73) / 1000])
            XCTAssertEqual(a.trades.map(\.cashFlow), [-10.65, 10.65, -7.30])
            XCTAssertEqual(a.skipped.count, 3)
            let b = try InvestmentHistoryParser.parse(file, accountID: other, linkedNumber: links[other])
            XCTAssertEqual(b.trades.map(\.shareChange), [0.4, 0])
            XCTAssertTrue(b.trades.allSatisfy { $0.key.accountID == other })
            XCTAssertThrowsError(try InvestmentHistoryParser.parse(file, accountID: id, linkedNumber: "XX"))
        }
    }

    func testBadImportsAreRejected() {
        let header = "Run Date,Account Number,Action,Symbol,Quantity,Amount ($),Currency\n"
        for bad in ["1/3/2020,TEST,YOU BOUGHT,ABC,3,-300,EUR", "bogus,TEST,YOU SOLD,ABC,1,100,USD",
                    "2/30/2020,TEST,YOU BOUGHT,ABC,3,-300,USD", "1/3/2020,TEST,BUY,ABC,2x,-200,USD",
                    "1/3/2020,TEST,BUY,ABC,2,-200,USD\n1/5/2020,OTHER,SELL,ABC,-1,100,USD"] {
            XCTAssertThrowsError(try parse(header + bad), bad)
        }
    }

    func testXIRRReflectsTimingOfEachPurchaseAndIncludesReinvestmentAndSale() throws {
        let early = try performance([trade(.buy, 0, 1, 100), trade(.buy, 0, 1, 100)], shares: 2, value: 231, days: 730)
        let late = try performance([trade(.buy, 0, 1, 100), trade(.buy, 365, 1, 100)], shares: 2, value: 231, days: 730)
        XCTAssertEqual(early.gain, 31)
        XCTAssertEqual(early.gain, late.gain)
        XCTAssertEqual(try XCTUnwrap(late.annualReturn), 0.10, accuracy: 1e-8)
        XCTAssertLessThan(try XCTUnwrap(early.annualReturn), try XCTUnwrap(late.annualReturn))
        let invested = try performance([trade(.buy, 0, 1, 100), trade(.dividend, 90, 0, 10), trade(.reinvest, 90, 0.1, 10),
                                        trade(.sell, 365, 0.5, 50)], shares: 0.6, value: 60)
        XCTAssertEqual(invested.gain, 10)
        XCTAssertEqual(try XCTUnwrap(invested.annualReturn), 0.1, accuracy: 1e-8)
        XCTAssertEqual(invested.firstPurchase, start)
        let split = try performance([trade(.buy, 0, 1, 100), trade(.split, 90, 1, 0)], shares: 2, value: 90)
        XCTAssertEqual(try XCTUnwrap(split.annualReturn), -0.10, accuracy: 1e-8)
    }

    func testUnreconciledSharesAndMissingDistributionsSuppressReturn() throws {
        let buy = try trade(.buy, 0, 1, 100)
        let examples = try [
            performance([buy], shares: 2, value: 120),
            performance([buy, trade(.reinvest, 5, 0.2, 10)], shares: 1.2, value: 120),
            performance([buy, trade(.sell, 10, 2, 200), trade(.buy, 30, 2, 200)], shares: 1, value: 120),
            performance([buy, trade(.buy, 370, 1, 100)], shares: 2, value: 220)
        ]
        for example in examples {
            XCTAssertFalse(example.issues.isEmpty)
            XCTAssertNil(example.annualReturn)
            XCTAssertNil(example.gain)
        }
        XCTAssertNil(InvestmentPerformance.xirr([start: -100, date(365): 330, date(730): -360, date(1095): 130]))
    }

    func testSameTickerDoesNotCrossAccountsAndSoldPositionsCount() throws {
        let other = UUID()
        let sold = try [trade(.buy, 0, 1, 100), trade(.sell, 365, 1, 115)]
        let shares = Holding(accountID: other, symbol: "ABC", name: "Example", quantity: 1, costBasis: nil, marketPrice: nil, currentValue: 105)
        let records = [PortfolioRecord(accountID: other, importedAt: date(365), value: 105)]
        let rows = PortfolioAnalysis(holdings: [shares], data: PortfolioData()).positions
        let otherBuy = try InvestmentTrade(accountID: other, symbol: "ABC", day: start, kind: .buy, shares: 1, amount: 100)
        let combined = InvestmentPerformance(positions: rows, trades: sold + [otherBuy], records: records)
        XCTAssertEqual(combined.gain, 20)
        XCTAssertEqual(try XCTUnwrap(combined.annualReturn), 0.1, accuracy: 1e-8)
        XCTAssertNil(InvestmentPerformance(positions: rows, trades: [sold[0]], records: records).gain)
    }

    func testTradeImportsPersistAcrossSnapshotReplacementAndDeduplicateByOccurrence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 31, count: 32)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        let account = Account(id: id, name: "Example", institution: "Brokerage", kind: .brokerage, balance: 200)
        let row = Holding(accountID: id, symbol: "ABC", name: "Example", quantity: 2, costBasis: 200, marketPrice: 100, currentValue: 200)
        try await store.importBrokeragePositions(account: account, brokerageNumber: "TEST", holdings: [row])
        let two = try [trade(.buy, 0, 1, 100), trade(.buy, 0, 1, 100)]
        let wrong = InvestmentHistoryImport(accountNumber: "OTHER", trades: two, skipped: [])
        do { _ = try await store.addInvestmentHistory(wrong, accountID: id); XCTFail("Wrong account accepted") }
        catch CSVError.invalid(_) {}
        let batch = InvestmentHistoryImport(accountNumber: "TEST", trades: two, skipped: [])
        let added = try await store.addInvestmentHistory(batch, accountID: id)
        let repeated = try await store.addInvestmentHistory(batch, accountID: id)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(repeated, 0)
        try await store.importBrokeragePositions(account: account, brokerageNumber: "TEST", holdings: [row])
        let reopened = DatabaseManager(directory: directory)
        try await reopened.open(key: key)
        let data = try await reopened.portfolioData(symbols: ["ABC"])
        XCTAssertEqual(data.trades.count, 2)
        try await reopened.removeInvestmentTrade(two[0])
        let remaining = try await reopened.portfolioData(symbols: ["ABC"])
        XCTAssertEqual(remaining.trades, [two[1]])
        let transactions = try await reopened.fetchTransactions()
        XCTAssertTrue(transactions.isEmpty)
    }

    func testLongPeriodsAndShortCache() throws {
        let history = Dictionary(uniqueKeysWithValues: (0...3652).map { (date($0), Double($0 + 100)) })
        let prices = MarketSecurity(symbol: "ABC", price: 20, asOf: start, fetchedAt: start, instrument: "EQUITY", history: history)
        let row = Holding(accountID: id, symbol: "ABC", name: "Example", quantity: 2, costBasis: nil, marketPrice: 10, currentValue: 20)
        let analysis = PortfolioAnalysis(holdings: [row], data: PortfolioData())
        for period in [PerformancePeriod.twoYears, .threeYears, .fiveYears, .tenYears] {
            let model = PortfolioPerformance(analysis: analysis, securities: ["ABC": prices], period: period)
            XCTAssertGreaterThan(model.points.count, period.rawValue * 30)
            XCTAssertFalse(model.shortened)
        }
        var old = prices
        old.history = history.filter { $0.key < date(365) }
        XCTAssertTrue(PortfolioPerformance(analysis: analysis, securities: ["ABC": old], period: .fiveYears).shortened)
    }
}
