import SwiftUI

/// The Growth odds screen’s state. Work runs away from the main thread and can be stopped. Nothing here changes holdings, balances or goals.
@MainActor @Observable
final class GrowthSession {
    private let store: any MarketHistoryStore
    private let toolbox: FinancialToolbox

    var request = GrowthRequest(amount: nil, date: nil)
    private(set) var history: StockHistory?
    private(set) var isLoaded = false
    private(set) var result: GrowthComparison?
    private(set) var error: GrowthError?
    private(set) var isRunning = false
    private(set) var wasStopped = false
    private var work: Task<GrowthComparison, Error>?
    private var runID = UUID()

    /// A file that was read but not saved yet.
    private(set) var preview: StockHistory?
    private(set) var fileError: String?

    private(set) var checks: [GrowthBacktest]?
    private(set) var isChecking = false
    private var checking: Task<[GrowthBacktest], Error>?

    init(store: any MarketHistoryStore = DatabaseManager.shared, toolbox: FinancialToolbox = .live) { self.store = store; self.toolbox = toolbox }

    var today: LedgerDay { LedgerDay(from: toolbox.clock(), in: toolbox.policy.calendar) }
    /// True when the boxes no longer match the result below them.
    var isOutdated: Bool { result.map { $0.request != request } ?? false }

    func load() async {
        do { history = try await toolbox.load().snapshot.portfolio.stockHistory } catch { self.error = GrowthError(error.localizedDescription) }
        isLoaded = true
    }

    /// A result for one set of accounts or holdings never stays up for another.
    func use(accountIDs: Set<UUID>?) {
        guard request.accountIDs != accountIDs else { return }
        request.accountIDs = accountIDs
        clear()
    }

    func clear() {
        stop()
        (result, error, wasStopped) = (nil, nil, false)
    }

    // MARK: Projecting

    func run() {
        clear()
        let id = UUID(), request = request, toolbox = toolbox
        runID = id
        isRunning = true
        let task = Task.detached(priority: .userInitiated) {
            let read = try await toolbox.load()
            try Task.checkCancellation()
            return try GrowthComparison.run(request, estimate: GrowthEstimate.read(read.snapshot, accountIDs: request.accountIDs, overrides: request.overrides, now: toolbox.clock(), policy: toolbox.policy))
        }
        work = task
        Task { [weak self] in
            let outcome = await task.result
            // A newer run, or Stop, has already replaced this one.
            guard let self, self.runID == id else { return }
            self.isRunning = false
            self.work = nil
            switch outcome {
            case .success(let value): self.result = value
            case .failure(is CancellationError): self.wasStopped = true
            case .failure(let problem): self.error = problem as? GrowthError ?? GrowthError(problem.localizedDescription)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        work?.cancel()
        work = nil
        runID = UUID()
        isRunning = false
        wasStopped = true
    }

    /// For tests: waits for the current run to settle.
    func settle() async { while isRunning || isChecking { try? await Task.sleep(for: .milliseconds(5)) } }

    // MARK: Stock history file

    func open(_ url: URL) {
        (preview, fileError) = (nil, nil)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 5_000_000 else { throw HistoryFileError("This file is too large to be a monthly history.") }
            preview = try StockHistoryFile.parse(Data(contentsOf: url), name: url.lastPathComponent, now: toolbox.clock())
        } catch { fileError = error.localizedDescription }
    }

    func cancelPreview() { preview = nil }

    func savePreview() async {
        guard let preview else { return }
        do { try await store.saveStockHistory(preview); self.preview = nil; await changedHistory() } catch { fileError = error.localizedDescription }
    }

    func removeHistory() async {
        do { try await store.removeStockHistory(); await changedHistory() } catch { fileError = error.localizedDescription }
    }

    private func changedHistory() async {
        checking?.cancel()
        (checks, fileError) = (nil, nil)
        clear()
        await load()
    }

    // MARK: Checking against the past

    func check() async {
        guard !isChecking, let returns = history?.returns else { return }
        isChecking = true
        defer { isChecking = false; checking = nil }
        let task = Task.detached(priority: .userInitiated) { try [5, 10, 20].compactMap { try GrowthBacktest.run(returns, years: $0) } }
        checking = task
        checks = try? await task.value
    }

    func stopChecking() { checking?.cancel() }
}
