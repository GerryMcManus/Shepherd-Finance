import Foundation

struct InvestmentHistoryImport {
    let accountNumber: String?
    let trades: [InvestmentTrade]
    let skipped: [String]
}

struct ActivityFile: Identifiable {
    let id = UUID()
    let rows: [[String]]
    let labels: [String]
    let numbers: Set<String>

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    init?(_ file: URL) throws {
        let input = try CSVParser.rows(file, detectTabs: true)
        guard let index = input.firstIndex(where: { row in
            let names = row.map { Self.normalized($0).lowercased() }
            return names.contains("action") && names.contains("symbol") && !names.contains("current value")
        }) else { return nil }
        labels = input[index].map { Self.normalized($0).lowercased() }
        rows = Array(input.dropFirst(index + 1))
        if let col = labels.firstIndex(of: "account number"), let action = labels.firstIndex(of: "action") {
            numbers = Set(rows.compactMap { fields in
                guard fields.indices.contains(col), fields.indices.contains(action),
                      !Self.normalized(fields[action]).isEmpty else { return nil }
                let value = Self.normalized(fields[col])
                return value.isEmpty ? nil : value
            })
        } else { numbers = [] }
    }

    func matchingAccounts(_ links: [UUID: String], allowed: Set<UUID>) -> Set<UUID> {
        guard !numbers.isEmpty else { return allowed }
        return allowed.filter { id in links[id].map(numbers.contains) ?? false }
    }
}

enum InvestmentHistoryParser {
    static func number(_ raw: String) -> Decimal? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        if text.hasPrefix("("), text.hasSuffix(")") { text = "-" + text.dropFirst().dropLast() }
        guard text.range(of: #"^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func kind(_ action: String) -> InvestmentTrade.Kind? {
        let text = action.uppercased()
        if text.hasPrefix("YOU BOUGHT") || text == "BUY" { return .buy }
        if text.hasPrefix("YOU SOLD") || text == "SELL" { return .sell }
        if text.hasPrefix("REINVESTMENT") || text == "REINVEST" { return .reinvest }
        if ["DIVIDEND RECEIVED", "LONG-TERM CAP GAIN", "SHORT-TERM CAP GAIN", "CAPITAL GAIN DISTRIBUTION"]
            .contains(where: text.hasPrefix) || text == "DIVIDEND" { return .dividend }
        if text.hasPrefix("STOCK SPLIT") { return .split }
        return nil
    }

    static func parse(_ file: URL, accountID: UUID) throws -> InvestmentHistoryImport {
        guard let activity = try ActivityFile(file) else {
            throw CSVError.invalid("Choose the original Activity & Orders CSV or tab-separated export with action and symbol columns.")
        }
        return try parse(activity, accountID: accountID, linkedNumber: nil)
    }

    static func parse(_ activity: ActivityFile, accountID: UUID, linkedNumber: String?) throws -> InvestmentHistoryImport {
        let labels = activity.labels
        if let linkedNumber, !activity.numbers.isEmpty, !activity.numbers.contains(linkedNumber) {
            throw CSVError.invalid("The export has no activity for this account. Check the account or import its positions first.")
        }
        func index(_ keys: [String]) -> Int? { keys.compactMap { labels.firstIndex(of: $0) }.first }
        let tradeDate = index(["trade date"])
        guard let date = index(["run date", "date"]) ?? tradeDate, let action = index(["action"]),
              let symbol = index(["symbol"]), let quantity = index(["quantity"]),
              let amount = index(["amount ($)", "amount"]) else {
            throw CSVError.invalid("Choose brokerage activity with a trade or run date, action, symbol, quantity and amount.")
        }
        let account = index(["account number"])
        let currency = index(["currency", "currency code"])
        let formats = ["MM/dd/yyyy", "yyyy-MM-dd", "MM/dd/yy"].map { format in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = MarketDay.calendar.timeZone
            f.dateFormat = format
            f.isLenient = false
            return f
        }
        var numbers = Set<String>()
        var trades: [InvestmentTrade] = []
        var skipped: [String] = []
        for (i, fields) in activity.rows.enumerated() {
            func field(_ column: Int?) -> String {
                guard let column, fields.indices.contains(column) else { return "" }
                return fields[column].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !fields.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { continue }
            if fields.count == 1, ["the data and information", "brokerage services", "date downloaded"]
                .contains(where: field(0).lowercased().hasPrefix) { continue }
            let row = i + 2
            if field(action).isEmpty && field(date).isEmpty { continue }
            if let linkedNumber, !field(account).isEmpty && field(account) != linkedNumber { continue }
            if !field(account).isEmpty { numbers.insert(field(account)) }
            guard numbers.count <= 1 else { throw CSVError.invalid("Export activity for one brokerage account at a time.") }
            let ticker = field(symbol).uppercased()
            guard let type = kind(ActivityFile.normalized(field(action))), !Holding.isCashSymbol(ticker),
                  MarketDataClient.ticker(ticker) != nil else {
                skipped.append("Row \(row) · \(ticker) \(field(action))")
                continue
            }
            let dateText = field(tradeDate).isEmpty ? field(date) : field(tradeDate)
            let format = dateText.contains("-") ? formats[1] :
                (dateText.split(separator: "/").last?.count == 2 ? formats[2] : formats[0])
            guard let day = format.date(from: dateText), MarketDay.calendar.component(.year, from: day) >= 1900,
                  ["", "USD"].contains(field(currency).uppercased()),
                  let units = type == .dividend ? Decimal.zero : number(field(quantity)),
                  let total = type == .split ? Decimal.zero : number(field(amount)),
                  type != .dividend || total > 0,
                  account == nil || !field(account).isEmpty else {
                throw CSVError.invalid("Check the account, date, shares and USD amount on activity row \(row).")
            }
            trades.append(try InvestmentTrade(accountID: accountID, symbol: ticker, day: day, kind: type,
                                               shares: type == .split ? units : abs(units), amount: abs(total)))
        }
        guard !trades.isEmpty else { throw CSVError.invalid("No supported trades for this account. Deposits and cash fund activity are excluded.") }
        return InvestmentHistoryImport(accountNumber: numbers.first, trades: trades, skipped: skipped)
    }
}
