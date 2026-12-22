import Foundation

/// Writes an Excel workbook without any outside library. Text cells are stored as text, so nothing in them can run.
enum ReportWorkbook {
    private struct Sheet { var name: String; var xml: String }

    static func data(_ document: ReportDocument) -> Data {
        var styles = Styles()
        var names: Set<String> = []
        var sheets = [Sheet(name: sheetName("Summary", &names), xml: summary(document, &styles))]
        for section in document.sections {
            for table in section.tables where table.id != "figures" {
                sheets.append(Sheet(name: sheetName(document.sections.count > 1 ? "\(section.title) \(table.title)" : table.title, &names), xml: sheet(table, &styles)))
            }
        }
        let head = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        var files: [(String, String)] = []
        files.append(("[Content_Types].xml", head + #"<Types xmlns="\#(package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>"#
            + sheets.indices.map { #"<Override PartName="/xl/worksheets/sheet\#($0 + 1).xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>"# }.joined() + "</Types>"))
        files.append(("_rels/.rels", head + #"<Relationships xmlns="\#(package)/relationships"><Relationship Id="rId1" Type="\#(office)/officeDocument" Target="xl/workbook.xml"/></Relationships>"#))
        files.append(("xl/workbook.xml", head + #"<workbook xmlns="\#(main)" xmlns:r="\#(office)"><sheets>"#
            + sheets.indices.map { #"<sheet name="\#(escape(sheets[$0].name))" sheetId="\#($0 + 1)" r:id="rId\#($0 + 1)"/>"# }.joined() + "</sheets></workbook>"))
        files.append(("xl/_rels/workbook.xml.rels", head + #"<Relationships xmlns="\#(package)/relationships">"#
            + sheets.indices.map { #"<Relationship Id="rId\#($0 + 1)" Type="\#(office)/worksheet" Target="worksheets/sheet\#($0 + 1).xml"/>"# }.joined()
            + #"<Relationship Id="rId\#(sheets.count + 1)" Type="\#(office)/styles" Target="styles.xml"/></Relationships>"#))
        files.append(("xl/styles.xml", head + styles.xml(main)))
        for (index, sheet) in sheets.enumerated() {
            files.append(("xl/worksheets/sheet\(index + 1).xml", head + #"<worksheet xmlns="\#(main)">"# + sheet.xml + "</worksheet>"))
        }
        return Zip.stored(files.map { ($0.0, Data($0.1.utf8)) })
    }

    static func escape(_ text: String) -> String {
        ReportText.clean(text).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Excel allows 31 UTF-16 units, no \ / ? * [ ] :, no apostrophe at either end, and no repeats.
    private static func sheetName(_ title: String, _ used: inout Set<String>) -> String {
        let base = ReportText.clean(title).components(separatedBy: CharacterSet(charactersIn: "\\/?*[]:'")).joined(separator: " ")
        func cut(_ text: String, _ limit: Int) -> String {
            var text = text
            while text.utf16.count > limit { text.removeLast() }
            return text.trimmingCharacters(in: .whitespaces)
        }
        var name = cut(base, 31), number = 2
        if name.isEmpty { name = "Sheet" }
        while !used.insert(name.lowercased()).inserted { name = cut(base, 27) + " \(number)"; number += 1 }
        return name
    }

    // MARK: Cells

    private struct Styles {
        private var formats: [String] = []
        private var entries: [String] = []

        /// Returns the position of a cell style, adding it the first time it is needed.
        mutating func index(format: String? = nil, bold: Bool = false, wraps: Bool = false, title: Bool = false) -> Int {
            var id = 0
            if let format {
                if !formats.contains(format) { formats.append(format) }
                id = 164 + formats.firstIndex(of: format)!
            }
            let entry = #"<xf numFmtId="\#(id)" fontId="\#(title ? 2 : bold ? 1 : 0)" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1""#
                + (wraps ? #" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>"# : "/>")
            if !entries.contains(entry) { entries.append(entry) }
            return entries.firstIndex(of: entry)! + 1
        }

        func xml(_ namespace: String) -> String {
            let plain = #"<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>"#
            func font(_ size: Int, bold: Bool) -> String { "<font>\(bold ? "<b/>" : "")<sz val=\"\(size)\"/><name val=\"Calibri\"/></font>" }
            return #"<styleSheet xmlns="\#(namespace)">"#
                + (formats.isEmpty ? "" : #"<numFmts count="\#(formats.count)">"# + formats.enumerated().map { #"<numFmt numFmtId="\#(164 + $0)" formatCode="\#(escape($1))"/>"# }.joined() + "</numFmts>")
                + #"<fonts count="3">"# + font(11, bold: false) + font(11, bold: true) + font(16, bold: true) + "</fonts>"
                + #"<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"#
                + #"<cellStyleXfs count="1">"# + plain + #"</cellStyleXfs><cellXfs count="\#(entries.count + 1)">"# + plain + entries.joined()
                + #"</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>"#
        }
    }

    private static func column(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : column(index / 26 - 1) + column(index % 26)
    }

    private static func text(_ value: String, _ reference: String, style: Int) -> String {
        var value = ReportText.clean(value)
        while value.utf16.count > 32_000 { value = String(value.prefix(value.count / 2)) + "…" }
        return #"<c r="\#(reference)" s="\#(style)" t="inlineStr"><is><t xml:space="preserve">\#(escape(value))</t></is></c>"#
    }

    private static func number(_ value: String, _ reference: String, style: Int) -> String { #"<c r="\#(reference)" s="\#(style)"><v>\#(value)</v></c>"# }

    /// Excel counts days from the end of 1899, and is only right from March 1900.
    static func serial(_ day: LedgerDay) -> Int? {
        guard day >= LedgerDay(year: 1900, month: 3, day: 1)! else { return nil }
        return LedgerDay(year: 1899, month: 12, day: 30)!.daysCount(through: day) - 1
    }

    private static func cell(_ value: ReportValue, _ reference: String, _ styles: inout Styles, bold: Bool = false) -> String {
        switch value {
        case .empty: return ""
        case .text(let string): return text(string, reference, style: styles.index(bold: bold))
        case .day(let day):
            guard let serial = serial(day) else { return text(day.isoString, reference, style: styles.index(bold: bold)) }
            return number("\(serial)", reference, style: styles.index(format: "yyyy-mm-dd", bold: bold))
        case .month(let month):
            guard let serial = serial(month.firstDay) else { return text(month.label(), reference, style: styles.index(bold: bold)) }
            return number("\(serial)", reference, style: styles.index(format: "mmm yyyy", bold: bold))
        case .number(let amount, let unit):
            let (shown, format): (Decimal, String) = switch unit {
            case .money("USD"): (amount, "\"$\"#,##0.00")
            case .money(let code): (amount, "#,##0.00 \"\(code.filter { $0.isLetter || $0.isNumber })\"")
            case .percent: (amount / 100, "0.00%")
            case .months: (amount, #"0.0" months""#)
            case .ratio: (amount, "0.00")
            case .count: (amount, "#,##0")
            }
            let digits = ReportText.digits(shown, scale: 8)
            // Excel keeps 15 digits. Anything longer stays exact as text.
            guard digits.filter(\.isNumber).drop(while: { $0 == "0" }).count <= 15 else { return text(value.display, reference, style: styles.index(bold: bold)) }
            return number(digits, reference, style: styles.index(format: format, bold: bold))
        }
    }

    // MARK: Sheets

    private static func widths(_ widths: [Int]) -> String {
        "<cols>" + widths.enumerated().map { #"<col min="\#($0 + 1)" max="\#($0 + 1)" width="\#(min(60, max(10, $1 + 3)))" customWidth="1"/>"# }.joined() + "</cols>"
    }

    private static func sheet(_ table: ReportTable, _ styles: inout Styles) -> String {
        let header = styles.index(bold: true)
        var rows = [table.columns.enumerated().map { text($1.title, "\(column($0))1", style: header) }.joined()]
        for row in table.rows { rows.append(row.enumerated().map { cell($1, "\(column($0))\(rows.count + 1)", &styles) }.joined()) }
        if !table.totals.isEmpty { rows.append(table.totalRow.enumerated().map { cell($1, "\(column($0))\(rows.count + 1)", &styles, bold: true) }.joined()) }
        if !table.remarks.isEmpty { rows.append("") }
        for remark in table.remarks { rows.append(text(remark, "A\(rows.count + 1)", style: 0)) }
        let sizes = table.columns.indices.map { index in ([table.columns[index].title.count] + table.rows.prefix(500).map { $0[index].display.count } + [table.totalRow[index].display.count]).max() ?? 10 }
        return #"<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>"# + widths(sizes) + data(rows)
    }

    private static func summary(_ document: ReportDocument, _ styles: inout Styles) -> String {
        let bold = styles.index(bold: true), title = styles.index(bold: true, title: true), wrap = styles.index(wraps: true)
        var rows = [text(document.title, "A1", style: title)]
        func pair(_ name: String, _ value: String) { rows.append(text(name, "A\(rows.count + 1)", style: bold) + text(value, "B\(rows.count + 1)", style: wrap)) }
        document.facts.forEach { pair($0.name, $0.value) }
        pair("Note", ReportDocument.disclaimer)
        for section in document.sections {
            rows.append("")
            pair(section.title, section.headline)
            section.facts.forEach { pair($0.name, $0.value) }
            section.warnings.forEach { pair("Warning", $0) }
            pair("How it was calculated", section.calculation)
            section.notes.forEach { pair("Note", $0) }
            for table in section.tables where table.id == "figures" {
                rows.append("")
                rows.append(table.columns.enumerated().map { text($1.title, "\(column($0))\(rows.count + 1)", style: bold) }.joined())
                for row in table.rows { rows.append(row.enumerated().map { cell($1, "\(column($0))\(rows.count + 1)", &styles) }.joined()) }
            }
        }
        return widths([34, 57, 12, 12, 12]) + data(rows)
    }

    private static func data(_ rows: [String]) -> String {
        "<sheetData>" + rows.enumerated().filter { !$1.isEmpty }.map { #"<row r="\#($0 + 1)">\#($1)</row>"# }.joined() + "</sheetData>"
    }
}

/// A plain, uncompressed ZIP, which is all a workbook needs.
enum Zip {
    private static let table: [UInt32] = (0..<256).map { value in (0..<8).reduce(UInt32(value)) { result, _ in result & 1 == 1 ? 0xEDB8_8320 ^ (result >> 1) : result >> 1 } }

    static func checksum(_ data: Data) -> UInt32 { ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } }

    static func stored(_ files: [(name: String, data: Data)]) -> Data {
        var body = Data(), directory = Data()
        func add(_ target: inout Data, _ values: UInt16...) { for value in values { withUnsafeBytes(of: value.littleEndian) { target.append(contentsOf: $0) } } }
        func add32(_ target: inout Data, _ values: UInt32...) { for value in values { withUnsafeBytes(of: value.littleEndian) { target.append(contentsOf: $0) } } }
        for file in files {
            let name = Data(file.name.utf8), offset = UInt32(body.count), size = UInt32(file.data.count), sum = checksum(file.data)
            // UTF-8 names, no compression, and the fixed date 1980-01-01.
            add32(&body, 0x0403_4B50); add(&body, 20, 0x0800, 0, 0, 0x21); add32(&body, sum, size, size); add(&body, UInt16(name.count), 0)
            body += name + file.data
            add32(&directory, 0x0201_4B50); add(&directory, 20, 20, 0x0800, 0, 0, 0x21); add32(&directory, sum, size, size)
            add(&directory, UInt16(name.count), 0, 0, 0, 0); add32(&directory, 0, offset)
            directory += name
        }
        let start = UInt32(body.count)
        body += directory
        add32(&body, 0x0605_4B50); add(&body, 0, 0, UInt16(files.count), UInt16(files.count)); add32(&body, UInt32(directory.count), start); add(&body, 0)
        return body
    }
}
