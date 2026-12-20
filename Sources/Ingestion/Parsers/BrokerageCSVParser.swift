import Foundation
import CryptoKit

struct BrokerageCSVParser: TransactionParser {
    func parse(_ file: URL, accountID: UUID) throws -> [Transaction] {
        let rows = try CSVParser.rows(file)
        if let header = rows.first, let index = header.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "account number" }) {
            let numbers = Set(rows.dropFirst().filter { $0.count == header.count }.map { $0[index].trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            guard numbers.count == 1 else { throw CSVError.invalid("Export activity for one brokerage account at a time.") }
        }
        return try CSVParser.parse(file, accountID: accountID, dateKeys: ["run date", "date"], merchantKeys: ["description", "action", "symbol"], amountKeys: ["amount ($)", "amount"])
    }
}
enum CSVError: LocalizedError { case invalid(String); var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil } }
enum CSVParser {
    static func rows(_ file: URL, detectTabs: Bool = false) throws -> [[String]] {
        let input = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        let separator: Character = detectTabs && input.split(whereSeparator: { $0.isNewline }).prefix(8).contains {
            $0.contains("\t") && $0.localizedCaseInsensitiveContains("action") && $0.localizedCaseInsensitiveContains("symbol")
        } ? "\t" : ","
        return try split(input, separator: separator)
    }
    static func split(_ input: String, separator: Character) throws -> [[String]] {
        var rows: [[String]] = []; var row: [String] = []; var field = ""; var quoted = false; var iterator = input.makeIterator(); var pending: Character?
        while let c = pending ?? iterator.next() {
            pending = nil
            if c == "\"" {
                if quoted { if let next = iterator.next() { if next == "\"" { field.append("\"") } else { quoted = false; pending = next } } else { quoted = false } }
                else if field.isEmpty { quoted = true } else { throw CSVError.invalid("Unexpected quote in CSV.") }
            } else if !quoted && c == separator { row.append(field); field = "" }
            else if !quoted && (c == "\n" || c == "\r\n" || c == "\r") { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(c) }
        }
        guard !quoted else { throw CSVError.invalid("Unclosed quoted field.") }
        if !row.isEmpty || !field.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
    static func parse(_ file: URL, accountID: UUID, dateKeys: [String], merchantKeys: [String], amountKeys: [String]) throws -> [Transaction] {
        let rows = try rows(file)
        guard let header = rows.first else { throw CSVError.invalid("CSV is empty.") }
        let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ keys: [String]) -> Int? { keys.compactMap { names.firstIndex(of: $0) }.first }
        guard let dateIndex = column(dateKeys), column(merchantKeys) != nil else { throw CSVError.invalid("Missing date or description column.") }
        let merchantIndices = merchantKeys.compactMap { names.firstIndex(of: $0) }
        let amountIndex = column(amountKeys), debitIndex = names.firstIndex(of: "debit"), creditIndex = names.firstIndex(of: "credit")
        guard amountIndex != nil || debitIndex != nil || creditIndex != nil else { throw CSVError.invalid("Missing amount column.") }
        func amount(_ text: String) -> Decimal? { let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ""); if value.hasPrefix("(") && value.hasSuffix(")") { return Decimal(string: "-" + value.dropFirst().dropLast()) }; return Decimal(string: value) }
        let formats = ["yyyy-MM-dd", "MM/dd/yyyy", "M/d/yyyy", "MM/dd/yy"]
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
        var result: [Transaction] = []; var occurrences: [String: Int] = [:]
        for (offset, fields) in rows.dropFirst().enumerated() {
            if fields.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            if fields.count == 1 {
                let footer = fields[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if footer.hasPrefix("the data and information") || footer.hasPrefix("brokerage services") || footer.hasPrefix("date downloaded") { continue }
            }
            guard fields.count == header.count else { throw CSVError.invalid("Row \(offset + 2) has the wrong number of fields.") }
            let dateString = fields[dateIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let date = formats.lazy.compactMap { format -> Date? in formatter.dateFormat = format; formatter.isLenient = false; return formatter.date(from: dateString) }.first
            let value: Decimal? = amountIndex.flatMap { amount(fields[$0]) } ?? ((debitIndex.flatMap { amount(fields[$0]) }).map { -abs($0) } ?? creditIndex.flatMap { amount(fields[$0]) })
            let merchant = merchantIndices.map { fields[$0].trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            guard let date, let value, let merchant else { throw CSVError.invalid("Invalid date, amount, or description on row \(offset + 2). No rows were imported.") }
            let canonical = "\(accountID.uuidString)|\(dateString)|\(value)|\(merchant)"
            let count = occurrences[canonical, default: 0]; occurrences[canonical] = count + 1
            let fingerprint = SHA256.hash(data: Data("\(canonical)|\(count)".utf8)).map { String(format: "%02x", $0) }.joined()
            result.append(Transaction(accountID: accountID, postedAt: date, merchant: merchant, amount: value, sourceID: fingerprint))
        }
        return result
    }
}
