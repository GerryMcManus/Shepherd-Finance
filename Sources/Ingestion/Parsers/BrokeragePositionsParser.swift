import Foundation

struct BrokeragePosition: Sendable {
    let symbol: String; let name: String; let quantity: Decimal?; let costBasis: Decimal?; let price: Decimal?; let value: Decimal
}
struct BrokeragePositionsSnapshot: Sendable, Identifiable {
    var id: String { number }
    let number: String; let name: String; let positions: [BrokeragePosition]
    var total: Decimal { positions.reduce(0) { $0 + $1.value } }
    var label: String { "\(name) (…\(number.suffix(4)))" }
}
enum BrokeragePositionsParser {
    static func parse(_ url: URL) throws -> [BrokeragePositionsSnapshot] {
        let rows = try CSVParser.rows(url)
        guard var header = rows.first else { throw CSVError.invalid("The file is empty.") }
        while let last = header.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { header.removeLast() }
        let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func required(_ options: [String]) throws -> Int { guard let index = options.compactMap({ names.firstIndex(of: $0) }).first else { throw CSVError.invalid("Missing column: \(options[0]). Export the Positions page as CSV.") }; return index }
        let account = try required(["account number"]), accountName = try required(["account name"]), symbol = try required(["symbol"]), description = try required(["description"]), quantity = try required(["quantity"]), value = try required(["current value"])
        let price = names.firstIndex(of: "last price"), cost = names.firstIndex(of: "cost basis total") ?? names.firstIndex(of: "cost basis"), currency = names.firstIndex(of: "currency")
        func number(_ raw: String) -> Decimal? {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
            if text.hasPrefix("(") && text.hasSuffix(")") { text = "-" + text.dropFirst().dropLast() }
            guard text.range(of: "^[+-]?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil else { return nil }
            return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
        }
        var grouped: [String: (String, [BrokeragePosition])] = [:]
        for (i, originalFields) in rows.dropFirst().enumerated() {
            var fields = originalFields
            if fields.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            // Some exports append explanatory footer paragraphs as single-field rows.
            if fields.count == 1 && grouped.count > 0 {
                let footer = fields[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if footer.hasPrefix("the data and information") || footer.hasPrefix("brokerage services") || footer.hasPrefix("date downloaded") { continue }
            }
            let lastRequired = max(account, accountName, symbol, description, value, currency ?? 0)
            guard fields.count > lastRequired, fields.dropFirst(header.count).allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw CSVError.invalid("Unexpected format in row \(i + 2). Nothing was imported.") }
            if fields.count < header.count { fields += Array(repeating: "", count: header.count - fields.count) }
            let id = fields[account].trimmingCharacters(in: .whitespacesAndNewlines)
            let ticker = fields[symbol].trimmingCharacters(in: .whitespacesAndNewlines)
            let name = fields[description].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !ticker.isEmpty, let total = number(fields[value]) else { throw CSVError.invalid("Missing account, symbol, or current value in row \(i + 2). Nothing was imported.") }
            if let currency { let c = fields[currency].trimmingCharacters(in: .whitespacesAndNewlines); guard c.isEmpty || c.uppercased() == "USD" else { throw CSVError.invalid("Non-USD positions are not supported. Nothing was imported.") } }
            let quantityText = fields[quantity].trimmingCharacters(in: .whitespacesAndNewlines)
            let shares = number(quantityText)
            guard shares != nil || ["", "-", "--", "—", "N/A"].contains(quantityText.uppercased()) else { throw CSVError.invalid("Invalid quantity in row \(i + 2). Nothing was imported.") }
            let p = price.flatMap { number(fields[$0]) }
            let basis = cost.flatMap { number(fields[$0]) }
            let display = fields[accountName].trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = grouped[id], existing.0 != display { throw CSVError.invalid("Inconsistent account names in the export.") }
            grouped[id, default: (display, [])].1.append(BrokeragePosition(symbol: ticker, name: name, quantity: shares, costBasis: basis, price: p, value: total))
        }
        guard !grouped.isEmpty else { throw CSVError.invalid("No positions found in this file.") }
        return grouped.map { BrokeragePositionsSnapshot(number: $0.key, name: $0.value.0, positions: $0.value.1) }.sorted { $0.label < $1.label }
    }
}
