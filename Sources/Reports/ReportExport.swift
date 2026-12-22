import Foundation

enum ReportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf, xlsx, csv, markdown
    var id: Self { self }
    var label: String {
        switch self {
        case .pdf: "PDF"
        case .xlsx: "Excel workbook"
        case .csv: "CSV"
        case .markdown: "Markdown"
        }
    }
    var fileExtension: String { self == .markdown ? "md" : rawValue }
}

struct ReportExportOptions: Equatable, Sendable {
    var includesTransactions = true
    /// The words typed in the chat. Left out unless chosen.
    var includesQuestion = false
}

/// The one description of a report that every format writes, so no format can say something different.
struct ReportDocument: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        var title: String
        var headline: String
        var facts: [Fact]
        var warnings: [String]
        var calculation: String
        var notes: [String]
        var chart: ChartData?
        var tables: [ReportTable]
    }
    struct Fact: Equatable, Sendable { var name, value: String }

    var title: String
    var facts: [Fact]
    var sections: [Section]
    static let disclaimer = "Shows only what was recorded in Shepherd on that date. It is not financial advice."

    init(_ report: FinancialReport, options: ReportExportOptions = ReportExportOptions()) {
        title = report.title
        facts = [Fact(name: "Figures as of", value: report.asOf), Fact(name: "Report created", value: ReportSection.stamp(report.createdAt))]
        if options.includesQuestion, let question = report.question { facts.append(Fact(name: "Question", value: question)) }
        sections = report.sections.map { section in
            Section(title: section.title, headline: section.headline, facts: section.facts.map { Fact(name: $0.0, value: $0.1) }, warnings: section.warnings,
                    calculation: section.calculation, notes: section.notes, chart: section.chart.flatMap { try? ChartData($0, tables: section.tables) },
                    tables: section.tables.filter { options.includesTransactions || $0.id != ReportTable.transactions })
        }
        if !options.includesTransactions, report.sections.contains(where: { $0.transactions != nil }) { facts.append(Fact(name: "Left out", value: "Source transactions")) }
    }
}

extension ReportTable {
    var remarks: [String] {
        [note, omitted > 0 ? "\(omitted) more rows aren’t listed. The totals include them." : nil].compactMap { $0 }
    }
}

enum ReportText {
    /// Removes characters that can hide or reorder text, or that a file format can't hold.
    static func clean(_ text: String, keepsLines: Bool = false) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x0A where keepsLines: scalar
            case 0x09, 0x0A, 0x0D, 0x85, 0x2028, 0x2029: " "
            case 0..<0x20, 0x7F..<0xA0, 0x202A...0x202E, 0x2066...0x2069, 0xFFFE, 0xFFFF: "\u{FFFD}"
            default: scalar
            }
        }))
    }

    /// Plain digits with a period, whatever this Mac's region uses.
    static func digits(_ value: Decimal, scale: Int = 6) -> String {
        NSDecimalNumber(decimal: FinancialRounding.normalizedZero(FinancialRounding.round(value, scale: scale, mode: .plain))).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    static func unit(_ unit: ToolFigure.Unit) -> String {
        switch unit {
        case .money(let code): code
        case .percent: "percent"
        case .months: "months"
        case .ratio: "ratio"
        case .count(let noun): noun + "s"
        }
    }

    static func fileName(_ title: String, _ format: ReportFormat) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let name = clean(title).components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "\(name.isEmpty ? "Shepherd report" : String(name.prefix(100))).\(format.fileExtension)"
    }
}

// MARK: - CSV

enum ReportCSV {
    /// Spreadsheets run text that starts like a formula. An apostrophe keeps it as text.
    static func text(_ value: String) -> String {
        var value = ReportText.clean(value)
        if let first = value.unicodeScalars.first(where: { !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint }), "=+-@＝＋－＠".unicodeScalars.contains(first) { value = "'" + value }
        return value.contains(where: { ",\"\n\r;".contains($0) }) || value != value.trimmingCharacters(in: .whitespaces)
            ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    private static func cell(_ value: ReportValue) -> String {
        switch value {
        case .text(let text): self.text(text)
        case .day(let day): day.isoString
        case .month(let month): month.description
        case .number(let number, _): ReportText.digits(number)
        case .empty: ""
        }
    }

    static func string(_ document: ReportDocument) -> String {
        var lines: [[String]] = [[text(document.title)]]
        lines += document.facts.map { [text($0.name), text($0.value)] } + [["Note", text(ReportDocument.disclaimer)]]
        for section in document.sections {
            lines += [[], [text(section.title)], ["Result", text(section.headline)]]
            lines += section.facts.map { [text($0.name), text($0.value)] }
            lines += section.warnings.map { ["Warning", text($0)] } + [["How it was calculated", text(section.calculation)]] + section.notes.map { ["Note", text($0)] }
            for table in section.tables {
                // A column of one unit names it in its heading. Otherwise the unit sits beside each value.
                let units = table.columns.map { $0.kind == .number ? table.unit(of: $0.key) : nil }
                let mixed = table.columns.indices.map { table.columns[$0].kind == .number && units[$0] == nil }
                lines += [[], [text(table.title)]]
                lines.append(table.columns.indices.flatMap { index -> [String] in
                    let name = table.columns[index].title
                    if mixed[index] { return [text(name), "Unit"] }
                    if case .money(let code)? = units[index] { return [text("\(name) (\(code))")] }
                    return [text(name)]
                })
                func line(_ row: [ReportValue]) -> [String] {
                    row.indices.flatMap { index -> [String] in
                        guard mixed[index] else { return [cell(row[index])] }
                        if case .number(_, let unit) = row[index] { return [cell(row[index]), text(ReportText.unit(unit))] }
                        return ["", ""]
                    }
                }
                lines += table.rows.map(line)
                if !table.totals.isEmpty { lines.append(line(table.totalRow)) }
                lines += table.remarks.map { ["Note", text($0)] }
            }
        }
        return lines.map { $0.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// The byte order mark is what makes Excel read accents and symbols correctly.
    static func data(_ document: ReportDocument) -> Data { Data("\u{FEFF}".utf8) + Data(string(document).utf8) }
}

extension ReportTable {
    var totalRow: [ReportValue] {
        columns.indices.map { totals[columns[$0].key] ?? ($0 == 0 ? .text("Total") : .empty) }
    }
}

// MARK: - Markdown

enum ReportMarkdown {
    /// Shows a name exactly as recorded, never as a link, heading, table cell or HTML.
    static func escape(_ text: String) -> String {
        var output = ""
        for character in ReportText.clean(text) {
            if "\\`*_{}[]<>()#+-!|~$&".contains(character) { output += "\\" }
            output.append(character)
        }
        return output.replacingOccurrences(of: "://", with: "\\://").replacingOccurrences(of: "www.", with: "www\\.", options: .caseInsensitive)
            .replacingOccurrences(of: "@", with: "\\@")
            .replacingOccurrences(of: #"^(\s*\d+)([.)])"#, with: "$1\\\\$2", options: .regularExpression)
    }

    /// Dates and amounts written by the app can't contain markup worth escaping.
    private static func cell(_ value: ReportValue) -> String {
        switch value {
        case .text(let text): escape(text)
        case .number: value.display.replacingOccurrences(of: "$", with: "\\$")
        case .empty: ""
        default: value.display
        }
    }

    static func string(_ document: ReportDocument) -> String {
        var blocks = ["# " + escape(document.title), document.facts.map { "- **\($0.name)** \(escape($0.value))" }.joined(separator: "\n"), "*\(ReportDocument.disclaimer)*"]
        for section in document.sections {
            blocks += ["## " + escape(section.title), escape(section.headline)]
            blocks.append(section.facts.map { "- **\($0.name)** \(escape($0.value))" }.joined(separator: "\n"))
            blocks += section.warnings.map { "> **Warning** \(escape($0))" }
            blocks.append("**How it was calculated** " + escape(section.calculation))
            if !section.notes.isEmpty { blocks.append(section.notes.map { "- " + escape($0) }.joined(separator: "\n")) }
            for table in section.tables {
                func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
                var lines = [line(table.columns.map { escape($0.title) }), line(table.columns.map { $0.kind == .number ? "---:" : "---" })]
                lines += table.rows.map { line($0.map(cell)) }
                if !table.totals.isEmpty { lines.append(line(table.totalRow.map { let text = cell($0); return text.isEmpty ? "" : "**\(text)**" })) }
                blocks += ["### " + escape(table.title), lines.joined(separator: "\n")] + table.remarks.map(escape)
            }
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}
