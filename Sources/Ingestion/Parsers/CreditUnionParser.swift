import Foundation
import CryptoKit

struct CreditUnionParser: TransactionParser {
    func parse(_ file: URL, accountID: UUID) throws -> [Transaction] {
        let rows = try CSVParser.rows(file)
        guard var header = rows.first else { throw CSVError.invalid("CSV is empty.") }
        while let last = header.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { header.removeLast() }
        let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func col(_ namesToFind: [String]) -> Int? { namesToFind.compactMap { names.firstIndex(of: $0) }.first }
        guard let dateColumn = col(["posting date", "date"]), let amountColumn = col(["amount"]), let descriptionColumn = col(["description", "name"]) else { throw CSVError.invalid("Posted activity CSV needs Posting Date, Amount, and Description columns.") }
        let idColumn = col(["transaction id"]), statusColumn = col(["posting status"]), categoryColumn = col(["transaction category"]), memoColumn = col(["memo"]), extendedColumn = col(["extended description"])
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "MM/dd/yyyy"; formatter.isLenient = false
        var transactions: [Transaction] = []; var seen = Set<String>(); var occurrence: [String: Int] = [:]
        for (index, original) in rows.dropFirst().enumerated() {
            if original.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            guard original.count > max(dateColumn, amountColumn, descriptionColumn), original.dropFirst(header.count).allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw CSVError.invalid("Invalid posted activity row \(index + 2). No transactions were imported.") }
            let fields = original + Array(repeating: "", count: max(0, header.count - original.count))
            func value(_ column: Int?) -> String { column.map { fields[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? "" }
            if let statusColumn { let status = value(statusColumn); guard status.caseInsensitiveCompare("posted") == .orderedSame else { throw CSVError.invalid("Row \(index + 2) is not posted. Export only posted transactions; nothing was imported.") } }
            let dateText = value(dateColumn); let amountText = value(amountColumn).replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
            let parts = dateText.split(separator: "/", omittingEmptySubsequences: false)
            let canonicalDate: String
            if parts.count == 3, parts[0].count <= 2, parts[1].count <= 2, parts[2].count == 4, let month = Int(parts[0]), let day = Int(parts[1]), let year = Int(parts[2]) { canonicalDate = String(format: "%02d/%02d/%04d", month, day, year) } else { canonicalDate = dateText }
            guard let date = formatter.date(from: canonicalDate), formatter.string(from: date) == canonicalDate else { throw CSVError.invalid("Invalid Posting Date in posted activity row \(index + 2). Expected a date like 03/15/2024. No transactions were imported.") }
            guard amountText.range(of: "^[+-]?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil, let amount = Decimal(string: amountText, locale: Locale(identifier: "en_US_POSIX")) else { throw CSVError.invalid("Invalid Amount in posted activity row \(index + 2). No transactions were imported.") }
            let description = value(descriptionColumn).isEmpty ? value(extendedColumn) : value(descriptionColumn)
            guard !description.isEmpty else { throw CSVError.invalid("Missing Description and Extended Description in posted activity row \(index + 2). No transactions were imported.") }
            let source = value(idColumn)
            let fingerprint: String
            if !source.isEmpty {
                guard seen.insert(source).inserted else { throw CSVError.invalid("Duplicate transaction ID in row \(index + 2). No transactions were imported.") }
                fingerprint = "credit-union|\(accountID.uuidString)|\(source)"
            } else {
                let base = "\(accountID.uuidString)|\(canonicalDate)|\(amount)|\(description)"
                let count = occurrence[base, default: 0]; occurrence[base] = count + 1
                fingerprint = "credit-union|" + SHA256.hash(data: Data("\(base)|\(count)".utf8)).map { String(format: "%02x", $0) }.joined()
            }
            let notes = [value(memoColumn), value(extendedColumn)].filter { !$0.isEmpty }.joined(separator: "\n")
            let category = value(categoryColumn)
            transactions.append(Transaction(accountID: accountID, postedAt: date, merchant: description, amount: amount, category: category.isEmpty ? nil : category, memo: notes.isEmpty ? nil : notes, sourceID: fingerprint, needsReview: true))
        }
        return transactions
    }
}
