import Foundation

extension LedgerYearMonth {
    /// Months counted from year 0, so consecutive months are one apart.
    var index: Int { year * 12 + month - 1 }
    init(index: Int) { self = LedgerYearMonth(year: index / 12, month: index % 12 + 1)! }
}

/// The broad classes with a long record.
enum LongClass: String, Codable, CaseIterable, Sendable {
    case stocks, bonds, cash
    var label: String {
        switch self {
        case .stocks: "US stocks"
        case .bonds: "10-year Treasuries"
        case .cash: "Treasury bills"
        }
    }
}

/// Stock returns from a file the user chose. Shepherd ships none, because no suitable source allows it.
struct StockHistory: Codable, Equatable, Sendable {
    var name: String
    var importedAt: Date
    /// Total return for each month, as a fraction.
    var returns: [Int: Double]

    var first: LedgerYearMonth { LedgerYearMonth(index: returns.keys.min() ?? 0) }
    var last: LedgerYearMonth { LedgerYearMonth(index: returns.keys.max() ?? 0) }
    var averageYear: Double { MonthlyMath.yearlyReturn(MonthlyMath.mean(returns)) }
    /// What a steady yearly return would have to be to end in the same place. Swings make it lower than the average.
    var compoundYear: Double {
        guard !returns.isEmpty else { return 0 }
        return pow(returns.keys.sorted().reduce(1) { $0 * (1 + returns[$1]!) }, 12 / Double(returns.count)) - 1
    }
    var worstMonth: (month: LedgerYearMonth, value: Double)? { returns.min { $0.value < $1.value }.map { (LedgerYearMonth(index: $0.key), $0.value) } }
}

/// Returns worked out from the public figures that ship with Shepherd.
struct PublicMarketHistory: Sendable {
    static let bundled = PublicMarketHistory(table: BundledMarketData.table)

    private(set) var bonds: [Int: Double] = [:]
    private(set) var cash: [Int: Double] = [:]
    private(set) var inflation: [Int: Double] = [:]

    init(table: String) {
        var prices: [Int: Double] = [:], yields: [Int: Double] = [:], bills: [Int: Double] = [:]
        for line in table.split(separator: "\n") {
            let parts = line.split(separator: " "), date = parts.first?.split(separator: "-").compactMap { Int($0) } ?? []
            guard parts.count == 4, date.count == 2, let month = LedgerYearMonth(year: date[0], month: date[1])?.index else { continue }
            prices[month] = Double(parts[1]); yields[month] = Double(parts[2]); bills[month] = Double(parts[3])
        }
        // A month needs the month before it. A gap in the source stays a gap here.
        for (month, price) in prices { if let before = prices[month - 1] { inflation[month] = price / before - 1 } }
        for (month, yield) in yields { if let before = yields[month - 1] { bonds[month] = Self.bondReturn(from: before / 100, to: yield / 100) } }
        for month in bills.keys { if let before = bills[month - 1] { cash[month] = Self.billReturn(before / 100) } }
    }

    /// Buys a 10-year bond at par, earns one month of its coupon and sells it at the next month’s yield.
    static func bondReturn(from old: Double, to new: Double) -> Double {
        let halves = 2 * (10 - 1.0 / 12), discount = pow(1 + new / 2, -halves)
        let price = new == 0 ? 1 + old / 2 * halves : old / new * (1 - discount) + discount
        return old / 12 + price - 1
    }

    /// Bills are quoted as a discount from face value over a 360-day year.
    static func billReturn(_ discount: Double) -> Double { pow(1 / (1 - discount * 91 / 360), 365.0 / 91 / 12) - 1 }
}

/// Averages and spreads of monthly returns.
enum MonthlyMath {
    static func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
    /// In month order, so the last digits never change between runs.
    static func mean(_ series: [Int: Double]) -> Double { mean(series.keys.sorted().map { series[$0]! }) }
    static func deviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let average = mean(values)
        return (values.reduce(0) { $0 + ($1 - average) * ($1 - average) } / Double(values.count - 1)).squareRoot()
    }
    static func yearlyReturn(_ month: Double) -> Double { pow(1 + month, 12) - 1 }
    static func monthlyReturn(_ year: Double) -> Double { pow(1 + year, 1.0 / 12) - 1 }
    /// The spread of twelve independent months compounded into a year.
    static func yearlyVolatility(mean: Double, deviation: Double) -> Double {
        let square = (1 + mean) * (1 + mean)
        return max(0, pow(square + deviation * deviation, 12) - pow(square, 12)).squareRoot()
    }
    static func monthlyDeviation(yearlyReturn: Double, volatility: Double) -> Double {
        let month = 1 + monthlyReturn(yearlyReturn)
        return max(0, pow(volatility * volatility + pow(1 + yearlyReturn, 2), 1.0 / 12) - month * month).squareRoot()
    }

    /// Month-end to month-end returns from daily adjusted prices. A month whose last price is more than a week early is left out.
    static func returns(_ history: [Date: Double], before current: LedgerYearMonth) -> [Int: Double] {
        var last: [Int: (day: Int, price: Double)] = [:]
        for (date, price) in history where price.isFinite && price > 0 {
            let parts = MarketDay.calendar.dateComponents([.year, .month, .day], from: date)
            guard let year = parts.year, let number = parts.month, let day = parts.day, let month = LedgerYearMonth(year: year, month: number), month < current else { continue }
            if (last[month.index]?.day ?? 0) < day { last[month.index] = (day, price) }
        }
        let ends = last.filter { month, value in LedgerYearMonth(index: month).dayCount - value.day < 7 }.mapValues(\.price)
        var output: [Int: Double] = [:]
        for (month, price) in ends { if let before = ends[month - 1] { output[month] = price / before - 1 } }
        return output
    }
}

struct HistoryFileError: LocalizedError, Equatable {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Reads long-run monthly stock returns. Anything unclear is refused instead of repaired.
enum StockHistoryFile {
    static let minimumMonths = 240

    static func parse(_ data: Data, name: String, now: Date = Date()) throws -> StockHistory {
        guard data.count <= 5_000_000, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw HistoryFileError("This file is too large or isn’t plain text.") }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{FEFF} \t")).lowercased() } }
        var pairs: [(Int, Double)]
        if let header = lines.firstIndex(where: { $0.contains("mkt-rf") && $0.contains("rf") }) {
            // The Fama/French monthly layout: the market’s return above bills, plus the bill return, in percent.
            let market = lines[header].firstIndex(of: "mkt-rf")!, bills = lines[header].firstIndex(of: "rf")!
            let rows = lines[(header + 1)...].prefix { $0[0].range(of: #"^\d{6}$"#, options: .regularExpression) != nil }
            pairs = try rows.map { row in
                guard let month = month(row[0]), row.count > max(market, bills), let above = Double(row[market]), let bill = Double(row[bills]), above > -99, bill > -99 else { throw HistoryFileError("The row for \(row[0]) has a missing or unreadable value.") }
                return (month, (above + bill) / 100)
            }
        } else if let header = lines.first, header.count >= 2, header[0] == "month", ["return_percent", "total_return_index"].contains(header[1]) {
            let rows = try lines.dropFirst().map { row -> (Int, Double) in
                guard row.count >= 2, let month = month(row[0]), let value = Double(row[1]), value.isFinite else { throw HistoryFileError("The row “\(row.joined(separator: ",").prefix(40))” can’t be read. Use a month such as 1995-04 and one number.") }
                return (month, value)
            }
            if header[1] == "return_percent" {
                guard rows.contains(where: { abs($0.1) >= 1 }) else { throw HistoryFileError("These returns look like fractions. Write 1.5 for 1.5%.") }
                pairs = rows.map { ($0.0, $0.1 / 100) }
            } else {
                guard rows.allSatisfy({ $0.1 > 0 }) else { throw HistoryFileError("Every index value must be above zero.") }
                guard zip(rows, rows.dropFirst()).allSatisfy({ $1.0 == $0.0 + 1 }) else { throw HistoryFileError("The months must be in order with none missing or repeated.") }
                pairs = zip(rows, rows.dropFirst()).map { ($1.0, $1.1 / $0.1 - 1) }
            }
        } else {
            throw HistoryFileError("Shepherd can’t read this layout. Use the Fama/French monthly factors CSV, or a CSV with the columns month,return_percent or month,total_return_index.")
        }
        guard zip(pairs, pairs.dropFirst()).allSatisfy({ $1.0 == $0.0 + 1 }) else { throw HistoryFileError("The months must be in order with none missing or repeated.") }
        // The month being imported may not be finished.
        pairs = pairs.filter { $0.0 < LedgerDay(from: now, in: LedgerCalendar.gmt).yearMonth.index }
        guard pairs.count >= minimumMonths else { throw HistoryFileError("This file has \(pairs.count) usable months. At least \(minimumMonths) (20 years) are needed.") }
        guard pairs.allSatisfy({ $0.1.isFinite && $0.1 > -0.6 && $0.1 < 0.6 }) else { throw HistoryFileError("A month changes by more than 60%, which no broad stock index has done. Check that this is a total return for the whole market.") }
        return StockHistory(name: name, importedAt: now, returns: Dictionary(uniqueKeysWithValues: pairs))
    }

    /// 199504, 1995-04 or 1995-04-30.
    private static func month(_ text: String) -> Int? {
        guard text.range(of: #"^\d{4}-?\d{2}(-\d{2})?$"#, options: .regularExpression) != nil else { return nil }
        let digits = text.filter(\.isNumber)
        guard let year = Int(digits.prefix(4)), let month = Int(digits.dropFirst(4).prefix(2)) else { return nil }
        return LedgerYearMonth(year: year, month: month)?.index
    }
}
