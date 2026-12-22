import Foundation

/// One typed cell. Exports keep numbers and dates as numbers and dates.
enum ReportValue: Codable, Equatable, Sendable {
    case text(String)
    case day(LedgerDay)
    case month(LedgerYearMonth)
    case number(Decimal, ToolFigure.Unit)
    /// Nothing is recorded. This is never the same as zero.
    case empty

    static func money(_ value: Decimal, _ code: String) -> ReportValue { .number(FinancialRounding.normalizedZero(value), .money(code)) }

    var display: String {
        switch self {
        case .text(let text): text
        case .day(let day): day.isoString
        case .month(let month): month.label()
        case .number(let value, let unit): ToolFigure(label: "", value: value, unit: unit, basis: .calculated).display
        case .empty: "–"
        }
    }

    var number: Decimal? { if case .number(let value, _) = self { value } else { nil } }
}

struct ReportColumn: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, day, month, number }
    /// What a value stands for, so a chart mark can find the transactions behind it.
    enum Role: String, Codable, Sendable { case category, merchant, month, day }

    var key: String
    var title: String
    var kind: Kind
    var role: Role?
    /// The days a column covers, such as the earlier side of a comparison.
    var span: LedgerDaySpan?

    init(_ key: String, _ title: String, _ kind: Kind = .text, role: Role? = nil, span: LedgerDaySpan? = nil) {
        self.key = key; self.title = title; self.kind = kind; self.role = role; self.span = span
    }

    fileprivate func accepts(_ value: ReportValue) -> Bool {
        switch (kind, value) {
        case (_, .empty), (.text, .text), (.day, .day), (.month, .month), (.number, .number): true
        default: false
        }
    }
}

struct ReportTable: Codable, Equatable, Sendable, Identifiable {
    static let transactions = "transactions"

    var id: String
    var title: String
    var columns: [ReportColumn]
    var rows: [[ReportValue]]
    /// Worked out from every row before any were left out.
    var totals: [String: ReportValue] = [:]
    var note: String?
    /// Rows left out because the table reached its limit.
    var omitted = 0

    /// Saved data is checked again when it is opened, so a damaged table is refused instead of drawn.
    var isWellFormed: Bool {
        let keys = columns.map(\.key)
        return !columns.isEmpty && Set(keys).count == keys.count && omitted >= 0
            && rows.allSatisfy { row in row.count == columns.count && zip(columns, row).allSatisfy { $0.accepts($1) } }
            && totals.allSatisfy { key, value in columns.contains { $0.key == key && $0.kind == .number && $0.accepts(value) } }
    }

    func index(_ key: String) -> Int? { columns.firstIndex { $0.key == key } }

    /// The single unit of a number column. Nil when its rows use several.
    func unit(of key: String) -> ToolFigure.Unit? {
        guard let index = index(key) else { return nil }
        var found: ToolFigure.Unit?
        for row in rows {
            guard case .number(_, let unit) = row[index] else { continue }
            if let found, found != unit { return nil }
            found = unit
        }
        return found
    }
}

// MARK: - Charts

/// Which fields of which table to draw. It holds no figures, so it can only show what the table already has.
struct ChartSpec: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case line, bar, stacked, category
        var id: Self { self }
        var label: String {
            switch self {
            case .line: "Line"
            case .bar: "Bars"
            case .stacked: "Stacked bars"
            case .category: "Ranked bars"
            }
        }
    }

    var kind: Kind
    var table: String
    var x: String
    var y: [String]
    /// Splits one value column into several series, such as a month’s spending by category.
    var series: String?
}

enum ChartError: LocalizedError, Equatable {
    case unknownTable, unknownField(String), wrongType(String), mixedUnits, noData, needsDates, needsNames, negative, repeated(String), badSeries, tooManyPoints

    var errorDescription: String? {
        switch self {
        case .unknownTable: "That chart uses a table this report doesn’t have."
        case .unknownField(let name): "This table has no field called “\(name)”."
        case .wrongType(let name): "“\(name)” can’t be used there, because it holds the wrong kind of value."
        case .mixedUnits: "These values use different units, so they can’t share one chart."
        case .noData: "There isn’t enough data for a chart."
        case .needsDates: "A line needs dates or months."
        case .needsNames: "Ranked bars need names, not dates."
        case .negative: "Some values are below zero, so this chart would be misleading."
        case .repeated(let name): "“\(name)” appears more than once, so its bars would overlap."
        case .badSeries: "Stacked bars need a separate field for the parts."
        case .tooManyPoints: "There are too many values to chart clearly. Use the table."
        }
    }
}

/// A chart that passed its checks. Every point is a cell of the table, or a sum of cells for “Other”.
struct ChartData: Equatable, Sendable {
    struct Point: Equatable, Sendable, Identifiable {
        var id: String { "\(series)|\(x)" }
        var x: String
        var series: String
        var value: Decimal
        var display: String
        /// The first day of a dated point, for lines.
        var day: LedgerDay?
        /// Lines break where a month has nothing recorded, instead of being drawn across the gap.
        var segment = 0
    }

    static let maxPoints = 400
    static let maxBars = 20
    static let maxSeries = 6

    var kind: ChartSpec.Kind
    var title: String
    var unit: ToolFigure.Unit
    var points: [Point]
    var labels: [String]
    /// Every position along the axis, including months left blank.
    var axis: [String]
    var isDated: Bool
    var series: [String]
    /// Rows with nothing recorded. They are left out and never drawn as zero.
    var gaps: [String]
    /// Smaller values that are only in the table.
    var hidden = 0

    var summary: String {
        var parts = ["\(kind.label) chart. \(title). \(labels.count) \(labels.count == 1 ? "value" : "values")."]
        if let top = points.max(by: { $0.value < $1.value }) { parts.append("Highest: \(series.count > 1 ? "\(top.series), " : "")\(top.x), \(top.display).") }
        if let low = points.min(by: { $0.value < $1.value }), points.count > 1 { parts.append("Lowest: \(series.count > 1 ? "\(low.series), " : "")\(low.x), \(low.display).") }
        return parts.joined(separator: " ")
    }

    var footnotes: [String] {
        var notes: [String] = []
        if !gaps.isEmpty { notes.append("Nothing recorded for \(ToolFormat.list(gaps)), so it isn’t drawn.") }
        if hidden > 0 { notes.append("\(hidden) smaller \(hidden == 1 ? "value is" : "values are") only in the table.") }
        return notes
    }

    init(_ spec: ChartSpec, tables: [ReportTable]) throws(ChartError) {
        guard let table = tables.first(where: { $0.id == spec.table }), table.isWellFormed else { throw .unknownTable }
        guard let x = table.index(spec.x) else { throw .unknownField(spec.x) }
        guard !spec.y.isEmpty, Set(spec.y).count == spec.y.count else { throw .noData }
        let isDated = table.columns[x].kind == .day || table.columns[x].kind == .month
        guard table.columns[x].kind != .number else { throw .wrongType(table.columns[x].title) }
        if spec.kind == .line, !isDated { throw .needsDates }
        if spec.kind == .category, isDated { throw .needsNames }
        var values: [Int] = [], unit: ToolFigure.Unit?
        for key in spec.y {
            guard let index = table.index(key) else { throw .unknownField(key) }
            guard table.columns[index].kind == .number else { throw .wrongType(table.columns[index].title) }
            values.append(index)
            guard table.rows.contains(where: { $0[index].number != nil }) else { continue }
            guard let found = table.unit(of: key), unit == nil || unit == found else { throw .mixedUnits }
            unit = found
        }
        guard let unit else { throw .noData }
        var split: Int?
        if let key = spec.series {
            guard let index = table.index(key) else { throw .unknownField(key) }
            guard table.columns[index].kind == .text, index != x, values.count == 1 else { throw .badSeries }
            split = index
        }
        if spec.kind == .stacked, split == nil { throw .badSeries }
        if spec.kind == .category, split != nil || values.count != 1 { throw .badSeries }

        var points: [Point] = [], labels: [String] = [], gaps: [String] = [], seen: Set<String> = [], segment = 0
        // Dates always read in order, whatever order the table is in.
        func date(_ row: [ReportValue]) -> LedgerDay? {
            switch row[x] {
            case .day(let day): day
            case .month(let month): month.firstDay
            default: nil
            }
        }
        let rows = isDated ? table.rows.enumerated().sorted { (date($0.element) ?? .distantPast, $0.offset) < (date($1.element) ?? .distantPast, $1.offset) }.map(\.element) : table.rows
        var previous: LedgerDay?
        for row in rows {
            guard row[x] != .empty else { continue }
            let label = row[x].display, day = date(row)
            if case .month = row[x], let earlier = previous, let day, earlier != day, earlier.yearMonth.addingMonths(1) < day.yearMonth { segment += 1 }
            var isGap = true
            for column in values {
                guard let value = row[column].number else { continue }
                isGap = false
                let name = split.map { row[$0].display } ?? table.columns[column].title
                guard seen.insert("\(name)\u{1F}\(label)").inserted else { throw .repeated(label) }
                points.append(Point(x: label, series: name, value: value, display: row[column].display, day: day, segment: segment))
            }
            if isGap { gaps.append(label); segment += 1 } else if !labels.contains(label) { labels.append(label) }
            if let day { previous = day }
        }
        guard points.count <= Self.maxPoints else { throw .tooManyPoints }
        // Stacked parts can’t go below zero. Separate bars can: they start at zero and point the other way.
        if spec.kind == .stacked, points.contains(where: { $0.value < 0 }) { throw .negative }
        guard labels.count > 1 || spec.kind == .stacked && points.count > 1, points.contains(where: { $0.value != 0 }) else { throw .noData }

        kind = spec.kind; title = table.title; self.unit = unit; self.gaps = gaps
        var names: [String] = []
        for point in points where !names.contains(point.series) { names.append(point.series) }
        if spec.kind == .stacked, names.count > Self.maxSeries {
            // The largest parts keep their own color. The rest are added together, and the table lists each one.
            let sums = Dictionary(grouping: points, by: \.series).mapValues { $0.reduce(Decimal.zero) { $0 + $1.value } }
            let kept = Set(names.sorted { (sums[$1]!, $0) < (sums[$0]!, $1) }.prefix(Self.maxSeries - 1))
            let other = "\(names.count - kept.count) others"
            var folded: [String: Point] = [:]
            for point in points where !kept.contains(point.series) {
                var sum = folded[point.x] ?? Point(x: point.x, series: other, value: 0, display: "", day: point.day, segment: point.segment)
                sum.value += point.value
                sum.display = ReportValue.number(sum.value, unit).display
                folded[point.x] = sum
            }
            points = points.filter { kept.contains($0.series) } + labels.compactMap { folded[$0] }
            names = names.filter(kept.contains) + [other]
        } else if names.count > Self.maxSeries { throw .tooManyPoints }
        if spec.kind == .category {
            points.sort { ($1.value, $0.x) < ($0.value, $1.x) }
            labels = points.map(\.x)
        }
        if spec.kind != .line, !isDated, labels.count > Self.maxBars {
            hidden = labels.count - Self.maxBars
            labels = Array(labels.prefix(Self.maxBars))
            let shown = Set(labels)
            points.removeAll { !shown.contains($0.x) }
        }
        self.points = points; self.labels = labels; series = names
        self.isDated = isDated
        var positions: [String] = []
        if isDated { for row in rows where row[x] != .empty && !positions.contains(row[x].display) { positions.append(row[x].display) } }
        axis = isDated ? positions : labels
    }
}

private extension LedgerDay {
    static let distantPast = LedgerDay(year: 1, month: 1, day: 1)!
}

/// Reads “as a line chart” out of a question. The words choose a view and never change what is read.
enum ChartPhrase {
    private static let noun = #"(?:charts?|graphs?|plots?)"#
    private static let style = #"(?:(line|trend|bar|column|stacked|pie|ranked)(?: bar| column)? )?"#

    static func parse(_ question: String) -> (question: String, kind: ChartSpec.Kind?)? {
        let patterns = [
            #"(?i)[, ]*\b(?:as|in|on|with|using) (?:an? |the )?"# + style + noun + #"\b"#,
            #"(?i)\b(?:an? |the )?"# + style + noun + #"\b(?: of| for| showing)?"#
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)),
                  let range = Range(match.range, in: question) else { continue }
            let word = Range(match.range(at: 1), in: question).map { question[$0].lowercased() }
            let kind: ChartSpec.Kind? = switch word {
            case "line", "trend": .line
            case "bar", "column": .bar
            case "stacked": .stacked
            case "pie", "ranked": .category
            default: nil
            }
            var rest = question.replacingCharacters(in: range, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // “Chart my spending” leaves no verb behind.
            if range.lowerBound == question.startIndex { rest = "Show " + rest }
            return (rest.replacingOccurrences(of: #" +([?.!,])"#, with: "$1", options: .regularExpression), kind)
        }
        return nil
    }
}
