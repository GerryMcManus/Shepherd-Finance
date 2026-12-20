import XCTest
@testable import LocalFinanceApp

final class PortfolioStorageTests: XCTestCase, @unchecked Sendable {
    func testRecordsCacheAndTargetsSurviveReopenWithoutChangingSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 31, count: 32)
        let db = DatabaseManager(directory: directory)
        try await db.open(key: key)
        let day = MarketDay.date(Date())
        var account = Account(name: "Example", institution: "Brokerage", kind: .brokerage, balance: 10)
        var row = Holding(accountID: account.id, symbol: "XYZ", name: "Example", quantity: 1, costBasis: 5, marketPrice: 10, currentValue: 10)
        try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO", holdings: [row], importedAt: day)
        row.currentValue = 12
        account.balance = 12
        try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO", holdings: [row], importedAt: day.addingTimeInterval(1))
        var invalid = row
        invalid.accountID = UUID()
        do {
            try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO", holdings: [invalid], importedAt: day.addingTimeInterval(86_400))
            XCTFail("Invalid record was saved")
        } catch {}
        let preferences = AllocationPreferences(classes: ["XYZ": .equity], targets: [.cash: 2000, .equity: 8000])
        try await db.saveAllocation(preferences)
        let history: [Date: Double] = [day: 15, day.addingTimeInterval(-86400): 14]
        let market = MarketSecurity(symbol: "XYZ", price: 15, asOf: day, fetchedAt: day.addingTimeInterval(2), instrument: "ETF",
                                    history: history, profile: SecurityProfile(asset: .equity, constituents: ["BBB": 0.25]))
        try await db.saveMarketData([market])
        let next = MarketSecurity(symbol: "XYZ", price: 16, asOf: day.addingTimeInterval(5), fetchedAt: day.addingTimeInterval(6),
                                  instrument: "ETF", history: [:])
        try await db.saveMarketData([next])
        try await db.saveMarketData([market])
        let reopened = DatabaseManager(directory: directory)
        try await reopened.open(key: key)
        let data = try await reopened.portfolioData(symbols: ["XYZ"])
        let holdings = try await reopened.fetchHoldings()
        let accounts = try await reopened.fetchAccounts()
        XCTAssertEqual(accounts.first?.balance, 12)
        XCTAssertEqual(holdings, [row])
        XCTAssertEqual(data.securities["XYZ"]?.price, 16)
        XCTAssertEqual(data.securities["XYZ"]?.history, history)
        XCTAssertEqual(data.securities["XYZ"]?.profile?.constituents, ["BBB": 0.25])
        XCTAssertEqual(data.preferences.targets, preferences.targets)
        XCTAssertEqual(data.preferences.classes, preferences.classes)
        XCTAssertEqual(data.records.map(\.value), [12])
        XCTAssertEqual(PortfolioAnalysis(holdings: holdings, data: data).total, 16)
    }
}
