import AppKit
import SwiftUI

/// Lays a report out on US Letter pages. Rows never split across pages, and each page of a table repeats its headings.
@MainActor
struct ReportPDF {
    static let page = CGSize(width: 612, height: 792)
    private static let margin: CGFloat = 48
    private static let footer: CGFloat = 40
    private var width: CGFloat { Self.page.width - Self.margin * 2 }
    private var bottom: CGFloat { Self.page.height - Self.margin - Self.footer / 2 }

    private enum Item {
        case text(NSAttributedString, CGRect)
        case fill(NSColor, CGRect)
        case chart(ChartData, CGRect)
    }

    private var pages: [[Item]] = [[]]
    private var y: CGFloat = 48

    static func data(_ document: ReportDocument) -> Data? {
        var layout = ReportPDF()
        layout.compose(document)
        return layout.draw(title: document.title)
    }

    // MARK: Text

    private static let ink = NSColor(srgbRed: 0.09, green: 0.11, blue: 0.19, alpha: 1)
    private static let gray = NSColor(srgbRed: 0.38, green: 0.41, blue: 0.48, alpha: 1)
    private static let alert = NSColor(srgbRed: 0.62, green: 0.2, blue: 0.05, alpha: 1)

    private func styled(_ text: String, size: CGFloat = 10, bold: Bool = false, color: NSColor = ReportPDF.ink, right: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = right ? .right : .left
        paragraph.lineBreakMode = .byWordWrapping
        let font = right ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular) : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        return NSAttributedString(string: ReportText.clean(text), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    private func height(_ text: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    private mutating func newPage() { pages.append([]); y = Self.margin }
    private mutating func reserve(_ height: CGFloat) { if y + height > bottom, y > Self.margin { newPage() } }

    /// Text longer than a page continues on the next one, a paragraph piece at a time.
    private mutating func write(_ text: String, size: CGFloat = 10, bold: Bool = false, color: NSColor = ReportPDF.ink, after: CGFloat = 6, keep: CGFloat = 0) {
        var rest = Substring(text)
        repeat {
            var piece = rest
            while height(styled(String(piece), size: size, bold: bold), width) > bottom - Self.margin { piece = piece.prefix(piece.count / 2) }
            let line = styled(String(piece), size: size, bold: bold, color: color), tall = height(line, width)
            reserve(tall + keep)
            pages[pages.count - 1].append(.text(line, CGRect(x: Self.margin, y: y, width: width, height: tall)))
            y += tall
            rest = rest.dropFirst(piece.count)
        } while !rest.isEmpty
        y += after
    }

    // MARK: Layout

    private mutating func compose(_ document: ReportDocument) {
        write(document.title, size: 20, bold: true, after: 8)
        for fact in document.facts { write("\(fact.name): \(fact.value)", size: 9, color: Self.gray, after: 2) }
        write(ReportDocument.disclaimer, size: 9, color: Self.gray, after: 18)
        for section in document.sections {
            write(section.title, size: 15, bold: true, after: 4, keep: 60)
            write(section.headline, size: 11, after: 8)
            for warning in section.warnings { write("Warning: " + warning, bold: true, color: Self.alert, after: 5) }
            for fact in section.facts { write("\(fact.name): \(fact.value)", size: 9, color: Self.gray, after: 2) }
            y += 8
            if let chart = section.chart {
                let tall = Self.chartHeight(chart, width: width)
                // A chart taller than a page is made to fit one.
                let shown = min(tall, bottom - Self.margin)
                reserve(shown)
                pages[pages.count - 1].append(.chart(chart, CGRect(x: Self.margin, y: y, width: width, height: shown)))
                y += shown + 14
            }
            for table in section.tables { compose(table) }
            write("How it was calculated", bold: true, after: 2, keep: 30)
            write(section.calculation, size: 9, after: 6)
            for note in section.notes { write("• " + note, size: 9, after: 3) }
            y += 16
        }
    }

    private mutating func compose(_ table: ReportTable) {
        let size: CGFloat = 8.5, gap: CGFloat = 10
        // Numbers and dates keep their full width. Text shares what is left and wraps.
        func natural(_ index: Int) -> CGFloat {
            let isNumber = table.columns[index].kind == .number
            let widest = ([table.columns[index].title, table.totalRow[index].display] + table.rows.map { $0[index].display }).max { $0.count < $1.count } ?? ""
            return max(styled(widest, size: size, bold: true, right: isNumber).size().width, 24) + 4
        }
        var widths = table.columns.indices.map(natural)
        let space = width - gap * CGFloat(widths.count - 1)
        let texts = widths.indices.filter { table.columns[$0].kind == .text }
        let fixed = widths.indices.filter { !texts.contains($0) }.reduce(CGFloat.zero) { $0 + min(widths[$1], 110) }
        for index in widths.indices where !texts.contains(index) { widths[index] = min(widths[index], 110) }
        let wanted = texts.reduce(CGFloat.zero) { $0 + widths[$1] }
        if wanted > space - fixed, wanted > 0 {
            // Short columns keep their width, and long ones share the rest.
            var left = space - fixed, waiting = texts.sorted { widths[$0] < widths[$1] }
            while let index = waiting.first {
                widths[index] = max(20, min(widths[index], left / CGFloat(waiting.count)))
                left -= widths[index]
                waiting.removeFirst()
            }
        }
        if widths.reduce(0, +) > space { let scale = space / widths.reduce(0, +); widths = widths.map { $0 * scale } }

        func row(_ cells: [String], bold: Bool = false, color: NSColor = ReportPDF.ink) -> ([NSAttributedString], CGFloat) {
            // One very long name can't take over the page. The other formats keep all of it.
            let texts = cells.enumerated().map { styled($1.count > 200 ? $1.prefix(199) + "…" : $1, size: size, bold: bold, color: color, right: table.columns[$0].kind == .number) }
            return (texts, (zip(texts, widths).map { height($0, $1) }.max() ?? 0) + 5)
        }
        func place(_ row: ([NSAttributedString], CGFloat)) {
            var x = Self.margin
            for (text, width) in zip(row.0, widths) {
                pages[pages.count - 1].append(.text(text, CGRect(x: x, y: y + 2, width: width, height: row.1)))
                x += width + gap
            }
            y += row.1
        }
        func rule(_ color: NSColor) { pages[pages.count - 1].append(.fill(color, CGRect(x: Self.margin, y: y, width: width, height: 0.5))) }

        let header = row(table.columns.map(\.title), bold: true, color: Self.gray)
        let rows = table.rows.map { row($0.map(\.display)) }
        write(table.title, size: 11, bold: true, after: 4, keep: header.1 + (rows.first?.1 ?? 0) + 6)
        place(header); rule(Self.gray)
        for item in rows {
            if y + item.1 > bottom {
                newPage()
                write(table.title + ", continued", size: 9, color: Self.gray, after: 3)
                place(header); rule(Self.gray)
            }
            place(item)
            rule(NSColor(white: 0.88, alpha: 1))
        }
        if !table.totals.isEmpty {
            let total = row(table.totalRow.map { $0 == .empty ? "" : $0.display }, bold: true)
            reserve(total.1)
            place(total)
        }
        y += 5
        for remark in table.remarks { write(remark, size: 8.5, color: Self.gray, after: 3) }
        y += 12
    }

    // MARK: Drawing

    private static func printed(_ chart: ChartData, width: CGFloat) -> some View {
        ReportChartView(data: chart).frame(width: width).environment(\.colorScheme, .light)
    }

    private static func chartHeight(_ chart: ChartData, width: CGFloat) -> CGFloat {
        var height: CGFloat = 0
        ImageRenderer(content: printed(chart, width: width)).render { size, _ in height = size.height }
        return ceil(height)
    }

    private func draw(title: String) -> Data? {
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: Self.page)
        let info = [kCGPDFContextTitle: ReportText.clean(title), kCGPDFContextCreator: "Shepherd Finance"] as CFDictionary
        guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: &box, info) else { return nil }
        for (index, items) in pages.enumerated() {
            context.beginPDFPage(nil)
            let previous = NSGraphicsContext.current
            context.saveGState()
            context.translateBy(x: 0, y: Self.page.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let footer = styled("Page \(index + 1) of \(pages.count)", size: 8, color: Self.gray, right: true)
            let name = styled(title.count > 90 ? title.prefix(89) + "…" : title, size: 8, color: Self.gray)
            for item in items + [.text(name, CGRect(x: Self.margin, y: Self.page.height - 36, width: width - 80, height: 12)),
                                 .text(footer, CGRect(x: Self.page.width - Self.margin - 80, y: Self.page.height - 36, width: 80, height: 12))] {
                switch item {
                case .text(let text, let frame): text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
                case .fill(let color, let frame): color.setFill(); frame.fill()
                case .chart: break
                }
            }
            NSGraphicsContext.current = previous
            context.restoreGState()
            // Charts are drawn as shapes, not a picture, so they stay sharp.
            for case .chart(let chart, let frame) in items {
                NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                    ImageRenderer(content: Self.printed(chart, width: frame.width)).render { size, paint in
                        context.saveGState()
                        let scale = min(1, frame.height / max(size.height, 1))
                        context.translateBy(x: frame.minX, y: Self.page.height - frame.minY - size.height * scale)
                        context.scaleBy(x: scale, y: scale)
                        paint(context)
                        context.restoreGState()
                    }
                }
            }
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }
}
