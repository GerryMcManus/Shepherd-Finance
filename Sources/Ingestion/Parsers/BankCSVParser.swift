import Foundation
protocol TransactionParser { func parse(_ file: URL, accountID: UUID) throws -> [Transaction] }
struct BankCSVParser: TransactionParser { func parse(_ file: URL, accountID: UUID) throws -> [Transaction] { try CSVParser.parse(file, accountID: accountID, dateKeys: ["transaction date", "date"], merchantKeys: ["description"], amountKeys: ["amount"]) } }
