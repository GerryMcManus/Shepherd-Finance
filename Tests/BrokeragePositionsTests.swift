import XCTest
@testable import LocalFinanceApp

final class BrokeragePositionsTests: XCTestCase {
    func fixture(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        try text.write(to: url, atomically: true, encoding: .utf8); return url
    }
    func testMultipleAccountsQuotedValuesAndCash() throws {
        let url = try fixture("""
        Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value,Cost Basis Total
        DEMO0001,Brokerage,ABC,"Example, Inc",10,$12.34,"$1,234.56",$500.00
        DEMO0001,Brokerage,**,Cash,,,25.00,--
        DEMO0002,IRA,XYZ,Fund,2,10.00,20.00,15.00
        "The data and information in this spreadsheet is provided for informational purposes."
        """)
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshots = try BrokeragePositionsParser.parse(url)
        XCTAssertEqual(snapshots.count, 2)
        let brokerage = try XCTUnwrap(snapshots.first { $0.number == "DEMO0001" })
        XCTAssertEqual(brokerage.total, Decimal(string: "1259.56")); XCTAssertEqual(brokerage.positions.first?.name, "Example, Inc")
        XCTAssertNil(brokerage.positions.last?.costBasis)
    }
    func testInvalidOrNonUSDRejected() throws {
        let header = "Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value,Currency\n"
        let bad = try fixture(header + "123,Test,ABC,Example,2,1,invalid,USD\n")
        let foreign = try fixture(header + "123,Test,ABC,Example,2,1,2,EUR\n")
        defer { try? FileManager.default.removeItem(at: bad); try? FileManager.default.removeItem(at: foreign) }
        XCTAssertThrowsError(try BrokeragePositionsParser.parse(bad)); XCTAssertThrowsError(try BrokeragePositionsParser.parse(foreign))
    }
    func testExtraTrailingEmptyFields() throws {
        let header = "Account number,Account name,Symbol,Description,Quantity,Last price,Current value,Type\n"
        let trailing = try fixture(header + "\nTEST1,Individual,ABC,Example,2,$5,$10,Cash,\n")
        let unexpected = try fixture(header + "TEST1,Individual,ABC,Example,2,$5,$10,Cash,unexpected\n")
        let short = try fixture(header + "TEST1,Individual,ABC,Example,2,$5\n")
        defer { try? FileManager.default.removeItem(at: trailing); try? FileManager.default.removeItem(at: unexpected); try? FileManager.default.removeItem(at: short) }
        let result = try BrokeragePositionsParser.parse(trailing)
        XCTAssertEqual(result.first?.positions.first?.symbol, "ABC")
        XCTAssertEqual(result.first?.total, 10)
        XCTAssertThrowsError(try BrokeragePositionsParser.parse(unexpected))
        XCTAssertThrowsError(try BrokeragePositionsParser.parse(short))
    }
    func testMissingQuantityAndOptionalColumns() throws {
        let header = "Account number,Account name,Symbol,Description,Quantity,Last price,Current value,Cost basis total,Type\n"
        let url = try fixture(header + "TEST1,Individual,DEMOX*,Held in money market,-,,75.25\n")
        let missingValue = try fixture(header + "TEST1,Individual,DEMOX*,Held in money market,-,75.25,(Cash)\n")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: missingValue) }
        let snapshot = try XCTUnwrap(BrokeragePositionsParser.parse(url).first)
        XCTAssertEqual(snapshot.total, Decimal(string: "75.25")); XCTAssertNil(snapshot.positions.first?.quantity); XCTAssertNil(snapshot.positions.first?.costBasis)
        XCTAssertEqual(snapshot.positions.first?.symbol, "DEMOX*")
        XCTAssertThrowsError(try BrokeragePositionsParser.parse(missingValue))
    }
    func testSnapshotReplacementAndAccountLink() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 22, count: 32))
        var account = Account(name: "Test", institution: "Brokerage", kind: .brokerage, balance: 100)
        let original = Holding(accountID: account.id, symbol: "ABC", name: "Example", quantity: 2, costBasis: nil, marketPrice: 50, currentValue: 100)
        try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO0001", holdings: [original])
        account.balance = 80
        let updated = Holding(accountID: account.id, symbol: "XYZ", name: "Fund", quantity: nil, costBasis: 50, marketPrice: 20, currentValue: 80)
        try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO0001", holdings: [updated])
        let holdings = try await db.fetchHoldings(); let accounts = try await db.fetchAccounts()
        XCTAssertEqual(holdings.map(\.symbol), ["XYZ"]); XCTAssertEqual(holdings.first?.currentValue, 80); XCTAssertNil(holdings.first?.quantity); XCTAssertEqual(accounts.first?.balance, 80)
        do { try await db.importBrokeragePositions(account: account, brokerageNumber: "DEMO0002", holdings: []); XCTFail("Changed account link accepted") } catch {}
        let after = try await db.fetchHoldings(); XCTAssertEqual(after.map(\.symbol), ["XYZ"])
    }
}
