import XCTest
@testable import LocalFinanceApp

final class BankImportTests: XCTestCase {
    private let account = UUID()
    private func parse(_ text: String, _ parser: BankCSVParser = BankCSVParser()) throws -> [Transaction] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try parser.parse(url, accountID: account)
    }

    func testSplitAmountsAndStableRepeatedRows() throws {
        let csv = """
        Example statement
        Posted Date,Payee,Money Out,Money In
        04/17/2024,"Example, Shop","$1,250.25",0
        04/17/2024,"Example, Shop","$1,250.25",0
        04/18/2024,Demo refund,0,5
        """
        let rows = try parse(csv)
        XCTAssertEqual(rows.map(\.amount), [-1250.25, -1250.25, 5])
        XCTAssertEqual(Set(rows.map(\.sourceID)).count, 3)
        XCTAssertEqual(rows.map(\.sourceID), try parse(csv).map(\.sourceID))
    }

    func testCustomNamesAndRegionalFormat() throws {
        let csv = "Day;Shop;Total;Side\n04/07/2024;Example;1.234,50;DR"
        let rows = try parse(csv, BankCSVParser(date: "Day", description: "Shop", amount: "Total", direction: "Side", dayFirst: true, decimalComma: true))
        XCTAssertEqual(rows.first?.amount, -1234.50)
        XCTAssertEqual(rows.first?.postedAt, ISO8601DateFormatter().date(from: "2024-07-04T00:00:00Z"))
    }

    func testTwoDigitYearAndTypeColumn() throws {
        let row = try XCTUnwrap(parse("Date,Merchant,Amount,Type\n05/03/24,Sample,6,Debit").first)
        XCTAssertEqual(row.postedAt, ISO8601DateFormatter().date(from: "2024-05-03T00:00:00Z"))
        XCTAssertEqual(row.amount, -6)
    }

    func testNoHeaderAndSign() throws {
        let parser = BankCSVParser(date: "#1", description: "#2", amount: "#3", reverseSign: true, skip: 1, headerless: true)
        XCTAssertEqual(try parse("Sample\n2024-01-25|Shop|12.30", parser).first?.amount, -12.30)
        XCTAssertEqual(try parse("Date\tDetails\tAmount\n2024-01-25\tShop\t(5.60)").first?.amount, -5.60)
    }

    func testAmbiguousOrInvalidRowsAbortImport() {
        for csv in [
            "Date,Merchant,Debit,Credit\n04/17/2024,Shop,7,5",
            "Date,Merchant,Amount\n04/17/2024,Shop,7abc",
            "Date,Merchant,Amount\n02/30/2024,Shop,7",
            "Date,Merchant,Amount,Status\n04/17/2024,Shop,7,Pending",
            "Date,Merchant,Amount,Account Number\n04/17/2024,Shop,7,A\n04/18/2024,Shop,7,B"
        ] { XCTAssertThrowsError(try parse(csv)) }
    }
}
