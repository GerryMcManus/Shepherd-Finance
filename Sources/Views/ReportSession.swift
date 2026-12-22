import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The report on screen, the saved ones, and exports. Nothing is saved or written until the user chooses to.
@MainActor @Observable
final class ReportSession {
    /// Asks where to put a file and writes it. Returns nil when the user cancels.
    typealias Save = @MainActor (_ name: String, _ format: ReportFormat, _ data: Data) throws -> URL?

    enum ExportState: Equatable { case ready, canceled, saved(String), failed(String) }

    private let store: (any ReportStore)?
    private let toolbox: FinancialToolbox
    private let save: Save
    private(set) var summaries: [ReportSummary] = []
    private(set) var report: FinancialReport?
    private(set) var isSaved = false
    private(set) var working = false
    private(set) var ledgerRevision: Int64?
    private(set) var exportState = ExportState.ready
    var error: String?
    var isShowing = false

    init(store: (any ReportStore)? = DatabaseManager.shared, toolbox: FinancialToolbox = .live, save: @escaping Save = ReportSession.saveWithPanel) {
        self.store = store; self.toolbox = toolbox; self.save = save
    }

    var isOutdated: Bool { report.map { report in ledgerRevision.map { $0 != report.ledgerRevision } ?? false } ?? false }

    // MARK: Opening

    func open(_ turn: ConversationTurn) async {
        guard !working else { return }
        begin()
        defer { working = false }
        do {
            let read = try await toolbox.load(), now = toolbox.clock(), policy = toolbox.policy
            let built = try await Task.detached { try ReportBuilder(read: read, policy: policy).report(for: turn, createdAt: now) }.value
            ledgerRevision = read.revision
            report = built
        } catch { self.error = error.localizedDescription }
    }

    func showSaved() async {
        begin()
        defer { working = false }
        await reload()
    }

    func openSaved(_ id: UUID) async {
        guard let store, !working else { return }
        working = true
        defer { working = false }
        (error, exportState) = (nil, .ready)
        do {
            guard let found = try await store.fetchReport(id) else { throw ReportError.unreadable }
            ledgerRevision = try? await store.fetchLedgerRevision()
            (report, isSaved) = (found, true)
        } catch { self.error = error.localizedDescription }
    }

    private func begin() { working = true; report = nil; isSaved = false; error = nil; exportState = .ready; isShowing = true }

    func backToList() async { report = nil; isSaved = false; error = nil; await reload() }

    func close() { isShowing = false; report = nil; error = nil; summaries = []; exportState = .ready }

    private func reload() async {
        guard let store else { return }
        do { summaries = try await store.fetchReports() } catch { self.error = error.localizedDescription }
    }

    // MARK: Changing

    func rename(_ title: String) async {
        let title = ReportText.clean(title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, report != nil else { return }
        report?.title = String(title.prefix(120))
        if isSaved { await saveReport() }
    }

    func chooseChart(_ chart: ChartSpec, section id: Int) async {
        guard let index = report?.sections.firstIndex(where: { $0.id == id }), let section = report?.sections[index],
              (try? ChartData(chart, tables: section.tables)) != nil else { return }
        report?.sections[index].chart = chart
        if isSaved { await saveReport() }
    }

    func saveReport() async {
        guard let store, let report else { return }
        do { try await store.saveReport(report); isSaved = true; error = nil } catch { self.error = ReportError.notSaved.localizedDescription }
    }

    func delete(_ id: UUID) async {
        guard let store else { return }
        do { try await store.deleteReport(id) } catch { self.error = error.localizedDescription }
        await reload()
    }

    // MARK: Exporting

    func resetExport() { exportState = .ready }

    static func data(_ report: FinancialReport, _ format: ReportFormat, _ options: ReportExportOptions) -> Data? {
        let document = ReportDocument(report, options: options)
        return switch format {
        case .pdf: ReportPDF.data(document)
        case .xlsx: ReportWorkbook.data(document)
        case .csv: ReportCSV.data(document)
        case .markdown: Data(ReportMarkdown.string(document).utf8)
        }
    }

    func export(_ format: ReportFormat, _ options: ReportExportOptions) {
        guard let report else { return }
        guard let data = Self.data(report, format, options) else {
            exportState = .failed("The \(format.label) couldn’t be created. Your report is unchanged.")
            return
        }
        do { exportState = try save(ReportText.fileName(report.title, format), format, data).map { .saved($0.lastPathComponent) } ?? .canceled }
        catch { exportState = .failed("The file couldn’t be saved. \(error.localizedDescription) Your report is unchanged.") }
    }

    /// The system panel chooses the place and asks before replacing a file.
    static func saveWithPanel(_ name: String, _ format: ReportFormat, _ data: Data) throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        panel.message = "This file won’t be encrypted. Anyone who can open it can read it."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try data.write(to: url, options: .atomic)
        return url
    }
}
