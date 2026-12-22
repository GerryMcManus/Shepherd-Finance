import PDFKit
import SwiftUI

/// Saved reports, or the one that is open.
struct ReportsSheet: View {
    @Bindable var session: ReportSession
    @State private var deleting: ReportSummary?

    var body: some View {
        VStack(spacing: 0) {
            if let report = session.report {
                ReportView(session: session, report: report)
            } else {
                HStack {
                    Text("Saved reports").font(.system(size: 24, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { session.close() }.keyboardShortcut(.cancelAction)
                }
                .padding(20)
                list
            }
        }
        .frame(minWidth: 640, idealWidth: 860, minHeight: 520, idealHeight: 720)
        .foregroundStyle(ShepherdPalette.ink)
        .background(ShepherdPalette.canvas)
        .confirmationDialog("Delete this report?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("Delete report", role: .destructive) { Task { await session.delete(item.id) } }
        } message: { Text("“\($0.title)” will be removed from Shepherd. Files you exported stay where they are.") }
    }

    @ViewBuilder private var list: some View {
        if session.working {
            ProgressView("Preparing your report").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = session.error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(24)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.summaries.isEmpty {
            LedgerPlaceholder(artwork: ShepherdArtwork.statements, title: "No saved reports", detail: "Choose Report under an answer, then Save report. Saved reports stay encrypted on this Mac.") {}
                .padding(20)
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(session.summaries) { item in
                        HStack {
                            Button { Task { await session.openSaved(item.id) } } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: item.title).fontWeight(.medium).lineLimit(2)
                                    Text("Figures as of \(item.asOf)").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button("Delete \(item.title)", systemImage: "trash") { deleting = item }
                                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Delete report")
                        }
                        .shepherdPanel(padding: 14)
                    }
                }
                .padding(20)
            }
        }
    }
}

struct ReportView: View {
    @Bindable var session: ReportSession
    let report: FinancialReport
    @State private var title = ""
    @State private var exporting = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("Saved reports", systemImage: "chevron.left") { Task { await session.backToList() } }
                    .buttonStyle(.borderless)
                Spacer()
                if session.isSaved { Label("Saved", systemImage: "checkmark").foregroundStyle(ShepherdPalette.secondary) }
                else { Button("Save report") { Task { await session.saveReport() } }.keyboardShortcut("s", modifiers: .command) }
                Button("Export…") { session.resetExport(); exporting = true }.buttonStyle(ShepherdActionStyle())
                Button("Done") { session.close() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    ForEach(report.sections) { section in
                        ReportSectionView(section: section) { chart in Task { await session.chooseChart(chart, section: section.id) } }
                    }
                }
                .padding(24)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $exporting) { ReportExportView(session: session, report: report) }
        .onAppear { title = report.title }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Report title", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .semibold, design: .serif))
                .onSubmit { Task { await session.rename(title); title = session.report?.title ?? title } }
                .help("Edit the title, then press Return")
            Text("Figures as of \(report.asOf). A saved report doesn’t change when your ledger does.")
                .font(.callout).foregroundStyle(ShepherdPalette.secondary)
            if session.isOutdated {
                Label("Your ledger has changed since this report was made. Ask again for current figures.", systemImage: "clock.arrow.circlepath")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let error = session.error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ReportSectionView: View {
    let section: ReportSection
    let choose: (ChartSpec) -> Void
    @State var selected: String?

    private func name(_ chart: ChartSpec) -> String {
        let title = section.tables.first { $0.id == chart.table }?.title ?? ""
        return "\(chart.kind.label): \(title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(section.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(verbatim: section.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            ForEach(section.warnings, id: \.self) {
                Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let chart = section.chart, let data = try? ChartData(chart, tables: section.tables) {
                VStack(alignment: .leading, spacing: 12) {
                    if section.chartChoices.count > 1 {
                        Picker("Chart", selection: Binding(get: { chart }, set: { selected = nil; choose($0) })) {
                            ForEach(section.chartChoices, id: \.self) { Text(name($0)).tag($0) }
                        }
                        .fixedSize()
                    }
                    ReportChartView(data: data, selection: $selected, hasTransactions: data.labels.first.map { section.drill(table: chart.table, x: $0) != nil } ?? false)
                    if let selected { drilldown(selected, table: chart.table) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .shepherdPanel(padding: 16)
            } else if let problem = section.chartProblem {
                Label(problem, systemImage: "chart.bar").font(.callout).foregroundStyle(ShepherdPalette.secondary)
            }
            ForEach(section.tables) { table in
                DisclosureGroup("\(table.title) (\(table.rows.count + table.omitted))") {
                    ReportTableView(table: table, explore: explore(table)).padding(.top, 8)
                }
            }
            DisclosureGroup("How this was calculated") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.calculation)
                    ForEach(section.facts, id: \.0) { Text("\($0.0): \($0.1)").foregroundStyle(ShepherdPalette.secondary) }
                    ForEach(section.notes, id: \.self) { Label($0, systemImage: "info.circle") }
                }
                .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }

    /// Rows of the charted table open the same details as its marks, for people who don't use a pointer.
    private func explore(_ table: ReportTable) -> ((String) -> Void)? {
        guard table.id == section.chart?.table, let first = table.rows.first?.first, section.drill(table: table.id, x: first.display) != nil else { return nil }
        return { selected = selected == $0 ? nil : $0 }
    }

    @ViewBuilder private func drilldown(_ label: String, table: String) -> some View {
        Divider()
        if let drill = section.drill(table: table, x: label) {
            HStack {
                Text(verbatim: "Behind \(label)").font(.headline)
                Spacer()
                Button("Close details", systemImage: "xmark") { selected = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if drill.table.rows.isEmpty { Text("This report lists no transactions for it.").foregroundStyle(ShepherdPalette.secondary) }
            else { ReportTableView(table: drill.table) }
        } else {
            Text("\(label) is a recorded value, so there are no transactions behind it.").font(.callout).foregroundStyle(ShepherdPalette.secondary)
        }
    }
}

struct ReportTableView: View {
    let table: ReportTable
    var explore: ((String) -> Void)?
    @State private var limit = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                    GridRow {
                        ForEach(table.columns, id: \.key) { column in
                            Text(verbatim: column.title).foregroundStyle(ShepherdPalette.secondary).gridColumnAlignment(column.kind == .number ? .trailing : .leading)
                        }
                    }
                    Divider()
                    ForEach(Array(table.rows.prefix(limit).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(row.indices, id: \.self) { index in
                                if index == 0, let explore {
                                    Button(row[0].display) { explore(row[0].display) }
                                        .buttonStyle(.link).help("Show the transactions behind this")
                                        .accessibilityHint("Shows the transactions behind this")
                                } else { cell(row[index]) }
                            }
                        }
                    }
                    if !table.totals.isEmpty {
                        Divider()
                        GridRow { ForEach(table.columns.indices, id: \.self) { index in cell(table.totalRow[index], blank: true).fontWeight(.semibold) } }
                    }
                }
                .padding(.bottom, 6)
            }
            if table.rows.count > limit {
                Button("Show \(min(200, table.rows.count - limit)) more of \(table.rows.count - limit)") { limit += 200 }
            }
            ForEach(table.remarks, id: \.self) { Text($0).font(.caption).foregroundStyle(ShepherdPalette.secondary) }
        }
        .font(.callout)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ value: ReportValue, blank: Bool = false) -> some View {
        Text(verbatim: blank && value == .empty ? "" : value.display).monospacedDigit().lineLimit(1)
            .frame(maxWidth: 320, alignment: value.number == nil ? .leading : .trailing).fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(value == .empty ? (blank ? "" : "Nothing recorded") : value.display)
    }
}

// MARK: - Export

struct ReportExportView: View {
    @Bindable var session: ReportSession
    let report: FinancialReport
    @State var format = ReportFormat.pdf
    @State private var options = ReportExportOptions()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export report").font(.title2.weight(.semibold))
            Picker("Format", selection: $format) { ForEach(ReportFormat.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 20) {
                Toggle("Include source transactions", isOn: $options.includesTransactions)
                    .disabled(!report.sections.contains { $0.transactions != nil })
                Toggle("Include my question", isOn: $options.includesQuestion).disabled(report.question == nil)
            }
            Text("This is what the file will contain.").font(.callout).foregroundStyle(ShepherdPalette.secondary)
            ReportPreview(report: report, format: format, options: options)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ShepherdPalette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(ShepherdPalette.rule).allowsHitTesting(false) }
            Label("Exported files aren’t encrypted. Anyone who can open the file can read these amounts\(options.includesTransactions ? ", merchants" : "") and account names.", systemImage: "lock.open")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                status
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose where to save…") { session.export(format, options) }
                    .buttonStyle(ShepherdActionStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 760, minHeight: 540, idealHeight: 680)
        .foregroundStyle(ShepherdPalette.ink)
        .background(ShepherdPalette.canvas)
        .onChange(of: format) { session.resetExport() }
        .onChange(of: options) { session.resetExport() }
    }

    @ViewBuilder private var status: some View {
        switch session.exportState {
        case .ready: EmptyView()
        case .canceled: Text("Export canceled. No file was saved.").foregroundStyle(ShepherdPalette.secondary)
        case .saved(let name): Label("Saved \(name)", systemImage: "checkmark.circle").foregroundStyle(ShepherdPalette.inflow)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ReportPreview: View {
    let report: FinancialReport
    let format: ReportFormat
    let options: ReportExportOptions
    private static let limit = 20_000

    var body: some View {
        let document = ReportDocument(report, options: options)
        switch format {
        case .pdf:
            if let data = ReportPDF.data(document) { PDFPreview(data: data) } else { Text("The preview isn’t available.") }
        case .csv: text(ReportCSV.string(document))
        case .markdown: text(ReportMarkdown.string(document))
        case .xlsx:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("A Summary sheet with the results, dates, warnings and notes, then one sheet for each table. Amounts and dates can be used in formulas. Charts aren’t included.")
                        .foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(document.sections.indices, id: \.self) { index in
                        Text(verbatim: document.sections[index].headline).fixedSize(horizontal: false, vertical: true)
                        ForEach(document.sections[index].tables) { table in
                            Text(table.title).font(.headline)
                            ReportTableView(table: table)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func text(_ content: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: String(content.prefix(Self.limit))).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize()
                if content.count > Self.limit { Text("The preview stops here. The file has everything.").font(.callout).foregroundStyle(ShepherdPalette.secondary) }
            }
            .padding(14)
        }
    }
}

private struct PDFPreview: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.data != data else { return }
        context.coordinator.data = data
        view.document = PDFDocument(data: data)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var data: Data? }
}
