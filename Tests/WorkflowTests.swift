import XCTest
@testable import LocalFinanceApp

final class WorkflowTests: XCTestCase {
    func testBackupEncryptionAndTampering() throws {
        let key = Data(repeating: 17, count: 32)
        let password = UUID().uuidString
        let backup = try KeyBackup.encrypt(key, password: password)
        XCTAssertEqual(try KeyBackup.decrypt(backup, password: password), key)
        XCTAssertThrowsError(try KeyBackup.decrypt(backup, password: password + "-wrong"))
        XCTAssertThrowsError(try KeyBackup.encrypt(key, password: "short"))
        var corrupted = backup; corrupted[corrupted.count / 2] ^= 1
        XCTAssertThrowsError(try KeyBackup.decrypt(corrupted, password: password))
    }
    func testCSVQuotesAndInvalidDates() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try "Transaction Date,Description,Debit,Credit\n03/18/2024,\"Coffee, Inc\",6.75,\n".write(to: url, atomically: true, encoding: .utf8)
        let items = try BankCSVParser().parse(url, accountID: UUID())
        XCTAssertEqual(items.first?.merchant, "Coffee, Inc"); XCTAssertEqual(items.first?.amount, -6.75)
        try "Transaction Date,Description,Debit,Credit\ninvalid,Coffee,6.75,\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try BankCSVParser().parse(url, accountID: UUID()))
    }
    func testBrokerageActivityHeadersAndMultipleAccountRejection() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let header = "Run Date,Account,Account Number,Action,Symbol,Description,Type,Price ($),Quantity,Commission ($),Fees ($),Accrued Interest ($),Amount ($),Settlement Date\n"
        let first = "03/18/2024,IRA,DEMO0001,REINVEST,ABC,Dividend,Cash,10,1,0,0,0,\"$10.00\",03/19/2024\n"
        try (header + first).write(to: url, atomically: true, encoding: .utf8)
        let parsed = try BrokerageCSVParser().parse(url, accountID: UUID())
        XCTAssertEqual(parsed.first?.amount, 10); XCTAssertEqual(parsed.first?.merchant, "Dividend")
        let second = "03/18/2024,IRA,DEMO0002,BUY,ABC,Purchase,Cash,10,1,0,0,0,-10,03/19/2024\n"
        try (header + first + second).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try BrokerageCSVParser().parse(url, accountID: UUID()))
    }
}
