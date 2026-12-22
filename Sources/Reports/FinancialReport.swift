import Foundation

/// One result in a report, with everything needed to read it later without the ledger.
struct ReportSection: Codable, Equatable, Sendable, Identifiable {
    var id: Int
    var title: String
    var headline: String
    var period: String
    var accounts: String
    var asOf: String
    var retrievedAt: Date
    var calculation: String
    var warnings: [String]
    var notes: [String]
    var tables: [ReportTable]
    var chart: ChartSpec?

    var transactions: ReportTable? { tables.first { $0.id == ReportTable.transactions } }

    /// The first and last day of the transactions listed.
    var sourceDates: LedgerDaySpan? {
        guard let table = transactions, let index = table.index("date") else { return nil }
        let days = table.rows.compactMap { if case .day(let day) = $0[index] { day } else { nil } }
        guard let first = days.min(), let last = days.max() else { return nil }
        return LedgerDaySpan(first, last)
    }

    var facts: [(String, String)] {
        [("Period", period), ("Accounts", accounts), ("Calculated as of", asOf), ("Read", Self.stamp(retrievedAt))]
            + (sourceDates.map { [("Transactions dated", $0.start == $0.end ? $0.start.isoString : "\($0.start.isoString) to \($0.end.isoString)")] } ?? [])
    }

    /// The same text in every format and on every Mac.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }

    // MARK: Chart choices

    /// Every chart these tables can support, best first. Each one has already passed its checks.
    var chartChoices: [ChartSpec] { candidates.filter { (try? ChartData($0, tables: tables)) != nil } }

    /// Why a breakdown has no chart, so a missing one is never a mystery.
    var chartProblem: String? {
        guard chartChoices.isEmpty, let first = candidates.first else { return nil }
        do throws(ChartError) { _ = try ChartData(first, tables: tables); return nil } catch { return error.errorDescription }
    }

    private var candidates: [ChartSpec] {
        tables.filter { ![ReportTable.transactions, "figures", "stresses", "sources"].contains($0.id) }.flatMap { table -> [ChartSpec] in
            guard let x = table.columns.first, x.kind != .number else { return [] }
            // A projection without its range would look like a forecast.
            if table.id == "projection" { return [ChartSpec(kind: .line, table: table.id, x: x.key, y: ["p10", "net", "p90"])] }
            let numbers = table.columns.filter { $0.kind == .number && $0.key != "count" }
            // Comparisons draw both periods. Other tables draw their main amount.
            let spans = numbers.filter { $0.span != nil }.map(\.key)
            let y = spans.count > 1 ? spans : (numbers.first { $0.key == "net" } ?? numbers.first).map { [$0.key] } ?? []
            let parts = table.columns.dropFirst().first { $0.kind == .text && $0.role == .category }?.key
            let kinds: [ChartSpec.Kind] = parts != nil ? [.stacked] : x.kind != .text ? [.bar, .line] : spans.count > 1 || table.id == "balances" ? [.bar] : [.category]
            return kinds.map { ChartSpec(kind: $0, table: table.id, x: x.key, y: y, series: parts) }
        }
    }

    /// The table a mark or row belongs to, and the transactions behind it. Nil when nothing in this report explains it.
    func drill(table id: String, x label: String) -> ReportDrill? {
        guard let table = tables.first(where: { $0.id == id }), id != ReportTable.transactions,
              let source = transactions, let role = table.columns.first?.role,
              let field = source.columns.firstIndex(where: { $0.role == (role == .month ? .day : role) }),
              let day = source.index("date"), let row = table.rows.first(where: { $0[0].display == label }) else { return nil }
        let spans = table.columns.compactMap(\.span)
        func matches(_ value: ReportValue) -> Bool {
            switch (row[0], value) {
            case (.month(let month), .day(let day)): day.yearMonth == month
            case (.text(let one), .text(let two)): TransactionClassifier.normalizedKey(one) == TransactionClassifier.normalizedKey(two)
            default: false
            }
        }
        var found = source
        found.rows = source.rows.filter { item in
            guard matches(item[field]) else { return false }
            guard !spans.isEmpty, case .day(let date) = item[day] else { return true }
            return spans.contains { $0.start <= date && date <= $0.end }
        }
        found.title = label
        found.totals = ReportBuilder.sum(found, "amount")
        found.note = source.omitted > 0 ? "This report doesn’t list every transaction, so some may be missing here." : nil
        found.omitted = 0
        return ReportDrill(label: label, table: found)
    }
}

struct ReportDrill: Equatable, Identifiable {
    var id: String { label }
    var label: String
    var table: ReportTable
}

/// A snapshot of checked results. It never updates itself when the ledger changes.
struct FinancialReport: Codable, Equatable, Sendable, Identifiable {
    static let currentVersion = 1

    var version = FinancialReport.currentVersion
    var id = UUID()
    var title: String
    var createdAt: Date
    var asOf: String
    var ledgerRevision: Int64
    /// Kept for the person’s own reference. Exports leave it out unless they choose it.
    var question: String?
    var sections: [ReportSection]

    /// A missing chart, or one that no longer passes its checks, is replaced by the best one that does. A damaged table makes the report unreadable.
    func validated() throws -> FinancialReport {
        guard version == Self.currentVersion, !sections.isEmpty, Set(sections.map(\.id)).count == sections.count,
              sections.allSatisfy({ $0.tables.allSatisfy(\.isWellFormed) && Set($0.tables.map(\.id)).count == $0.tables.count }) else { throw ReportError.unreadable }
        var copy = self
        for index in copy.sections.indices {
            let section = copy.sections[index]
            if section.chart.flatMap({ try? ChartData($0, tables: section.tables) }) == nil { copy.sections[index].chart = section.chartChoices.first }
        }
        return copy
    }
}

enum ReportError: LocalizedError, Equatable {
    case nothingToReport, outdated, goalChanged, changed, unreadable, notSaved

    var errorDescription: String? {
        switch self {
        case .nothingToReport: "This answer has no calculated results to report."
        case .outdated: "Your ledger changed after this answer. Choose Retry on the answer, then open the report."
        case .goalChanged: "A goal changed after this answer. Choose Retry on the answer, then open the report."
        case .changed: "These figures no longer match the answer, usually because saved prices changed. Choose Retry on the answer, then open the report."
        case .unreadable: "This report can’t be read. It may be damaged or from a newer version of Shepherd."
        case .notSaved: "The report couldn’t be saved. Please try again."
        }
    }
}

/// Repeats the reads behind an answer and keeps them only when they give the same figures.
struct ReportBuilder: Sendable {
    static let rowLimit = 5_000

    let read: LedgerSnapshotRead
    let policy: FinancialCalculationPolicy

    /// The reads behind each result. Answers saved before reports existed only name some of them.
    static func requests(for turn: ConversationTurn) -> [(ToolEvidence, FinancialToolRequest)] {
        turn.evidence.enumerated().compactMap { index, item in
            let known = item.request ?? turn.investigation?.steps.first { $0.evidenceIndex == index }?.request
                ?? (turn.evidence.count == 1 ? turn.scope?.lastTool : nil)
            return known.map { (item, $0) }
        }
    }

    static func canReport(_ turn: ConversationTurn) -> Bool {
        turn.status == .completed && !turn.evidence.isEmpty && requests(for: turn).count == turn.evidence.count
    }

    func report(for turn: ConversationTurn, createdAt: Date) throws -> FinancialReport {
        let requests = Self.requests(for: turn)
        guard Self.canReport(turn) else { throw ReportError.nothingToReport }
        guard turn.evidence.allSatisfy({ $0.isCurrent(goalsRevision: read.snapshot.goalsRevision) }) else { throw ReportError.goalChanged }
        guard turn.ledgerRevision == read.revision, requests.allSatisfy({ $0.0.ledgerRevision == read.revision }) else { throw ReportError.outdated }
        let wanted = ChartPhrase.parse(turn.question)?.kind
        var sections: [ReportSection] = []
        for (index, (saved, request)) in requests.enumerated() {
            // The same moment as the answer, so “this month” means the same days.
            let result = FinancialToolRunner(read: read, policy: policy, now: saved.retrievedAt).run(request)
            guard Self.agree(result.evidence.figures, saved.figures) else { throw ReportError.changed }
            var section = section(index, result, derived: saved.derived ?? [])
            section.chart = section.chartChoices.first { $0.kind == wanted } ?? section.chartChoices.first
            sections.append(section)
        }
        let titles = sections.count == 1 ? "\(sections[0].title), \(sections[0].period)" : "\(sections[0].title) and \(sections.count - 1) more"
        return FinancialReport(title: titles, createdAt: createdAt, asOf: sections[0].asOf, ledgerRevision: read.revision, question: turn.question, sections: sections)
    }

    /// Long fractions can lose their last digit when saved. Nothing larger may differ.
    private static func agree(_ one: [ToolFigure], _ two: [ToolFigure]) -> Bool {
        one.count == two.count && zip(one, two).allSatisfy { $0.label == $1.label && $0.unit == $1.unit && abs($0.value - $1.value) < Decimal(string: "0.000001")! }
    }

    // MARK: Sections

    private func section(_ index: Int, _ result: ToolResult, derived: [ToolFigure]) -> ReportSection {
        let evidence = result.evidence
        var warnings = [evidence.dataProblem].compactMap { $0 }
        if evidence.hasStaleInputs { warnings.append("Some of these values may be out of date.") }
        switch evidence.completeness {
        case .complete: break
        case .partial: warnings.append("These results are partial. See the notes for what is missing.")
        case .missing: warnings.append("Nothing usable is recorded for some or all of this.")
        case .mixedCurrencies: warnings.append("These accounts use different currencies, so totals aren’t combined.")
        }
        var notes = evidence.notes
        var tables: [ReportTable] = []
        let figures = evidence.figures.filter { !$0.isDetail } + derived
        if !figures.isEmpty { tables.append(Self.figures(figures)) }
        for table in breakdowns(result) {
            if let table { tables.append(table) }
            else { notes.append("A breakdown was left out because it didn’t add up to the total above.") }
        }
        if let table = transactions(result.support.transactions) { tables.append(table) }
        return ReportSection(id: index, title: evidence.tool.title, headline: evidence.headline, period: evidence.period, accounts: evidence.accounts,
                             asOf: evidence.asOf, retrievedAt: evidence.retrievedAt, calculation: evidence.calculation, warnings: warnings, notes: notes, tables: tables)
    }

    private static func figures(_ figures: [ToolFigure]) -> ReportTable {
        ReportTable(id: "figures", title: "Figures", columns: [.init("figure", "Figure"), .init("value", "Value", .number), .init("basis", "Basis"), .init("from", "From", .day), .init("to", "To", .day)],
                    rows: figures.map { [.text($0.label), .number($0.value, $0.unit), .text($0.basis.rawValue.capitalized), $0.span.map { .day($0.start) } ?? .empty, $0.span.map { .day($0.end) } ?? .empty] })
    }

    /// Nil entries are breakdowns that failed to match the answer’s own total.
    private func breakdowns(_ result: ToolResult) -> [ReportTable?] {
        let evidence = result.evidence, rows = result.support.transactions
        guard let request = evidence.request else { return [] }
        let income = request.measure == .income && request.category == nil && request.merchant == nil
        let byMerchant = income || request.category != nil || request.merchant != nil || request.grouping == .merchant
        func figure(_ label: String) -> Decimal? { evidence.figures.first { !$0.isDetail && $0.label == label }?.value }
        switch evidence.tool {
        case .spending where request.grouping == .month, .typical:
            return [Self.months(evidence)] + (income ? [] : [monthlyParts(rows, matching: evidence)].compactMap { $0 })
        case .runway:
            return evidence.figures.contains(where: \.isDetail) ? [Self.months(evidence)] : []
        case .spending:
            guard !rows.isEmpty, let total = figure(income ? "Income" : "Spending, net of refunds") else { return [] }
            return [grouped(rows, byMerchant: byMerchant, income: income, total: total)]
        case .compareSpending:
            let sides = evidence.figures.filter { !$0.isDetail && !$0.isChange }.prefix(2)
            guard !rows.isEmpty, sides.count == 2 else { return [] }
            return [compared(rows, Array(sides), byMerchant: byMerchant, income: income)]
        case .balances: return result.support.balances.isEmpty ? [] : [balances(result.support.balances, total: figure("Net worth"))]
        case .portfolio: return result.support.positions.isEmpty ? [] : [positions(result.support.positions, evidence)]
        case .goals: return evidence.figures.isEmpty ? [] : [Self.goals(evidence)]
        case .scenario: return result.support.goal.map { [Self.projection($0), Self.scenarios($0)] } ?? []
        case .growth: return result.support.growth?.reportTables ?? []
        case .afford: return result.support.afford?.reportTables ?? []
        case .overview, .transactions, .oneOffs: return []
        }
    }

    // MARK: Tables

    private static func goals(_ evidence: ToolEvidence) -> ReportTable {
        func value(_ name: String, _ suffix: String) -> ReportValue { evidence.figures.first { $0.label == "\(name), \(suffix)" }.map { .number($0.value, $0.unit) } ?? .empty }
        let names = evidence.figures.filter { $0.label.hasSuffix(", so far") }.map { String($0.label.dropLast(8)) }
        return ReportTable(id: "goals", title: "Saved so far", columns: [.init("name", "Goal"), .init("net", "So far", .number), .init("target", "Target", .number), .init("left", "Still needed", .number), .init("share", "Progress", .number)],
                           rows: names.map { [.text($0), value($0, "so far"), value($0, "target"), value($0, "still needed"), value($0, "progress")] })
    }

    /// The saved plan’s path. Every amount is modeled, in future money.
    private static func projection(_ result: GoalComparison) -> ReportTable {
        let code = result.standing.currency
        var table = ReportTable(id: "projection", title: "Your plan’s projected balance", columns: [.init("day", "Month end", .day), .init("p10", "10th percentile", .number), .init("net", "Middle", .number),
                                                                               .init("p90", "90th percentile", .number), .init("steady", "Steady return", .number), .init("real", "Middle, today’s money", .number)],
                                rows: result.saved.points.map { point in
            [.day(point.month.lastDay), .money(GoalPlan.shown(point.bands[0]), code), .money(GoalPlan.shown(point.bands[2]), code), .money(GoalPlan.shown(point.bands[4]), code),
             .money(GoalPlan.shown(point.steady), code), .money(result.saved.median(point, real: true), code)]
        })
        table.note = "Modeled amounts, not records. Future money unless a column says otherwise."
        return table
    }

    private static func scenarios(_ result: GoalComparison) -> ReportTable {
        let code = result.standing.currency
        var table = ReportTable(id: "scenarios", title: "Middle result by scenario", columns: [.init("name", "Scenario"), .init("success", "Trials that succeed", .number), .init("net", "Middle", .number), .init("real", "Middle, today’s money", .number),
                                                                                 .init("p10", "10th percentile", .number), .init("p90", "90th percentile", .number)],
                                rows: result.items.map { item in
            let end = item.projection.end
            return [.text(item.name), .number(item.projection.successPercent, .percent), .money(item.projection.median(end, real: false), code), .money(item.projection.median(end, real: true), code),
                    .money(GoalPlan.shown(end.bands[0]), code), .money(GoalPlan.shown(end.bands[4]), code)]
        })
        table.note = result.items.map { "\($0.name): \(FinancialToolRunner.assumptions($0.goal, code))" }.joined(separator: " ")
        return table
    }

    static func sum(_ table: ReportTable, _ keys: String...) -> [String: ReportValue] {
        var totals: [String: ReportValue] = [:]
        for key in keys {
            guard let index = table.index(key), let unit = table.unit(of: key) else { continue }
            totals[key] = .number(FinancialRounding.normalizedZero(table.rows.reduce(Decimal.zero) { $0 + ($1[index].number ?? 0) }), unit)
        }
        return totals
    }

    private struct Group { var name: String; var rows: [ClassifiedTransaction] }

    private func groups(_ rows: [ClassifiedTransaction], byMerchant: Bool) -> [Group] {
        func name(_ row: ClassifiedTransaction) -> String { byMerchant ? row.transaction.merchant : row.canonicalCategory ?? "No category" }
        return Dictionary(grouping: rows) { TransactionClassifier.normalizedKey(name($0)) }.values.map { Group(name: name($0[0]), rows: $0) }
    }

    private func code(_ rows: [ClassifiedTransaction]) -> String? {
        CurrencyResolution.resolve(Set(rows.map(\.currency))).singleKnownCode
    }

    private func grouped(_ rows: [ClassifiedTransaction], byMerchant: Bool, income: Bool, total: Decimal) -> ReportTable? {
        guard let code = code(rows) else { return nil }
        let items = groups(rows, byMerchant: byMerchant).map { group in
            let out = group.rows.reduce(Decimal.zero) { $0 + max(0, -$1.transaction.amount) }, back = group.rows.reduce(Decimal.zero) { $0 + max(0, $1.transaction.amount) }
            return (name: group.name, count: group.rows.count, out: out, back: back, net: income ? back : out - back)
        }.sorted { ($1.net, $0.name) < ($0.net, $1.name) }
        guard items.reduce(Decimal.zero, { $0 + $1.net }) == total else { return nil }
        let name = ReportColumn("name", income ? "Source" : byMerchant ? "Merchant" : "Category", role: byMerchant ? .merchant : .category)
        let count = ReportColumn("count", "Transactions", .number)
        var table = income
            ? ReportTable(id: "breakdown", title: "Income by source", columns: [name, .init("net", "Income", .number), count],
                          rows: items.map { [.text($0.name), .money($0.net, code), .number(Decimal($0.count), .count("transaction"))] })
            : ReportTable(id: "breakdown", title: byMerchant ? "Spending by merchant" : "Spending by category",
                          columns: [name, .init("spent", "Purchases", .number), .init("refunds", "Refunds", .number), .init("net", "Net spending", .number), count],
                          rows: items.map { [.text($0.name), .money($0.out, code), .money($0.back, code), .money($0.net, code), .number(Decimal($0.count), .count("transaction"))] })
        table.totals = Self.sum(table, "spent", "refunds", "net", "count")
        if !income, items.contains(where: { $0.net < 0 }) { table.note = "Net spending below zero means refunds were larger than purchases." }
        return table
    }

    private func compared(_ rows: [ClassifiedTransaction], _ sides: [ToolFigure], byMerchant: Bool, income: Bool) -> ReportTable? {
        guard let code = code(rows), let later = sides[0].span, let earlier = sides[1].span else { return nil }
        func total(_ rows: [ClassifiedTransaction], _ span: LedgerDaySpan) -> Decimal {
            rows.filter { span.start <= $0.postedDay && $0.postedDay <= span.end }.reduce(Decimal.zero) { $0 + (income ? $1.transaction.amount : -$1.transaction.amount) }
        }
        let items = groups(rows, byMerchant: byMerchant).map { (name: $0.name, later: total($0.rows, later), earlier: total($0.rows, earlier)) }
            .sorted { (max(abs($1.later), abs($1.earlier)), $0.name) < (max(abs($0.later), abs($0.earlier)), $1.name) }
        guard items.reduce(Decimal.zero, { $0 + $1.later }) == sides[0].value, items.reduce(Decimal.zero, { $0 + $1.earlier }) == sides[1].value else { return nil }
        var table = ReportTable(id: "breakdown", title: "\(income ? "Income" : "Spending") by \(income ? "source" : byMerchant ? "merchant" : "category") in both periods",
                                columns: [.init("name", income ? "Source" : byMerchant ? "Merchant" : "Category", role: byMerchant ? .merchant : .category),
                                          .init("later", sides[0].label, .number, span: later), .init("earlier", sides[1].label, .number, span: earlier), .init("change", "Change", .number)],
                                rows: items.map { [.text($0.name), .money($0.later, code), .money($0.earlier, code), .money($0.later - $0.earlier, code)] })
        table.totals = Self.sum(table, "later", "earlier", "change")
        return table
    }

    /// Uses the answer’s own monthly figures. A month with nothing posted stays blank.
    static func months(_ evidence: ToolEvidence) -> ReportTable? {
        let found = evidence.figures.filter(\.isDetail).compactMap { item in item.span.map { (item, $0) } }.sorted { $0.1.start < $1.1.start }
        guard let first = found.first?.1.start.yearMonth, let last = found.last?.1.start.yearMonth else { return nil }
        var rows: [[ReportValue]] = [], month = first
        while month <= last {
            if let (item, span) = found.first(where: { $0.1.start.yearMonth == month }) {
                let isWhole = span.start == month.firstDay && span.end == month.lastDay
                rows.append([.month(month), .number(item.value, item.unit), .text(isWhole ? "Whole month" : "Days \(span.start.day) to \(span.end.day)")])
            } else { rows.append([.month(month), .empty, .text("Nothing posted")]) }
            month = month.addingMonths(1)
        }
        let income = evidence.request?.measure == .income
        let title = evidence.tool == .runway ? "Essential spending by month" : income ? "Income by month" : "Spending by month"
        var table = ReportTable(id: "months", title: title, columns: [.init("month", "Month", .month, role: .month), .init("net", income ? "Income" : "Net spending", .number), .init("covers", "Covers")], rows: rows)
        table.totals = Self.sum(table, "net")
        return table
    }

    private func monthlyParts(_ rows: [ClassifiedTransaction], matching evidence: ToolEvidence) -> ReportTable? {
        let byMerchant = evidence.request?.category != nil || evidence.request?.merchant != nil
        // One merchant or category has no parts worth stacking.
        guard !byMerchant, let code = code(rows) else { return nil }
        let expected = evidence.figures.filter(\.isDetail).reduce(Decimal.zero) { $0 + $1.value }
        guard -rows.reduce(Decimal.zero, { $0 + $1.transaction.amount }) == expected else { return nil }
        let cells = Dictionary(grouping: rows, by: \.postedDay.yearMonth).sorted { $0.key < $1.key }.flatMap { month, rows in
            groups(rows, byMerchant: false).map { (month: month, name: $0.name, net: -$0.rows.reduce(Decimal.zero) { $0 + $1.transaction.amount }) }.sorted { ($1.net, $0.name) < ($0.net, $1.name) }
        }
        // The same category can be spelled differently from month to month. One spelling keeps it one series.
        var names: [String: String] = [:]
        for cell in cells { names[TransactionClassifier.normalizedKey(cell.name)] = names[TransactionClassifier.normalizedKey(cell.name)] ?? cell.name }
        var table = ReportTable(id: "month-parts", title: "Spending by month and category",
                                columns: [.init("month", "Month", .month, role: .month), .init("category", "Category", role: .category), .init("net", "Net spending", .number)],
                                rows: cells.map { [.month($0.month), .text(names[TransactionClassifier.normalizedKey($0.name)] ?? $0.name), .money($0.net, code)] })
        // A month with nothing posted keeps its place on the chart.
        if let first = cells.first?.month, let last = cells.last?.month {
            let posted = Set(cells.map(\.month))
            var month = first
            while month < last {
                if !posted.contains(month) { table.rows.append([.month(month), .empty, .empty]) }
                month = month.addingMonths(1)
            }
            func position(_ row: [ReportValue]) -> LedgerYearMonth { if case .month(let month) = row[0] { month } else { first } }
            table.rows = table.rows.enumerated().sorted { (position($0.element), $0.offset) < (position($1.element), $1.offset) }.map(\.element)
        }
        table.totals = Self.sum(table, "net")
        return table
    }

    private func unique(_ names: [(name: String, detail: String)]) -> [String] {
        let counts = Dictionary(grouping: names, by: \.name).mapValues(\.count)
        var used: Set<String> = []
        return names.map { item in
            let base = counts[item.name]! > 1 ? "\(item.name) (\(item.detail))" : item.name
            var label = base, number = 2
            while !used.insert(label).inserted { label = "\(base) \(number)"; number += 1 }
            return label
        }
    }

    private func balances(_ rows: [AccountBalanceSnapshot], total: Decimal?) -> ReportTable? {
        let rows = rows.sorted { ($1.signedBalance ?? 0, $0.accountName) < ($0.signedBalance ?? 0, $1.accountName) }
        let names = unique(rows.map { ($0.accountName, $0.accountKind.label) })
        var table = ReportTable(id: "balances", title: "Recorded balances", columns: [.init("name", "Account"), .init("type", "Type"), .init("net", "Balance", .number), .init("recorded", "Recorded", .day)],
                                rows: zip(rows, names).map { row, name in
            let value: ReportValue = if let balance = row.signedBalance, case .code(let code) = row.currency { .money(balance, code) } else { .empty }
            return [.text(name), .text(row.accountKind.label), value, row.observationDate.map { .day($0) } ?? .empty]
        })
        table.note = "Money you owe is shown below zero."
        let sum = Self.sum(table, "net")
        if let total {
            guard sum["net"]?.number == total else { return nil }
            table.totals = sum
        }
        return table
    }

    private func positions(_ rows: [ToolSupport.Position], _ evidence: ToolEvidence) -> ReportTable? {
        guard case .money(let code)? = evidence.figures.first?.unit else { return nil }
        let names = unique(rows.map { ($0.symbol, $0.account) })
        var table = ReportTable(id: "holdings", title: "Holdings at the latest saved prices",
                                columns: [.init("name", "Holding"), .init("description", "Name"), .init("account", "Account"), .init("net", "Value", .number), .init("priced", "Price saved", .day)],
                                rows: zip(rows, names).map { row, name in
            [.text(name), .text(row.name), .text(row.account), row.value.map { .money($0, code) } ?? .empty, row.priced.map { .day($0) } ?? .empty]
        })
        table.note = "Holdings without a saved price use the value from your import."
        let sum = Self.sum(table, "net")
        if let total = evidence.figures.first(where: { $0.label == "Holdings at latest saved prices" })?.value, sum["net"]?.number == total { table.totals = sum }
        return table
    }

    private func transactions(_ rows: [ClassifiedTransaction]) -> ReportTable? {
        guard !rows.isEmpty else { return nil }
        let names = Dictionary(read.snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let sorted = rows.sorted { ($1.postedDay, $0.transaction.merchant, $0.transaction.id.uuidString) < ($0.postedDay, $1.transaction.merchant, $1.transaction.id.uuidString) }
        var table = ReportTable(id: ReportTable.transactions, title: "Source transactions",
                                columns: [.init("date", "Date", .day, role: .day), .init("merchant", "Merchant", role: .merchant), .init("category", "Category", role: .category),
                                          .init("account", "Account"), .init("amount", "Amount", .number)],
                                rows: sorted.map { row in
            let amount: ReportValue = if case .code(let code) = row.currency { .money(row.transaction.amount, code) } else { .text("") }
            return [.day(row.postedDay), .text(row.transaction.merchant), .text(row.canonicalCategory ?? "No category"), .text(names[row.transaction.accountID] ?? "Unknown"),
                    amount == .text("") ? .empty : amount]
        })
        table.note = "Money out is below zero, as in your ledger."
        if table.rows.contains(where: { $0[4] == .empty }) { table.note! += " Blank amounts are in an unknown currency." } else { table.totals = Self.sum(table, "amount") }
        if table.rows.count > Self.rowLimit {
            table.omitted = table.rows.count - Self.rowLimit
            table.rows = Array(table.rows.prefix(Self.rowLimit))
        }
        return table
    }
}
