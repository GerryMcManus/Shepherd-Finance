import AppKit
import GRDB
import PDFKit
import SwiftUI
import XCTest
@testable import LocalFinanceApp

/// Fictional ledger. "Today" is 21 December 2026. August has nothing posted.
private enum Fixture {
    static let policy = FinancialCalculationPolicy(timeZoneIdentifier: "GMT")
    static let today = date(2026, 12, 21).addingTimeInterval(43_200)
    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date { LedgerDay(year: year, month: month, day: day)!.startOfDay(in: LedgerCalendar.gmt) }
    static let checking = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 6_000)
    static let card = Account(name: "Demo | Card", institution: "Demo", kind: .creditCard, balance: -500)
    static let brokerage = Account(name: "Brokerage", institution: "Demo", kind: .brokerage, balance: 3_000)
    static let nasty = "=HYPERLINK(\"http://evil.example\",\"Café, 東京 & <b>|x|</b>\")"

    static func rows(extra: Int = 0) -> [LedgerRow] {
        var rows: [LedgerRow] = []
        func add(_ account: Account, _ month: Int, _ day: Int, _ merchant: String, _ amount: String, _ category: String) {
            rows.append(LedgerRow(accountID: account.id, postedAt: date(2026, month, day), merchant: merchant, amount: Decimal(string: amount)!, category: category))
        }
        for month in [7, 9, 10, 11] {
            add(checking, month, 1, "Employer", "4000", "Income")
            add(checking, month, 2, "Oak Rent", "-1200", "Rent")
            add(card, month, 6, "Green Market", month == 11 ? "-230.10" : "-150.05", "Groceries")
            add(card, month, 12, "Corner Cafe", "-60", "Dining")
        }
        add(card, 11, 14, nasty, "-900.25", "Home")
        add(card, 11, 20, "Green Market", "30.10", "Groceries")
        for index in 0..<extra { add(card, 11, 1 + index % 28, "Shop \(index)", "-1.01", "Dining") }
        return rows
    }

    static func snapshot(extra: Int = 0) -> FinancialLedgerSnapshot {
        let accounts = [checking, card, brokerage]
        return FinancialLedgerSnapshot(accounts: accounts, transactions: rows(extra: extra), balanceObservations: accounts.map {
            BalanceObservation(accountID: $0.id, effectiveDate: date(2026, 12, 15).addingTimeInterval(86_399), rawAmount: abs($0.balance), accountKind: $0.kind,
                               debtConvention: $0.kind == .creditCard ? .positiveMeansDebt : .signed, sourceKind: .manual, provenance: "Test")
        }, holdings: [Holding(accountID: brokerage.id, symbol: "DEMO", name: "Demo Fund", quantity: 10, costBasis: 2_500, marketPrice: 200, currentValue: 2_000),
                      Holding(accountID: brokerage.id, symbol: "OTHR", name: "Other Fund", quantity: 10, costBasis: 900, marketPrice: 100, currentValue: 1_000)])
    }

    static func read(extra: Int = 0, revision: Int64 = 1) -> LedgerSnapshotRead { LedgerSnapshotRead(snapshot: snapshot(extra: extra), revision: revision) }

    static func turn(_ requests: [FinancialToolRequest], question: String = "How much did I spend?", extra: Int = 0) -> ConversationTurn {
        let runner = FinancialToolRunner(read: read(extra: extra), policy: policy, now: today)
        return ConversationTurn(id: UUID(), threadID: UUID(), sequence: 0, question: question, answer: "A", status: .completed, model: "m", mode: .fast, sql: "", rows: [],
                                truncated: false, scope: nil, ledgerRevision: 1, createdAt: today, updatedAt: today, evidence: requests.map { runner.run($0).evidence })
    }

    static func report(_ requests: FinancialToolRequest..., question: String = "How much did I spend?", extra: Int = 0) throws -> FinancialReport {
        try ReportBuilder(read: read(extra: extra), policy: policy).report(for: turn(requests, question: question, extra: extra), createdAt: today)
    }

    static let november = FinancialToolRequest(tool: .spending, period: .month(year: 2026, month: 11))
    static let monthly = FinancialToolRequest(tool: .spending, period: .custom(start: LedgerDay(year: 2026, month: 7, day: 1)!, end: LedgerDay(year: 2026, month: 11, day: 30)!), grouping: .month)
    static let comparison = FinancialToolRequest(tool: .compareSpending, period: .month(year: 2026, month: 11), baseline: .month(year: 2026, month: 10))
}

private actor MemoryStore: ReportStore {
    var saved: [FinancialReport] = []
    var revision: Int64 = 1
    func set(_ value: Int64) { revision = value }
    func fetchLedgerRevision() -> Int64 { revision }
    func fetchReports() -> [ReportSummary] { saved.map { ReportSummary(id: $0.id, title: $0.title, asOf: $0.asOf, createdAt: $0.createdAt, ledgerRevision: $0.ledgerRevision) } }
    func fetchReport(_ id: UUID) -> FinancialReport? { saved.first { $0.id == id } }
    func saveReport(_ report: FinancialReport) { saved.removeAll { $0.id == report.id }; saved.append(report) }
    func deleteReport(_ id: UUID) { saved.removeAll { $0.id == id } }
}

@MainActor
final class ReportsPhase11Tests: XCTestCase {
    private func table(_ report: FinancialReport, _ id: String) throws -> ReportTable { try XCTUnwrap(report.sections[0].tables.first { $0.id == id }, id) }

    // MARK: Reports match the answer

    func testTablesAddUpToTheAnswer() throws {
        let report = try Fixture.report(Fixture.november)
        // 1200 + 230.10 + 60 + 900.25 - 30.10
        let total = Decimal(string: "2360.25")!
        let breakdown = try table(report, "breakdown")
        XCTAssertEqual(breakdown.totals["net"], .money(total, "USD"))
        XCTAssertEqual(breakdown.rows.map { $0[0].display }, ["Rent", "Home", "Groceries", "Dining"])
        XCTAssertEqual(try table(report, "transactions").totals["amount"]?.number, -total)
        XCTAssertTrue(try table(report, "figures").rows.contains { $0[1].number == total })
        XCTAssertEqual(report.sections[0].sourceDates, LedgerDaySpan(LedgerDay(year: 2026, month: 11, day: 2)!, LedgerDay(year: 2026, month: 11, day: 20)!))
        XCTAssertFalse(report.sections[0].notes.contains { $0.contains("left out because") })
        XCTAssertEqual(try report.validated(), report)
    }

    func testEveryToolMakesAReport() throws {
        let income = FinancialToolRequest(tool: .spending, period: .month(year: 2026, month: 11), measure: .income)
        let merchants = FinancialToolRequest(tool: .spending, period: .month(year: 2026, month: 11), grouping: .merchant)
        let groceries = FinancialToolRequest(tool: .spending, period: .month(year: 2026, month: 11), category: "Groceries")
        let incomeMonths = FinancialToolRequest(tool: .spending, period: Fixture.monthly.period, measure: .income, grouping: .month)
        let incomeCompared = FinancialToolRequest(tool: .compareSpending, period: Fixture.comparison.period, baseline: Fixture.comparison.baseline, measure: .income)
        let cases: [(FinancialToolRequest, String?, ChartSpec.Kind?)] = [
            (Fixture.november, "breakdown", .category), (income, "breakdown", nil), (merchants, "breakdown", .category), (groceries, "breakdown", nil),
            (Fixture.monthly, "months", .bar), (incomeMonths, "months", .bar), (Fixture.comparison, "breakdown", .bar), (incomeCompared, "breakdown", nil),
            (FinancialToolRequest(tool: .balances), "balances", .bar), (FinancialToolRequest(tool: .portfolio), "holdings", .category),
            (FinancialToolRequest(tool: .typical, period: .month(year: 2026, month: 11)), "months", .bar), (FinancialToolRequest(tool: .runway), "months", .bar),
            (FinancialToolRequest(tool: .overview), nil, nil), (FinancialToolRequest(tool: .transactions, period: .month(year: 2026, month: 11)), "transactions", nil),
            (FinancialToolRequest(tool: .oneOffs, period: Fixture.comparison.period, baseline: Fixture.comparison.baseline), "transactions", nil)
        ]
        for (request, id, kind) in cases {
            let report = try Fixture.report(request), name = "\(request.tool) \(request.measure) \(request.grouping)"
            if let id { XCTAssertTrue(report.sections[0].tables.contains { $0.id == id }, name) }
            XCTAssertEqual(report.sections[0].chart?.kind, kind, name)
            XCTAssertFalse(report.sections[0].notes.contains { $0.contains("left out because") }, name)
            XCTAssertNoThrow(try report.validated(), name)
            for format in ReportFormat.allCases { XCTAssertFalse(try XCTUnwrap(ReportSession.data(report, format, ReportExportOptions())).isEmpty, name) }
        }
        let worth = try table(Fixture.report(FinancialToolRequest(tool: .balances)), "balances")
        XCTAssertEqual(worth.totals["net"]?.number, 8_500)
    }

    func testReportRefusesAnswersThatNoLongerMatch() throws {
        let turn = Fixture.turn([Fixture.november])
        XCTAssertThrowsError(try ReportBuilder(read: Fixture.read(revision: 2), policy: Fixture.policy).report(for: turn, createdAt: Fixture.today)) { XCTAssertEqual($0 as? ReportError, .outdated) }
        XCTAssertThrowsError(try ReportBuilder(read: Fixture.read(extra: 3), policy: Fixture.policy).report(for: turn, createdAt: Fixture.today)) { XCTAssertEqual($0 as? ReportError, .changed) }
        var custom = turn
        custom.evidence = []; custom.sql = "SELECT 1"
        XCTAssertFalse(ReportBuilder.canReport(custom))
        // Answers saved before reports existed still work when they name their one read.
        var old = turn
        old.evidence[0].request = nil
        XCTAssertFalse(ReportBuilder.canReport(old))
        old.scope = ConversationScope(lastTool: Fixture.november)
        XCTAssertNoThrow(try ReportBuilder(read: Fixture.read(), policy: Fixture.policy).report(for: old, createdAt: Fixture.today))
    }

    // MARK: Charts

    func testChartsRejectInvalidFields() throws {
        let tables = try Fixture.report(Fixture.monthly).sections[0].tables
        func fails(_ spec: ChartSpec, _ error: ChartError, line: UInt = #line) {
            XCTAssertThrowsError(try ChartData(spec, tables: tables), line: line) { XCTAssertEqual($0 as? ChartError, error, line: line) }
        }
        fails(ChartSpec(kind: .bar, table: "nope", x: "month", y: ["net"]), .unknownTable)
        fails(ChartSpec(kind: .bar, table: "months", x: "nope", y: ["net"]), .unknownField("nope"))
        fails(ChartSpec(kind: .bar, table: "months", x: "month", y: ["profit"]), .unknownField("profit"))
        fails(ChartSpec(kind: .bar, table: "months", x: "month", y: ["covers"]), .wrongType("Covers"))
        fails(ChartSpec(kind: .bar, table: "months", x: "net", y: ["net"]), .wrongType("Net spending"))
        fails(ChartSpec(kind: .bar, table: "months", x: "month", y: []), .noData)
        fails(ChartSpec(kind: .category, table: "months", x: "month", y: ["net"]), .needsNames)
        fails(ChartSpec(kind: .line, table: "months", x: "covers", y: ["net"]), .needsDates)
        fails(ChartSpec(kind: .stacked, table: "months", x: "month", y: ["net"]), .badSeries)
        fails(ChartSpec(kind: .bar, table: "month-parts", x: "month", y: ["net"]), .repeated("Jul 2026"))
        XCTAssertThrowsError(try JSONDecoder().decode(ChartSpec.self, from: Data(#"{"kind":"script","table":"months","x":"month","y":["net"]}"#.utf8)))
        let figures = try Fixture.report(Fixture.comparison).sections[0].tables
        XCTAssertThrowsError(try ChartData(ChartSpec(kind: .bar, table: "figures", x: "figure", y: ["value"]), tables: figures)) { XCTAssertEqual($0 as? ChartError, .mixedUnits) }
        var broken = tables
        broken[1].rows[0].removeLast()
        XCTAssertThrowsError(try ChartData(ChartSpec(kind: .bar, table: broken[1].id, x: "month", y: ["net"]), tables: broken)) { XCTAssertEqual($0 as? ChartError, .unknownTable) }
        var refunded = tables
        let parts = try XCTUnwrap(refunded.firstIndex { $0.id == "month-parts" })
        refunded[parts].rows[0][2] = .money(-5, "USD")
        XCTAssertThrowsError(try ChartData(ChartSpec(kind: .stacked, table: "month-parts", x: "month", y: ["net"], series: "category"), tables: refunded)) { XCTAssertEqual($0 as? ChartError, .negative) }
    }

    private func refundReport() throws -> FinancialReport {
        let refund = LedgerRow(accountID: Fixture.card.id, postedAt: Fixture.date(2026, 11, 22), merchant: "Sky Travel", amount: 45, category: "Travel")
        let read = LedgerSnapshotRead(snapshot: FinancialLedgerSnapshot(accounts: [Fixture.checking, Fixture.card], transactions: Fixture.rows() + [refund], balanceObservations: [], holdings: []), revision: 1)
        var turn = Fixture.turn([Fixture.november])
        turn.evidence = [FinancialToolRunner(read: read, policy: Fixture.policy, now: Fixture.today).run(Fixture.november).evidence]
        return try ReportBuilder(read: read, policy: Fixture.policy).report(for: turn, createdAt: Fixture.today)
    }

    /// One category with more refunds than purchases used to remove the whole chart.
    func testCategoryWithNetRefundsKeepsTheChart() throws {
        var report = try refundReport()
        let section = report.sections[0], chart = try XCTUnwrap(section.chart)
        XCTAssertEqual(chart.kind, .category)
        let data = try ChartData(chart, tables: section.tables)
        XCTAssertEqual(data.labels, ["Rent", "Home", "Groceries", "Dining", "Travel"])
        XCTAssertEqual(data.points.last?.value, -45)
        XCTAssertNil(section.chartProblem)
        XCTAssertNotNil(try table(report, "breakdown").note)
        // A report saved without its chart gets it back when opened.
        report.sections[0].chart = nil
        XCTAssertEqual(try report.validated().sections[0].chart, chart)
        // When there really is no chart, the report says why.
        let one = try Fixture.report(FinancialToolRequest(tool: .spending, period: .month(year: 2026, month: 11), category: "Groceries")).sections[0]
        XCTAssertNil(one.chart)
        XCTAssertEqual(one.chartProblem, ChartError.noData.errorDescription)
    }

    func testMissingMonthsAreGapsAndNotZero() throws {
        let tables = try Fixture.report(Fixture.monthly).sections[0].tables
        let months = try XCTUnwrap(tables.first { $0.id == "months" })
        XCTAssertEqual(months.rows[1], [.month(LedgerYearMonth(year: 2026, month: 8)!), .empty, .text("Nothing posted")])
        let line = try ChartData(ChartSpec(kind: .line, table: "months", x: "month", y: ["net"]), tables: tables)
        XCTAssertEqual(line.points.map(\.x), ["Jul 2026", "Sep 2026", "Oct 2026", "Nov 2026"])
        XCTAssertEqual(line.axis.count, 5)
        let stacked = try ChartData(ChartSpec(kind: .stacked, table: "month-parts", x: "month", y: ["net"], series: "category"), tables: tables)
        XCTAssertEqual(stacked.axis, line.axis)
        XCTAssertEqual(stacked.points.reduce(Decimal.zero) { $0 + $1.value }, line.points.reduce(Decimal.zero) { $0 + $1.value })
        XCTAssertEqual(line.gaps, ["Aug 2026"])
        XCTAssertNotEqual(line.points[0].segment, line.points[1].segment)
        XCTAssertEqual(line.points[1].segment, line.points[2].segment)
        // Every point is a cell of the table.
        XCTAssertEqual(line.points.map(\.value), months.rows.compactMap { $0[1].number })
    }

    func testStackedChartsFoldSmallPartsWithoutLosingMoney() throws {
        let month = LedgerYearMonth(year: 2026, month: 7)!
        let rows: [[ReportValue]] = (1...9).flatMap { index in [[.month(month), .text("C\(index)"), .money(Decimal(index), "USD")], [.month(month.addingMonths(1)), .text("C\(index)"), .money(1, "USD")]] }
        let table = ReportTable(id: "t", title: "T", columns: [.init("month", "Month", .month), .init("category", "Category", role: .category), .init("net", "Net", .number)], rows: rows)
        let data = try ChartData(ChartSpec(kind: .stacked, table: "t", x: "month", y: ["net"], series: "category"), tables: [table])
        XCTAssertEqual(data.series.count, ChartData.maxSeries)
        XCTAssertEqual(data.series.last, "4 others")
        XCTAssertEqual(data.points.reduce(Decimal.zero) { $0 + $1.value }, 54)
    }

    func testDrillDownExplainsEachMark() throws {
        for request in [Fixture.november, Fixture.monthly, Fixture.comparison] {
            let section = try Fixture.report(request).sections[0]
            let spec = try XCTUnwrap(section.chart), data = try ChartData(spec, tables: section.tables)
            for label in data.labels {
                let drill = try XCTUnwrap(section.drill(table: spec.table, x: label), label)
                let expected = data.points.filter { $0.x == label }.reduce(Decimal.zero) { $0 + $1.value }
                XCTAssertEqual(-(drill.table.totals["amount"]?.number ?? 0), expected, "\(request.tool) \(label)")
            }
        }
        let balances = try Fixture.report(FinancialToolRequest(tool: .balances)).sections[0]
        XCTAssertNil(balances.drill(table: "balances", x: "Checking"))
    }

    func testChartWordsChooseTheViewOnly() throws {
        XCTAssertEqual(ChartPhrase.parse("Show my spending by month as a line chart")?.question, "Show my spending by month")
        XCTAssertEqual(ChartPhrase.parse("Show my spending by month as a line chart")?.kind, .line)
        XCTAssertEqual(ChartPhrase.parse("Chart my monthly spending this year")?.question, "Show my monthly spending this year")
        XCTAssertEqual(ChartPhrase.parse("Can you show a stacked bar chart of spending by month?")?.kind, .stacked)
        XCTAssertNil(ChartPhrase.parse("How much did I spend in November?"))
        let router = QuestionRouter(snapshot: Fixture.snapshot(), policy: Fixture.policy, now: Fixture.today)
        let plain = try XCTUnwrap(router.route("Show my spending by month", scope: ConversationScope()))
        XCTAssertEqual(router.route(ChartPhrase.parse("Show my spending by month as a line chart")!.question, scope: ConversationScope()), plain)
        let report = try Fixture.report(Fixture.monthly, question: "Show my spending by month as a line chart")
        XCTAssertEqual(report.sections[0].chart?.kind, .line)
        XCTAssertNotNil(AnswerChart.line(for: Fixture.turn([Fixture.monthly], question: "Spending by month as a line chart")))
        XCTAssertNil(AnswerChart.line(for: Fixture.turn([Fixture.november], question: "Spending as a line chart")))
    }

    // MARK: The same report in every format

    func testCSV() throws {
        let document = ReportDocument(try Fixture.report(Fixture.november)), text = ReportCSV.string(document)
        XCTAssertEqual(ReportCSV.data(document).prefix(3), Data([0xEF, 0xBB, 0xBF]))
        let lines = text.components(separatedBy: "\r\n")
        XCTAssertTrue(lines.contains("Category,Purchases (USD),Refunds (USD),Net spending (USD),Transactions"))
        XCTAssertTrue(lines.contains("Groceries,230.1,30.1,200,2"))
        XCTAssertTrue(lines.contains("Total,2390.35,30.1,2360.25,5"))
        // The merchant is text, the amount beside it is still a number.
        XCTAssertTrue(lines.contains("2026-11-14,\"'=HYPERLINK(\"\"http://evil.example\"\",\"\"Café, 東京 & <b>|x|</b>\"\")\",Home,Demo | Card,-900.25"), text)
        XCTAssertTrue(lines.contains("Period,Nov 2026") || lines.contains { $0.hasPrefix("Period,") })
        XCTAssertTrue(lines.contains("Transactions dated,2026-11-02 to 2026-11-20"))
        XCTAssertFalse(text.contains("How much did I spend?"))
        for value in ["=1+1", "+1", "-1", "@SUM(A1)", "\t=1", " =1", "\u{200B}=1", "＝1"] { XCTAssertTrue(ReportCSV.text(value).contains("'"), value) }
        XCTAssertEqual(ReportCSV.text("Line\nbreak"), "Line break")
    }

    func testMarkdown() throws {
        let text = ReportMarkdown.string(ReportDocument(try Fixture.report(Fixture.november)))
        let row = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.contains("HYPERLINK") && $0.hasPrefix("| 2026") })
        XCTAssertTrue(row.contains(#"\<b\>\|x\|\</b\>"#), row)
        XCTAssertFalse(row.contains("http://"), row)
        XCTAssertTrue(row.contains("Café, 東京"))
        // Four separators inside the row that aren't escaped, plus one at each end.
        XCTAssertEqual(row.replacingOccurrences(of: #"\|"#, with: "").filter { $0 == "|" }.count, 6)
        XCTAssertTrue(text.contains(#"| **Total** | **\$2,390.35** | **\$30.10** | **\$2,360.25** |"#), text)
        XCTAssertEqual(ReportMarkdown.escape("# [a](b) 1"), "\\# \\[a\\]\\(b\\) 1")
    }

    func testWorkbook() throws {
        let data = ReportWorkbook.data(ReportDocument(try Fixture.report(Fixture.november)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("report.xlsx")
        try data.write(to: file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-qq", file.path, "-d", folder.path]
        try unzip.run(); unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        func xml(_ path: String) throws -> XMLDocument { try XMLDocument(contentsOf: folder.appendingPathComponent(path)) }
        let names = try xml("xl/workbook.xml").nodes(forXPath: "//*[local-name()='sheet']/@name").compactMap(\.stringValue)
        XCTAssertEqual(names, ["Summary", "Spending by category", "Source transactions"])
        let breakdown = try xml("xl/worksheets/sheet2.xml"), source = try xml("xl/worksheets/sheet3.xml")
        func value(_ sheet: XMLDocument, _ cell: String) throws -> String? { try sheet.nodes(forXPath: "//*[local-name()='c'][@r='\(cell)']/*[local-name()='v']").first?.stringValue }
        XCTAssertEqual(try value(breakdown, "D6"), "2360.25")
        XCTAssertEqual(try value(breakdown, "D4"), "200")
        // Dates are day numbers, checked against a known one: 1 January 2000 is 36526.
        XCTAssertEqual(ReportWorkbook.serial(LedgerDay(year: 2000, month: 1, day: 1)!), 36_526)
        XCTAssertEqual(try value(source, "A2"), "\(ReportWorkbook.serial(LedgerDay(year: 2026, month: 11, day: 20)!)!)")
        XCTAssertEqual(try value(source, "E3"), "-900.25")
        let merchant = try source.nodes(forXPath: "//*[local-name()='c'][@r='B3']").first as? XMLElement
        XCTAssertEqual(merchant?.attribute(forName: "t")?.stringValue, "inlineStr")
        XCTAssertEqual(merchant?.stringValue, Fixture.nasty)
        for sheet in 1...3 { XCTAssertTrue(try xml("xl/worksheets/sheet\(sheet).xml").nodes(forXPath: "//*[local-name()='f']").isEmpty) }
        XCTAssertEqual(Zip.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testPDFPagesAndText() throws {
        let report = try Fixture.report(Fixture.november, extra: 150)
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(ReportSession.data(report, .pdf, ReportExportOptions()))))
        XCTAssertGreaterThan(pdf.pageCount, 3)
        let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
        for (index, page) in pages.enumerated() {
            XCTAssertTrue(page.contains("Page \(index + 1) of \(pdf.pageCount)"), "page \(index + 1)")
            XCTAssertEqual(pdf.page(at: index)?.bounds(for: .mediaBox).size, ReportPDF.page)
        }
        let all = pages.joined(separator: "\n")
        for index in 0..<150 { XCTAssertEqual(all.components(separatedBy: "\n").filter { $0.contains("Shop \(index) ") || $0.hasSuffix("Shop \(index)") }.isEmpty, false, "Shop \(index)") }
        // Continued pages repeat the column headings.
        let continued = pages.filter { $0.contains("Source transactions, continued") }
        XCTAssertGreaterThan(continued.count, 1)
        XCTAssertTrue(continued.allSatisfy { $0.contains("Merchant") && $0.contains("Amount") })
        XCTAssertTrue(all.contains("東京") && all.contains("Café"))
        XCTAssertTrue(all.contains("$2,511.75"))
    }

    func testEveryFormatAgrees() throws {
        let report = try Fixture.report(Fixture.november, Fixture.comparison)
        let document = ReportDocument(report)
        XCTAssertEqual(document.sections.count, 2)
        let pdf = try XCTUnwrap(PDFDocument(data: XCTUnwrap(ReportPDF.data(document)))?.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let csv = ReportCSV.string(document), markdown = ReportMarkdown.string(document)
        let workbook = String(decoding: ReportWorkbook.data(document), as: UTF8.self)
        for section in report.sections {
            for text in [csv, workbook, pdf, markdown.replacingOccurrences(of: "\\", with: "")] { XCTAssertTrue(text.contains(section.period), section.period); XCTAssertTrue(text.contains(section.asOf)) }
            for table in section.tables {
                for case .number(let value, .money) in table.rows.flatMap({ $0 }) + table.totals.values {
                    let shown = ReportValue.money(value, "USD").display, digits = ReportText.digits(value)
                    XCTAssertTrue(pdf.contains(shown), shown)
                    XCTAssertTrue(markdown.contains(shown.replacingOccurrences(of: "$", with: "\\$")), shown)
                    XCTAssertTrue(csv.contains(digits), digits)
                    XCTAssertTrue(workbook.contains("<v>\(digits)</v>"), digits)
                }
            }
        }
        for id in [Fixture.checking.id, Fixture.card.id] { for text in [csv, markdown, workbook, pdf] { XCTAssertFalse(text.contains(id.uuidString)) } }
    }

    func testExportChoicesAndWarnings() throws {
        var report = try Fixture.report(Fixture.november, question: "Private words")
        report.sections[0].warnings = ["Partial data"]
        let short = ReportDocument(report, options: ReportExportOptions(includesTransactions: false, includesQuestion: true))
        XCTAssertFalse(ReportCSV.string(short).contains("HYPERLINK"))
        XCTAssertTrue(ReportCSV.string(short).contains("Left out,Source transactions"))
        XCTAssertTrue(ReportCSV.string(short).contains("Private words"))
        XCTAssertTrue(ReportCSV.string(short).contains("Warning,Partial data"))
        XCTAssertTrue(ReportMarkdown.string(short).contains("**Warning** Partial data"))
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: XCTUnwrap(ReportPDF.data(short)))?.string).contains("Warning: Partial data"))
        XCTAssertEqual(ReportText.fileName("a/b:c", .markdown), "a-b-c.md")
        XCTAssertEqual(ReportText.fileName("../..", .pdf), "-.pdf")
        XCTAssertEqual(ReportText.clean("a\u{202E}b"), "a\u{FFFD}b")
    }

    func testLongListsKeepTheirTotals() throws {
        let report = try Fixture.report(Fixture.november, extra: 5_100), source = try table(report, "transactions")
        XCTAssertEqual(source.rows.count, ReportBuilder.rowLimit)
        XCTAssertEqual(source.omitted, 105)
        XCTAssertEqual(source.totals["amount"]?.number, -(Decimal(string: "2360.25")! + Decimal(string: "1.01")! * 5_100))
        XCTAssertTrue(ReportCSV.string(ReportDocument(report)).contains("105 more rows aren’t listed. The totals include them."))
    }

    // MARK: Saving

    func testReportsAreSavedEncryptedAndKeepTheirFigures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 6, count: 32), database = DatabaseManager(directory: directory)
        try await database.open(key: key)
        var report = try Fixture.report(Fixture.monthly)
        report.title = "Secret plan 東京"
        report.sections[0].chart = report.sections[0].chartChoices.first { $0.kind == .line }
        try await database.saveReport(report)
        let reopened = DatabaseManager(directory: directory)
        try await reopened.open(key: key)
        let loaded = try await reopened.fetchReport(report.id)
        XCTAssertEqual(loaded, report)
        let listed = try await reopened.fetchReports()
        XCTAssertEqual(listed.map(\.title), ["Secret plan 東京"])
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let bytes = (try? Data(contentsOf: file)) ?? Data()
            XCTAssertNil(bytes.range(of: Data("Secret plan".utf8))); XCTAssertNil(bytes.range(of: Data("Green Market".utf8)))
        }
        // The analyst's own queries can't reach saved reports.
        do { _ = try await reopened.executeReadOnly(sql: "SELECT title FROM reports"); XCTFail("Read a private table") } catch {}
        let writer = await reopened.writer
        try await writer?.write { db in try db.execute(sql: "UPDATE reports SET report_json = ?", arguments: [Data("{}".utf8)]) }
        do { _ = try await reopened.fetchReport(report.id); XCTFail("Opened a damaged report") } catch { XCTAssertEqual(error as? ReportError, .unreadable) }
        try await reopened.saveReport(report)
        try await reopened.resetLedgerData()
        let empty = try await reopened.fetchReports()
        XCTAssertTrue(empty.isEmpty)
    }

    func testVersion13LedgersUpgrade() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 6, count: 32), database = DatabaseManager(directory: directory)
        try await database.open(key: key)
        let thread = ConversationThread(id: UUID(), title: "Old", createdAt: Fixture.today, updatedAt: Fixture.today)
        try await database.saveConversationThread(thread)
        let writer = await database.writer
        try await writer?.write { db in try db.execute(sql: "DROP TABLE reports; DELETE FROM grdb_migrations WHERE identifier = 'v14_reports'") }
        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        try await upgraded.saveReport(Fixture.report(Fixture.november))
        let reports = try await upgraded.fetchReports(), threads = try await upgraded.fetchConversationThreads()
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(threads.map(\.title), ["Old"])
    }

    func testDamagedChartsFallBackAndDamagedTablesDoNotOpen() throws {
        var report = try Fixture.report(Fixture.november)
        report.sections[0].chart?.y = ["made up"]
        XCTAssertEqual(try report.validated().sections[0].chart?.y, ["net"])
        report.sections[0].tables[0].rows[0][1] = .text("many")
        XCTAssertThrowsError(try report.validated()) { XCTAssertEqual($0 as? ReportError, .unreadable) }
    }

    // MARK: The report screen

    private func makeSession(_ store: MemoryStore = MemoryStore(), save: @escaping ReportSession.Save = { _, _, _ in nil }) -> ReportSession {
        ReportSession(store: store, toolbox: FinancialToolbox(load: { Fixture.read() }, policy: Fixture.policy, clock: { Fixture.today }), save: save)
    }

    func testNothingIsSavedOrWrittenUntilAsked() async throws {
        let store = MemoryStore()
        var writes = 0, cancels = true
        let session = makeSession(store) { name, _, _ in
            if cancels { return nil }
            writes += 1
            return URL(fileURLWithPath: "/fictional/\(name)")
        }
        await session.open(Fixture.turn([Fixture.monthly]))
        let report = try XCTUnwrap(session.report)
        var saved = await store.saved
        XCTAssertTrue(saved.isEmpty)
        session.export(.pdf, ReportExportOptions())
        XCTAssertEqual(session.exportState, .canceled)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(session.report, report)
        cancels = false
        session.export(.csv, ReportExportOptions())
        XCTAssertEqual(writes, 1)
        await session.saveReport()
        await session.rename("  Year so far ")
        await session.chooseChart(ChartSpec(kind: .line, table: "months", x: "month", y: ["bogus"]), section: 0)
        XCTAssertEqual(session.report?.sections[0].chart?.kind, .bar)
        await session.chooseChart(ChartSpec(kind: .line, table: "months", x: "month", y: ["net"]), section: 0)
        saved = await store.saved
        XCTAssertEqual(saved.map(\.title), ["Year so far"])
        XCTAssertEqual(saved[0].sections[0].chart?.kind, .line)
        XCTAssertEqual(saved[0].sections[0].tables, report.sections[0].tables)
        // The ledger moves on. The snapshot stays as it was and says so.
        await store.set(2)
        await session.openSaved(report.id)
        XCTAssertTrue(session.isOutdated)
        XCTAssertEqual(session.report?.sections[0].tables, report.sections[0].tables)
        await session.delete(report.id)
        XCTAssertTrue(session.summaries.isEmpty)
    }

    func testFailedExportsKeepTheReport() async throws {
        let session = makeSession { _, _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        await session.open(Fixture.turn([Fixture.november]))
        session.export(.xlsx, ReportExportOptions())
        guard case .failed = session.exportState else { return XCTFail("\(session.exportState)") }
        XCTAssertNotNil(session.report)
        var stale = Fixture.turn([Fixture.november])
        stale.ledgerRevision = 0
        await session.open(stale)
        XCTAssertNil(session.report)
        XCTAssertEqual(session.error, ReportError.outdated.localizedDescription)
    }

    func testAskingForALineChartReadsTheSameMonths() async throws {
        let session = AnalystSession(provider: OneReply(), defaults: UserDefaults(suiteName: UUID().uuidString)!, execute: { _ in [] }, store: nil, clock: { Fixture.today },
                                     toolbox: FinancialToolbox(load: { Fixture.read() }, policy: Fixture.policy, clock: { Fixture.today }))
        await session.refreshModels()
        session.selectModel("fake:9b")
        session.briefAnswers = true
        session.question = "Show my spending by month this year as a line chart"
        await session.ask()
        let turn = try XCTUnwrap(session.turns.last)
        XCTAssertEqual(turn.evidence.first?.request?.grouping, .month)
        XCTAssertTrue(ReportBuilder.canReport(turn))
        XCTAssertEqual(AnswerChart.line(for: turn)?.kind, .line)
    }

    // MARK: Screens

    private func render(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).background(ShepherdPalette.canvas))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0, name)
            guard let directory = ProcessInfo.processInfo.environment["SHEPHERD_RENDER_DIR"], let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(scheme).png"))
        }
    }

    func testScreensLayOut() async throws {
        let session = makeSession()
        await session.open(Fixture.turn([Fixture.monthly, Fixture.comparison]))
        let report = try XCTUnwrap(session.report)
        try render("report", ReportsSheet(session: session), width: 860, height: 1_000)
        try render("report-narrow", ReportsSheet(session: session), width: 640, height: 900)
        try render("export-csv", ReportExportView(session: session, report: report, format: .csv), width: 760, height: 680)
        try render("export-xlsx", ReportExportView(session: session, report: report, format: .xlsx), width: 760, height: 680)
        try render("report-drill", ReportSectionView(section: report.sections[1], choose: { _ in }, selected: "Groceries").padding(), width: 760, height: 900)
        var stacked = report.sections[0]
        stacked.chart = stacked.chartChoices.first { $0.kind == .stacked }
        try render("report-stacked", ReportSectionView(section: stacked, choose: { _ in }).padding(), width: 760, height: 620)
        stacked.chart = stacked.chartChoices.first { $0.kind == .line }
        try render("report-line", ReportSectionView(section: stacked, choose: { _ in }).padding(), width: 760, height: 620)
        for (name, request) in [("balances", FinancialToolRequest(tool: .balances)), ("category", Fixture.november)] {
            try render("report-\(name)", ReportSectionView(section: Fixture.report(request).sections[0], choose: { _ in }).padding(), width: 760, height: 620)
        }
        try render("report-refund", ReportSectionView(section: refundReport().sections[0], choose: { _ in }).padding(), width: 760, height: 620)
        session.close()
        await session.showSaved()
        try render("reports-empty", ReportsSheet(session: session), width: 860, height: 600)
        if let directory = ProcessInfo.processInfo.environment["SHEPHERD_RENDER_DIR"] {
            let sample = try Fixture.report(Fixture.monthly, Fixture.november, Fixture.comparison, extra: 40)
            for format in ReportFormat.allCases { try ReportSession.data(sample, format, ReportExportOptions())?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("sample.\(format.fileExtension)")) }
        }
    }
}

private actor OneReply: LocalModelProvider {
    func installedModels() -> [String] { ["fake:9b"] }
    func complete(prompt: String, model: String) throws -> String { throw ModelError.offline }
}
