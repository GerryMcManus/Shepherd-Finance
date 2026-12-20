import Foundation
import CryptoKit

struct StatementPreview {
    struct Entry: Identifiable {
        let id: Int
        let context: String
        let amount: Decimal
        let balance: Bool
        let merchant: String
        let day: Date?
        let occurrence: Int
        let automaticDirection: Bool?
    }

    let summary: GmailSummary
    let body: String
    let entries: [Entry]

    init(summary: GmailSummary, body: String) throws {
        self.summary = summary
        let lines = body.components(separatedBy: .newlines).map {
            $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }.filter { !$0.isEmpty }
        self.body = lines.joined(separator: "\n")
        let money = try NSRegularExpression(pattern: #"(?<![\d.,])(?:\(\s*)?[+−-]?\s*\$?\s*[+−-]?(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}(?!\d)\)?"#)
        let dates = try NSRegularExpression(pattern: #"\b(?:\d{1,2}/\d{1,2}/(?:\d{4}|\d{2})|\d{4}-\d{2}-\d{2})\b"#)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.isLenient = false
        var result: [Entry] = []
        var occurrences: [String: Int] = [:]
        for (index, line) in lines.enumerated() where line.count <= 1000 {
            let range = NSRange(line.startIndex..., in: line)
            let values = money.matches(in: line, range: range)
            guard !values.isEmpty else { continue }
            var day: Date?
            if let match = dates.firstMatch(in: line, range: range), let span = Range(match.range, in: line) {
                let raw = String(line[span])
                formatter.dateFormat = raw.contains("-") ? "yyyy-MM-dd" : (raw.split(separator: "/").last?.count == 2 ? "M/d/yy" : "M/d/yyyy")
                day = formatter.date(from: raw)
            }
            let noMoney = money.stringByReplacingMatches(in: line, range: range, withTemplate: " ")
            let label = dates.stringByReplacingMatches(in: noMoney, range: NSRange(noMoney.startIndex..., in: noMoney), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let context = label.isEmpty && index > 0 ? lines[index - 1] + " " + line : line
            let balance = context.range(of: #"(?i)\b(balance|available|ledger|balances)\b"#, options: .regularExpression) != nil
            for match in values {
                guard let span = Range(match.range, in: line) else { continue }
                let raw = line[span].filter { !" $,".contains($0) }.replacingOccurrences(of: "−", with: "-")
                let normalized: String = raw.hasPrefix("(") && raw.hasSuffix(")") ? "-" + String(raw.dropFirst().dropLast()) : raw
                guard normalized.range(of: #"^[+-]?\d{1,12}\.\d\d$"#, options: .regularExpression) != nil,
                      let amount = Decimal(string: String(normalized), locale: Locale(identifier: "en_US_POSIX")) else { continue }
                let key = "\(day?.timeIntervalSince1970 ?? 0)|\(label.lowercased())|\(amount)"
                let occurrence = occurrences[key, default: 0]
                occurrences[key] = occurrence + 1
                let credit = label.range(of: #"(?i)\b(deposit|credit|payroll|refund)\b"#, options: .regularExpression) != nil
                let debit = label.range(of: #"(?i)\b(debit|withdrawal|purchase)\b"#, options: .regularExpression) != nil
                let positive = normalized.hasPrefix("+") || credit
                let negative = amount < 0 || debit
                let definite = positive != negative && values.count == 1 && dates.numberOfMatches(in: line, range: range) == 1
                result.append(Entry(id: result.count, context: context, amount: amount, balance: balance,
                                    merchant: label, day: day, occurrence: occurrence, automaticDirection: definite ? positive : nil))
                if result.count > 200 { throw GmailError("Too many amounts for one preview. Use a shorter summary.") }
            }
        }
        entries = result
    }

    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func pending(_ entry: Entry, account: UUID, incoming: Bool) throws -> PendingTransaction {
        guard let day = entry.day, !entry.merchant.isEmpty, !entry.balance, entry.amount != 0 else {
            throw GmailError("Choose a dated transaction with a description and nonzero amount.")
        }
        let amount = incoming ? entry.amount.magnitude : -entry.amount.magnitude
        let key = "\(day.timeIntervalSince1970)|\(entry.merchant.lowercased())|\(entry.amount)|\(entry.occurrence)"
        return PendingTransaction(accountID: account, day: day, merchant: entry.merchant, amount: amount,
                                  sourceID: "cu-summary:" + Self.fingerprint(key))
    }
}
