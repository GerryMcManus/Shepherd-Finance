import Foundation
import CryptoKit

protocol TransactionParser { func parse(_ file: URL, accountID: UUID) throws -> [Transaction] }

struct BankCSVParser: TransactionParser, Equatable, Sendable {
    var date = "", description = "", amount = "", debit = "", credit = "", direction = ""
    var dayFirst = false, decimalComma = false, reverseSign = false
    var skip = 0
    var headerless = false

    private func key(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private struct Columns {
        let date: Int, description: Int
        let type: Int?
        let amount: Int?, debit: Int?, credit: Int?, direction: Int?, status: Int?, account: Int?, category: Int?
    }

    private func columns(_ header: [String]) -> Columns? {
        let names = header.map(key)
        func find(_ override: String, _ defaults: [String]) -> Int? {
            let name = override.trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("#"), let n = Int(name.dropFirst()), n > 0, n <= names.count { return n - 1 }
            for alias in name.isEmpty ? defaults : [name] {
                let matches = names.indices.filter { names[$0] == key(alias) }
                if matches.count == 1 { return matches[0] }
            }
            return nil
        }
        guard let d = find(date, ["transaction date","date","posting date","posted date","post date","date posted","booking date","value date","effective date","trans date"]),
              let m = find(description, ["description","transaction description","payee","merchant","merchant name","details","narrative","particulars","memo","name","reference"]) else { return nil }
        let a = debit.isEmpty && credit.isEmpty ? find(amount, ["amount","transaction amount","net amount","amount USD","value","signed amount"]) : nil
        let out = a == nil ? find(debit, debit.isEmpty && !credit.isEmpty ? [] : ["debit","debit amount","withdrawal","withdrawals","money out","paid out","charges","debits","outflow"]) : nil
        let incoming = a == nil ? find(credit, credit.isEmpty && !debit.isEmpty ? [] : ["credit","credit amount","deposit","deposits","money in","paid in","credits","inflow"]) : nil
        let flag = a == nil ? nil : find(direction, ["debit credit","credit debit","dr cr","cr dr","direction","debit credit indicator","credit debit indicator"])
        let used = [d,m,a,out,incoming,flag].compactMap { $0 }
        guard Set(used).count == used.count, a != nil || out != nil || incoming != nil,
              amount.isEmpty || a != nil, debit.isEmpty || out != nil, credit.isEmpty || incoming != nil,
              direction.isEmpty || flag != nil else { return nil }
        return Columns(date: d, description: m, type: find("", ["type","transaction type"]), amount: a, debit: out, credit: incoming, direction: flag,
                       status: find("", ["posting status","status","transaction status"]), account: find("", ["account number","account id"]),
                       category: find("", ["category","transaction category"]))
    }

    private func money(_ raw: String) -> Decimal? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("("), text.hasSuffix(")") { text = "-" + text.dropFirst().dropLast() }
        text = text.replacingOccurrences(of: #"^([+-]?)[$€£]\s*"#, with: "$1", options: .regularExpression)
        if decimalComma {
            text = String(text.map { $0 == "," ? "." : ($0 == "." ? "," : $0) })
        }
        guard text.range(of: #"^[+-]?(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: text.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX"))
    }

    private func value(_ row: [String], _ c: Columns) -> Decimal? {
        if let index = c.amount {
            guard let number = money(row[index]) else { return nil }
            if let type = c.type, c.direction == nil, !reverseSign {
                switch key(row[type]) {
                case "dr", "debit": return -abs(number)
                case "cr", "credit": return abs(number)
                default: break
                }
            }
            if let flag = c.direction {
                switch key(row[flag]) {
                case "dr","d","debit","withdrawal","out","purchase": return -abs(number)
                case "cr","c","credit","deposit","in","refund": return abs(number)
                default: return nil
                }
            }
            return reverseSign ? -number : number
        }
        let out = c.debit.map { row[$0] } ?? ""
        let incoming = c.credit.map { row[$0] } ?? ""
        guard !out.isEmpty || !incoming.isEmpty,
              let debit = money(out.isEmpty ? "0" : out), let credit = money(incoming.isEmpty ? "0" : incoming),
              debit == 0 || credit == 0 else { return nil }
        return abs(credit) - abs(debit)
    }

    func parse(_ file: URL, accountID: UUID) throws -> [Transaction] {
        let formats = ["yyyy-MM-dd", "yyyyMMdd", dayFirst ? "d/M/yyyy" : "M/d/yyyy",
                       dayFirst ? "d/M/yy" : "M/d/yy", "d MMM yyyy", "MMM d, yyyy"]
        let formatters = formats.map { format in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = format
            f.isLenient = false
            return f
        }
        func parseDate(_ raw: String) -> Date? {
            let parts = raw.split(omittingEmptySubsequences: false, whereSeparator: { "/.-".contains($0) })
            if parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
                if parts[0].count == 4 { return formatters[0].date(from: parts.joined(separator: "-")) }
                guard [2, 4].contains(parts[2].count) else { return nil }
                return formatters[parts[2].count == 2 ? 3 : 2].date(from: parts.joined(separator: "/"))
            }
            if raw.count == 8, raw.allSatisfy(\.isNumber) { return formatters[1].date(from: raw) }
            return formatters[4].date(from: raw) ?? formatters[5].date(from: raw)
        }
        let input = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        for separator: Character in [",",";","\t","|"] {
            guard let rows = try? CSVParser.split(input, separator: separator), rows.indices.contains(skip) else { continue }
            let candidates = headerless || skip > 0 ? 1 : 30
            for i in rows.indices.dropFirst(skip).prefix(candidates) where rows[i].count >= 3 {
                let header = headerless ? Array(repeating: "", count: rows[i].count) : rows[i]
                guard let c = columns(header) else { continue }
                var result: [Transaction] = [], occurrences: [String:Int] = [:]
                var accounts = Set<String>()
                for index in rows.indices.dropFirst(headerless ? i : i + 1) {
                    let row = rows[index].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    if row.allSatisfy(\.isEmpty) { continue }
                    guard row.count == header.count else { throw CSVError.invalid("Check the column count on row \(index + 1).") }
                    if let status = c.status, !["posted","complete","completed","cleared","settled","booked"].contains(key(row[status])) {
                        throw CSVError.invalid("Export only posted transactions. Check the status on row \(index + 1).")
                    }
                    if let account = c.account {
                        accounts.insert(row[account])
                        guard accounts.count == 1 else { throw CSVError.invalid("Export one account at a time.") }
                    }
                    let raw = row[c.date], merchant = row[c.description]
                    guard !merchant.isEmpty, let amount = value(row, c),
                          let day = parseDate(raw) else {
                        throw CSVError.invalid("Check the date, description and amounts on row \(index + 1).")
                    }
                    // Preserve existing bank import fingerprints across upgrades.
                    let base = "\(accountID.uuidString)|\(raw)|\(amount)|\(merchant)"
                    let n = occurrences[base, default: 0]
                    occurrences[base] = n + 1
                    let id = SHA256.hash(data: Data("\(base)|\(n)".utf8)).map { String(format: "%02x", $0) }.joined()
                    let category = c.category.map { row[$0] } ?? ""
                    result.append(Transaction(accountID: accountID, postedAt: day, merchant: merchant, amount: amount,
                                              category: category.isEmpty ? nil : category, sourceID: id))
                }
                return result
            }
        }
        throw CSVError.invalid("Check the CSV headers or set custom bank columns. Map a date, description and either an amount or debit and credit columns.")
    }
}
