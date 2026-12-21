import SwiftUI

@MainActor @Observable
final class AnalystSession {
    private static let preference = "analyst.selectedModel"
    private static let modePreference = "analyst.mode."
    private static let settingsPreference = "analyst.runtime."
    private let provider: any LocalModelProvider
    private let defaults: UserDefaults
    private let execute: SQLAnalystService.Execute
    private let store: (any ConversationStore)?
    private let clock: @Sendable () -> Date
    private let historyBudgetOverride: Int?
    private let executeReview: SQLAnalystService.Execute
    private let toolbox: FinancialToolbox?
    private let reviewGate: ReviewGate
    /// The one review waiting for an answer. It is kept in memory only.
    private(set) var pendingReview: (turnID: UUID, request: ReviewRequest)?

    private(set) var models: [String] = []
    private(set) var selectedModel: String
    private(set) var turnModel = ""
    private(set) var turnMode: AnalystMode = .balanced
    private(set) var refreshing = false
    private(set) var progress: AnalystProgress?
    private(set) var runtimeStatus: ModelRuntimeStatus = .unavailable
    private(set) var capabilities: ModelCapabilities = .unavailable
    private(set) var elapsed: Duration?
    private(set) var usageNotice = "Usage metrics unavailable until the local runtime reports them."

    private(set) var threads: [ConversationThread] = []
    private(set) var activeThreadID: UUID?
    private(set) var turns: [ConversationTurn] = []
    private(set) var currentLedgerRevision: Int64 = 1
    var searchQuery = ""
    var showThreadSidebar = true

    private var inMemoryThreads: [ConversationThread] = []
    private var inMemoryTurns: [UUID: [ConversationTurn]] = [:]
    private var deletedThreadIDs: Set<UUID> = []

    private var discoveryError: String?
    private var discovered = false
    private var activeRequest: UUID?
    private var activeTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var presentationBeforeRequest: (String, String, [[String: String]], Bool, [ConversationTurn], Bool)?

    init(
        provider: any LocalModelProvider = QwenClient(),
        defaults: UserDefaults = .standard,
        execute: @escaping SQLAnalystService.Execute = SQLAnalystService.readLedger,
        store: (any ConversationStore)? = DatabaseManager.shared,
        clock: @escaping @Sendable () -> Date = { Date() },
        historyBudgetOverride: Int? = nil,
        toolbox: FinancialToolbox? = nil,
        executeReview: @escaping SQLAnalystService.Execute = SQLAnalystService.readLedgerForReview
    ) {
        self.toolbox = toolbox
        self.executeReview = executeReview
        reviewGate = ReviewGate(clock: clock)
        self.provider = provider
        self.defaults = defaults
        self.execute = execute
        self.store = store
        self.clock = clock
        self.historyBudgetOverride = historyBudgetOverride
        let initialModel = defaults.string(forKey: Self.preference) ?? QwenClient.defaultModel
        selectedModel = initialModel
        mode = defaults.string(forKey: Self.modePreference + initialModel).flatMap(AnalystMode.init(rawValue:)) ?? .balanced
    }

    var activeThread: ConversationThread? {
        guard let activeThreadID else { return nil }
        return threads.first { $0.id == activeThreadID }
    }

    var modelNotice: String? {
        if refreshing || !discovered { return "Checking local models…" }
        if let discoveryError { return discoveryError }
        if models.isEmpty { return "No local models found. Install a model in Ollama, then refresh models." }
        if !models.contains(selectedModel) { return ModelError.unavailable(selectedModel).localizedDescription }
        return nil
    }

    func refreshModels() async {
        guard !refreshing, !working else { return }
        refreshing = true
        defer { refreshing = false; discovered = true }
        do {
            models = Array(Set(try await provider.installedModels().filter(QwenClient.isLocalName))).sorted()
            discoveryError = nil
            await refreshRuntimeStatus()
        } catch {
            models = []
            discoveryError = (error as? ModelError ?? .offline).localizedDescription
        }
    }

    func selectModel(_ name: String) {
        guard !working, !refreshing, models.contains(name) else { return }
        selectedModel = name
        defaults.set(name, forKey: Self.preference)
        mode = storedMode(for: name)
        Task { await self.refreshRuntimeStatus() }
    }

    var mode: AnalystMode {
        didSet {
            guard !working else { return }
            defaults.set(mode.rawValue, forKey: Self.modePreference + selectedModel)
        }
    }

    var settings: ModelRuntimeSettings {
        get { storedSettings(for: selectedModel, mode: mode) }
        set { saveSettings(newValue.validated(), for: selectedModel) }
    }

    var settingsNotice: String {
        capabilities.supportsStreaming ? "Streaming is available for this model." : "Streaming unavailable; structured responses are buffered and validated before display."
    }

    var memoryNotice: String? {
        guard case let .loaded(memoryBytes: bytes?) = runtimeStatus, bytes >= 8_000_000_000 else { return nil }
        return "This model is using substantial local memory. If the Mac is under pressure, stop the request or choose a smaller model."
    }

    private func storedMode(for model: String) -> AnalystMode {
        defaults.string(forKey: Self.modePreference + model).flatMap(AnalystMode.init(rawValue:)) ?? .balanced
    }
    private func storedSettings(for model: String, mode: AnalystMode) -> ModelRuntimeSettings {
        guard let data = defaults.data(forKey: Self.settingsPreference + model),
              let stored = try? JSONDecoder().decode(ModelRuntimeSettings.self, from: data) else { return mode.defaults }
        return stored.validated()
    }
    private func saveSettings(_ value: ModelRuntimeSettings, for model: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: Self.settingsPreference + model)
    }

    func resetSettingsForMode() {
        var defaults = mode.defaults
        defaults.voicePreference = settings.voicePreference
        settings = defaults
    }

    func refreshRuntimeStatus() async {
        guard !selectedModel.isEmpty else { return }
        capabilities = await provider.capabilities(for: selectedModel)
        runtimeStatus = await provider.runtimeStatus(for: selectedModel)
    }

    // MARK: - Conversations & Persistence

    func loadConversations() async {
        await refreshLedgerRevision()
        await reloadThreads(selectingFirstIfNeeded: activeThreadID == nil)
    }

    func refreshLedgerRevision() async {
        guard let store else { return }
        if let revision = try? await store.fetchLedgerRevision() {
            currentLedgerRevision = revision
        }
    }

    func isTurnStale(_ turn: ConversationTurn) -> Bool {
        turn.isStale(currentRevision: currentLedgerRevision)
    }

    private func endReview() {
        reviewGate.end()
        pendingReview = nil
    }

    func newThread() {
        if working { stop() }
        endReview()
        activeThreadID = nil
        turns = []
        answer = ""
        sql = ""
        rows = []
        failed = false
        turnModel = ""
        elapsed = nil
    }

    func selectThread(_ id: UUID) async {
        guard !deletedThreadIDs.contains(id) else { return }
        if activeThreadID != id, working { stop() }
        if activeThreadID != id { endReview() }
        activeThreadID = id
        await refreshLedgerRevision()
        if let store, let loaded = try? await store.fetchConversationTurns(threadID: id) {
            turns = loaded
            inMemoryTurns[id] = loaded
        } else {
            turns = inMemoryTurns[id] ?? []
        }
        syncCurrentPresentationFromTurns()
    }

    func renameThread(_ id: UUID, to newTitle: String) async {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = threads.firstIndex(where: { $0.id == id }) {
            threads[index].title = trimmed
            threads[index].updatedAt = clock()
        }
        if let index = inMemoryThreads.firstIndex(where: { $0.id == id }) {
            inMemoryThreads[index].title = trimmed
            inMemoryThreads[index].updatedAt = clock()
        }
        if let store {
            try? await store.renameConversationThread(id: id, title: trimmed)
            await reloadThreads(selectingFirstIfNeeded: false)
        }
    }

    func deleteThread(_ id: UUID) async {
        deletedThreadIDs.insert(id)
        if activeThreadID == id {
            if working { stop() }
            endReview()
        }
        inMemoryThreads.removeAll { $0.id == id }
        inMemoryTurns.removeValue(forKey: id)
        threads.removeAll { $0.id == id }
        if let store {
            try? await store.deleteConversationThread(id: id)
        }
        if activeThreadID == id {
            if let next = threads.first {
                await selectThread(next.id)
            } else {
                newThread()
            }
        }
    }

    func searchThreads(_ query: String) async {
        searchQuery = query
        await reloadThreads(selectingFirstIfNeeded: false)
    }

    private func reloadThreads(selectingFirstIfNeeded: Bool) async {
        if let store, let fetched = try? await store.fetchConversationThreads(matching: searchQuery) {
            threads = fetched
            if fetched.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inMemoryThreads = []
                inMemoryTurns = [:]
            }
        } else {
            threads = filteredInMemoryThreads(matching: searchQuery)
        }
        if let currentID = activeThreadID,
           searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !threads.contains(where: { $0.id == currentID }) {
            newThread()
            return
        }
        if selectingFirstIfNeeded, let first = threads.first {
            await selectThread(first.id)
        } else if let currentID = activeThreadID, let loaded = try? await store?.fetchConversationTurns(threadID: currentID) {
            turns = loaded
            syncCurrentPresentationFromTurns()
        }
    }

    private func filteredInMemoryThreads(matching query: String) -> [ConversationThread] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = inMemoryThreads.sorted { $0.updatedAt > $1.updatedAt }
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter { thread in
            if thread.title.lowercased().contains(trimmed) { return true }
            let threadTurns = inMemoryTurns[thread.id] ?? []
            return threadTurns.contains {
                $0.question.lowercased().contains(trimmed) || $0.answer.lowercased().contains(trimmed)
            }
        }
    }

    private func syncCurrentPresentationFromTurns() {
        guard let last = turns.last else {
            answer = ""
            sql = ""
            rows = []
            failed = false
            turnModel = ""
            return
        }
        answer = last.answer
        sql = last.sql
        rows = last.rows
        failed = last.status == .failed
        turnModel = last.model
        turnMode = last.mode
    }

    // MARK: - Composer & Query Execution

    var question = ""
    private(set) var answer = ""
    private(set) var sql = ""
    private(set) var rows: [[String: String]] = []
    private(set) var startedAt: ContinuousClock.Instant?
    var working: Bool { startedAt != nil }
    private(set) var failed = false

    var canSubmit: Bool {
        !working && modelNotice == nil && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func beginAsk(clearDraftOnSuccess: Bool = false) {
        guard activeTask == nil else { return }
        activeTask = Task { [weak self] in await self?.ask(clearDraftOnSuccess: clearDraftOnSuccess) }
    }

    func ask(clearDraftOnSuccess: Bool = false) async {
        guard canSubmit else { return }
        let submittedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submittedQuestion.isEmpty else { return }
        await runTurn(
            questionText: submittedQuestion,
            retryTurnID: nil,
            clearDraftOnSuccess: clearDraftOnSuccess
        )
    }

    func beginRetryTurn(_ turnID: UUID) {
        guard activeTask == nil, !working, modelNotice == nil else { return }
        activeTask = Task { [weak self] in await self?.retryTurn(turnID) }
    }

    func retryTurn(_ turnID: UUID) async {
        guard !working, modelNotice == nil,
              let target = turns.first(where: { $0.id == turnID }) else { return }
        await runTurn(
            questionText: target.question,
            retryTurnID: turnID,
            clearDraftOnSuccess: false
        )
    }

    // MARK: - Full review consent

    func canDecideReview(for turn: ConversationTurn) -> Bool {
        pendingReview?.turnID == turn.id && !working
    }

    /// Runs the one review the user just approved. Only its button calls this.
    func approveReview() async {
        guard !working, modelNotice == nil, let pending = pendingReview,
              let turn = turns.first(where: { $0.id == pending.turnID }) else { return }
        endReview()
        do {
            let authorization = try reviewGate.approve(pending.request)
            await runTurn(questionText: turn.question, retryTurnID: turn.id, clearDraftOnSuccess: false, access: .review(authorization))
        } catch {
            await settleReview(turn, status: .cancelled, answer: "This request expired before you decided. Nothing was read. Choose Retry to be asked again.")
        }
    }

    func useOverviewInstead() async {
        guard !working, modelNotice == nil, let pending = pendingReview,
              let turn = turns.first(where: { $0.id == pending.turnID }) else { return }
        endReview()
        await runTurn(questionText: turn.question, retryTurnID: turn.id, clearDraftOnSuccess: false, access: .overviewOnly)
    }

    func cancelReview() async {
        guard !working, let pending = pendingReview,
              let turn = turns.first(where: { $0.id == pending.turnID }) else { return }
        endReview()
        await settleReview(turn, status: .cancelled, answer: "Review cancelled. No review was run.")
    }

    func beginReviewAction(_ action: @escaping @MainActor (AnalystSession) async -> Void) {
        guard activeTask == nil, !working else { return }
        activeTask = Task { [weak self] in
            guard let self else { return }
            await action(self)
        }
    }

    private func settleReview(_ turn: ConversationTurn, status: TurnStatus, answer text: String) async {
        // No request ran, so there is no request cleanup to do this.
        defer { activeTask = nil }
        guard let thread = activeThread, let index = turns.firstIndex(where: { $0.id == turn.id }) else { return }
        turns[index].status = status
        turns[index].answer = text
        turns[index].updatedAt = clock()
        answer = text
        let previous = turns.last(where: { $0.status == .completed || $0.status == .clarification })?.scope
        try? await persistTurn(turns[index], thread: thread, scope: previous, updatedAt: turns[index].updatedAt)
    }

    private func runTurn(
        questionText: String,
        retryTurnID: UUID?,
        clearDraftOnSuccess: Bool,
        access: AnalystAccess = .ordinary
    ) async {
        // A new question or a retry never inherits an earlier approval.
        pendingReview = nil
        if case .review = access {} else { reviewGate.end() }
        idleUnloadTask?.cancel(); idleUnloadTask = nil

        let request = UUID()
        activeRequest = request
        turnModel = selectedModel
        turnMode = mode
        let requestSettings = settings

        let createdNewThread: Bool
        let targetThread: ConversationThread
        if let existing = activeThread {
            targetThread = existing
            createdNewThread = false
        } else {
            let now = clock()
            let fresh = ConversationThread(
                id: UUID(),
                title: ConversationThread.defaultTitle(from: questionText),
                createdAt: now,
                updatedAt: now,
                scope: nil,
                lastTurnPreview: questionText,
                turnCount: 0
            )
            targetThread = fresh
            createdNewThread = true
            activeThreadID = fresh.id
            inMemoryThreads.insert(fresh, at: 0)
            inMemoryTurns[fresh.id] = []
            threads = filteredInMemoryThreads(matching: searchQuery)
        }

        let priorTurns: [ConversationTurn]
        let priorScope: ConversationScope?
        if let retryTurnID, let index = turns.firstIndex(where: { $0.id == retryTurnID }) {
            priorTurns = Array(turns[..<index])
            priorScope = priorTurns.last(where: { $0.status == .completed || $0.status == .clarification })?.scope
        } else {
            priorTurns = turns
            priorScope = targetThread.scope
        }

        presentationBeforeRequest = (answer, sql, rows, failed, turns, createdNewThread)
        startedAt = .now
        failed = false
        progress = .generatingQuery
        rows = []
        sql = ""
        answer = ""
        let continuousClock = ContinuousClock(); let start = continuousClock.now
        defer {
            if case .review(let authorization) = access { authorization.end() }
            if activeRequest == request {
                elapsed = start.duration(to: continuousClock.now)
                startedAt = nil
                progress = nil
                activeRequest = nil
                activeTask = nil
                scheduleIdleUnload(model: turnModel, after: requestSettings.idleUnloadSeconds)
            }
        }

        await refreshLedgerRevision()
        guard activeRequest == request, !Task.isCancelled else { return }
        // A ledger change while the model works must leave this answer marked stale.
        let answeredRevision = currentLedgerRevision

        let budget = historyBudgetOverride ?? ConversationContextBuilder.defaultHistoryBudget(contextTokens: requestSettings.contextTokens)
        let promptContext = ConversationContextBuilder.build(
            question: questionText,
            turns: priorTurns,
            priorScope: priorScope,
            historyBudgetCharacters: budget,
            now: resolverNow
        )

        let service = SQLAnalystService(provider: provider, model: turnModel, settings: requestSettings, mode: turnMode,
                                        toolbox: toolbox, execute: execute, executeReview: executeReview)

        do {
            let output = try await service.answerTurn(question: questionText, context: promptContext, access: access) { [weak self] update in
                await self?.record(progress: update, for: request)
            }
            guard activeRequest == request,
                  !Task.isCancelled,
                  !deletedThreadIDs.contains(targetThread.id),
                  activeThreadID == targetThread.id else { return }

            await refreshLedgerRevision()
            let now = clock()
            let duration = start.duration(to: continuousClock.now)
            let elapsedMs = Int(duration.components.seconds * 1000) + Int(duration.components.attoseconds / 1_000_000_000_000_000)

            let updatedTurn: ConversationTurn
            if let retryTurnID, let existingIndex = turns.firstIndex(where: { $0.id == retryTurnID }) {
                var edited = turns[existingIndex]
                edited.answer = output.answer
                edited.status = output.status
                edited.model = turnModel
                edited.mode = turnMode
                edited.sql = output.sql
                edited.rows = output.rows
                edited.truncated = output.truncated
                edited.scope = output.resolvedScope
                edited.ledgerRevision = output.ledgerRevision ?? answeredRevision
                edited.evidence = output.evidence
                edited.elapsedMilliseconds = elapsedMs
                edited.updatedAt = now
                turns[existingIndex] = edited
                updatedTurn = edited
            } else {
                let nextSequence = (turns.map(\.sequence).max() ?? -1) + 1
                let freshTurn = ConversationTurn(
                    id: UUID(),
                    threadID: targetThread.id,
                    sequence: nextSequence,
                    question: questionText,
                    answer: output.answer,
                    status: output.status,
                    model: turnModel,
                    mode: turnMode,
                    sql: output.sql,
                    rows: output.rows,
                    truncated: output.truncated,
                    scope: output.resolvedScope,
                    ledgerRevision: output.ledgerRevision ?? answeredRevision,
                    elapsedMilliseconds: elapsedMs,
                    createdAt: now,
                    updatedAt: now,
                    evidence: output.evidence
                )
                turns.append(freshTurn)
                updatedTurn = freshTurn
            }

            pendingReview = output.reviewRequest.map { (updatedTurn.id, $0) }

            // Retrying an older turn must not replace the scope of the latest one.
            try? await persistTurn(updatedTurn, thread: targetThread, scope: turns.last?.scope, updatedAt: now)
            guard activeRequest == request,
                  !Task.isCancelled,
                  !deletedThreadIDs.contains(targetThread.id),
                  activeThreadID == targetThread.id else { return }

            sql = updatedTurn.sql
            rows = updatedTurn.rows
            answer = updatedTurn.answer
            failed = false
            if clearDraftOnSuccess { question = "" }
            await refreshRuntimeStatus()
        } catch is CancellationError {
            guard activeRequest == request else { return }
            restorePreviousPresentation(activeThreadID: targetThread.id)
        } catch {
            guard activeRequest == request,
                  !deletedThreadIDs.contains(targetThread.id),
                  activeThreadID == targetThread.id else { return }
            let failureMessage = "Unable to answer: \(error.localizedDescription)"
            let now = clock()
            let failedTurn: ConversationTurn
            if let retryTurnID, let existingIndex = turns.firstIndex(where: { $0.id == retryTurnID }) {
                var edited = turns[existingIndex]
                edited.answer = failureMessage
                edited.status = .failed
                edited.model = turnModel
                edited.mode = turnMode
                edited.sql = ""
                edited.rows = []
                edited.truncated = false
                edited.evidence = []
                edited.ledgerRevision = answeredRevision
                edited.updatedAt = now
                turns[existingIndex] = edited
                failedTurn = edited
            } else {
                let nextSequence = (turns.map(\.sequence).max() ?? -1) + 1
                let created = ConversationTurn(
                    id: UUID(),
                    threadID: targetThread.id,
                    sequence: nextSequence,
                    question: questionText,
                    answer: failureMessage,
                    status: .failed,
                    model: turnModel,
                    mode: turnMode,
                    sql: "",
                    rows: [],
                    truncated: false,
                    scope: targetThread.scope,
                    ledgerRevision: answeredRevision,
                    elapsedMilliseconds: nil,
                    createdAt: now,
                    updatedAt: now
                )
                turns.append(created)
                failedTurn = created
            }
            try? await persistTurn(failedTurn, thread: targetThread, scope: targetThread.scope, updatedAt: now)
            failed = true
            sql = ""
            rows = []
            answer = failureMessage
        }
    }

    /// “This month” in chat must be the dashboard's month, even late in the evening.
    private var resolverNow: Date {
        guard let toolbox else { return clock() }
        return LedgerDay(from: toolbox.clock(), in: toolbox.policy.calendar).startOfDay(in: LedgerCalendar.gmt)
    }

    private func persistTurn(
        _ turn: ConversationTurn,
        thread: ConversationThread,
        scope: ConversationScope?,
        updatedAt: Date
    ) async throws {
        var updatedThread = thread
        updatedThread.updatedAt = updatedAt
        updatedThread.scope = scope
        updatedThread.lastTurnPreview = turn.question
        updatedThread.turnCount = turns.count

        if let idx = inMemoryThreads.firstIndex(where: { $0.id == thread.id }) {
            inMemoryThreads[idx] = updatedThread
        } else {
            inMemoryThreads.insert(updatedThread, at: 0)
        }
        inMemoryTurns[thread.id] = turns

        if let store {
            try await store.saveConversationThread(updatedThread)
            try await store.saveConversationTurn(turn)
            threads = (try? await store.fetchConversationThreads(matching: searchQuery)) ?? filteredInMemoryThreads(matching: searchQuery)
        } else {
            threads = filteredInMemoryThreads(matching: searchQuery)
        }
    }

    func stop() {
        guard let request = activeRequest else { return }
        let currentID = activeThreadID
        endReview()
        activeRequest = nil
        activeTask?.cancel(); activeTask = nil
        startedAt = nil
        progress = nil
        elapsed = nil
        restorePreviousPresentation(activeThreadID: currentID)
        // The request token above also rejects a provider that ignores cancellation.
        _ = request
    }

    private func record(progress: AnalystProgress, for request: UUID) {
        guard activeRequest == request else { return }
        self.progress = progress
    }

    private func restorePreviousPresentation(activeThreadID currentID: UUID?) {
        if let prior = presentationBeforeRequest {
            answer = prior.0
            sql = prior.1
            rows = prior.2
            failed = prior.3
            turns = prior.4
            if prior.5, let currentID, prior.4.isEmpty {
                self.activeThreadID = nil
                inMemoryThreads.removeAll { $0.id == currentID }
                inMemoryTurns.removeValue(forKey: currentID)
                threads.removeAll { $0.id == currentID }
            }
        }
        presentationBeforeRequest = nil
    }

    private func scheduleIdleUnload(model: String, after seconds: TimeInterval) {
        guard seconds > 0, capabilities.supportsUnload else { return }
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self, provider] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            await provider.unload(model: model)
            await self?.refreshRuntimeStatus()
        }
    }
}

struct AnalystChatView: View {
    @Bindable var session: AnalystSession
    @FocusState private var typing: Bool
    @State private var renamingThread: ConversationThread?
    @State private var renameDraft = ""
    @State private var showThreadsSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let examples = [
        "How much did I spend this month?",
        "Why did my spending go up from last month?",
        "Which merchants did I spend the most with in the past 30 days?",
        "What is the balance of each account?"
    ]

    var body: some View {
        GeometryReader { proxy in
            let isNarrow = proxy.size.width < 740
            HStack(spacing: 0) {
                if !isNarrow && session.showThreadSidebar {
                    threadsSidebar
                        .frame(width: 235)
                    Divider()
                }
                mainThreadPane(isNarrow: isNarrow)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .sheet(isPresented: $showThreadsSheet) {
                NavigationStack {
                    threadsSidebar
                        .frame(minWidth: 320, minHeight: 420)
                        .navigationTitle("Conversations")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showThreadsSheet = false }
                            }
                        }
                }
            }
        }
        .sheet(item: $renamingThread) { thread in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename conversation").font(.headline)
                TextField("Conversation title", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { renamingThread = nil }
                    Button("Save") {
                        let title = renameDraft
                        renamingThread = nil
                        Task { await session.renameThread(thread.id, to: title) }
                    }
                    .buttonStyle(ShepherdActionStyle())
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
        .task {
            await session.loadConversations()
            await session.refreshModels()
        }
    }

    private func mainThreadPane(isNarrow: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                threadToolbar(isNarrow: isNarrow)
                    .padding(.bottom, 16)
                header
                composer
                if !session.turns.isEmpty {
                    turnsList.padding(.top, 20)
                } else if !session.answer.isEmpty {
                    legacySingleResult.padding(.top, 20)
                } else if !session.working {
                    suggestions.padding(.top, 28)
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, isNarrow ? 20 : 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func threadToolbar(isNarrow: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                if isNarrow {
                    showThreadsSheet = true
                } else {
                    session.showThreadSidebar.toggle()
                }
            } label: {
                Label(
                    isNarrow ? "Conversations" : (session.showThreadSidebar ? "Hide conversations" : "Conversations"),
                    systemImage: "sidebar.left"
                )
            }
            .accessibilityLabel("Toggle conversations list")

            if let thread = session.activeThread {
                Text(thread.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ShepherdPalette.secondary)
                    .lineLimit(1)
                Button("Rename", systemImage: "pencil") {
                    renameDraft = thread.title
                    renamingThread = thread
                }
                .labelStyle(.iconOnly)
                .help("Rename conversation")
            }

            Spacer()

            if let lastTurn = session.turns.last {
                Button("Retry", systemImage: "arrow.clockwise") {
                    session.beginRetryTurn(lastTurn.id)
                }
                .disabled(session.working || session.modelNotice != nil)
            }

            Button("New chat", systemImage: "square.and.pencil") {
                session.newThread()
                typing = true
            }
            .disabled(session.working)
        }
        .font(.subheadline)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Ask Shepherd")
                    .font(.system(size: 32, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Text("Ask about your spending, balances or investments. Shepherd does the math, and conversations stay encrypted on this Mac.")
                    .foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 24)
            Spacer(minLength: 0)
            ShepherdArtwork.analyst.resizable().scaledToFit()
                .frame(width: 185)
                .padding(.trailing, 12)
                .offset(y: 5)
                .accessibilityHidden(true)
        }
        .zIndex(1)
    }

    private var threadsSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conversations").font(.headline)
                Spacer()
                Button("New chat", systemImage: "plus") {
                    session.newThread()
                    showThreadsSheet = false
                }
                .labelStyle(.iconOnly)
                .help("New chat")
            }
            TextField("Search conversations", text: Binding(
                get: { session.searchQuery },
                set: { value in Task { await session.searchThreads(value) } }
            ))
            .textFieldStyle(.roundedBorder)

            if session.threads.isEmpty {
                Text(session.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "No saved conversations yet."
                     : "No matching conversations.")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .padding(.top, 8)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(session.threads) { thread in
                            let selected = session.activeThreadID == thread.id
                            HStack(spacing: 6) {
                                Button {
                                    showThreadsSheet = false
                                    Task { await session.selectThread(thread.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(thread.title)
                                            .font(.subheadline.weight(selected ? .semibold : .regular))
                                            .lineLimit(1)
                                        Text(thread.updatedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                                            .font(.caption2)
                                            .foregroundStyle(ShepherdPalette.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    Button("Rename") {
                                        renameDraft = thread.title
                                        renamingThread = thread
                                    }
                                    Button("Delete", role: .destructive) {
                                        Task { await session.deleteThread(thread.id) }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .foregroundStyle(ShepherdPalette.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .frame(width: 22)
                                .accessibilityLabel("Actions for \(thread.title)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                selected ? ShepherdPalette.accent.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(ShepherdPalette.canvas)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Local model", selection: Binding(get: { session.selectedModel }, set: session.selectModel)) {
                    if !session.models.contains(session.selectedModel) {
                        Text(session.selectedModel).tag(session.selectedModel).disabled(true)
                    }
                    ForEach(session.models, id: \.self) { name in Text(name).tag(name) }
                }
                .disabled(session.working || session.refreshing || session.models.isEmpty)
                Picker("Analysis mode", selection: $session.mode) {
                    ForEach(AnalystMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .disabled(session.working)
                Button("Refresh models", systemImage: "arrow.clockwise") {
                    Task { await session.refreshModels() }
                }
                .disabled(session.working || session.refreshing)
            }
            if let notice = session.modelNotice {
                Text(notice).font(.callout).foregroundStyle(ShepherdPalette.secondary)
            }
            if let warning = session.memoryNotice {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            DisclosureGroup("Runtime controls and diagnostics") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow { Text("Status"); Text(session.runtimeStatus.label).foregroundStyle(ShepherdPalette.secondary) }
                    GridRow { Text("Tool budget"); Text("\(session.mode.defaultToolBudget) read steps maximum").foregroundStyle(ShepherdPalette.secondary) }
                    GridRow { Text("Usage"); Text(session.usageNotice).foregroundStyle(ShepherdPalette.secondary) }
                    if let elapsed = session.elapsed {
                        GridRow { Text("Last request"); Text(elapsed.formatted(.units(allowed: [.seconds, .milliseconds]))).monospacedDigit().foregroundStyle(ShepherdPalette.secondary) }
                    }
                }
                .font(.caption)
                HStack {
                    TextField("Context tokens", value: Binding(get: { session.settings.contextTokens }, set: { var value = session.settings; value.contextTokens = $0; session.settings = value }), format: .number)
                    TextField("Timeout (seconds)", value: Binding(get: { Int(session.settings.timeoutSeconds) }, set: { var value = session.settings; value.timeoutSeconds = TimeInterval($0); session.settings = value }), format: .number)
                    TextField("Unload after (seconds)", value: Binding(get: { Int(session.settings.idleUnloadSeconds) }, set: { var value = session.settings; value.idleUnloadSeconds = TimeInterval($0); session.settings = value }), format: .number)
                }
                .textFieldStyle(.roundedBorder)
                .disabled(session.working)
                TextField("Answer voice preference", text: Binding(get: { session.settings.voicePreference }, set: { var value = session.settings; value.voicePreference = $0; session.settings = value }))
                    .textFieldStyle(.roundedBorder)
                    .disabled(session.working)
                HStack {
                    Text(session.settingsNotice).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                    Spacer()
                    Button("Use \(session.mode.rawValue) defaults") { session.resetSettingsForMode() }
                        .font(.caption)
                        .disabled(session.working)
                }
            }
            .accessibilityLabel("Runtime controls and diagnostics")
            TextField("What would you like to know?", text: $session.question, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(3...7)
                .focused($typing)
                .disabled(session.working)
            HStack(spacing: 8) {
                Label(session.progress?.label ?? "Read-only", systemImage: "lock")
                    .font(.subheadline)
                    .foregroundStyle(ShepherdPalette.secondary)
                Spacer()
                if let start = session.startedAt {
                    if !reduceMotion {
                        ShepherdFetch(start: start)
                            .frame(width: 150, height: 35)
                            .accessibilityHidden(true)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let elapsed = start.duration(to: .now)
                        Label(elapsed.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))),
                              systemImage: "clock")
                            .monospacedDigit()
                            .accessibilityLabel("Elapsed time")
                            .accessibilityValue(elapsed.formatted(.units(allowed: [.minutes, .seconds])))
                    }
                    Button("Stop", systemImage: "stop.fill") { session.stop() }
                        .accessibilityHint("Cancels the local model request and keeps your question")
                } else {
                    Button("Ask", systemImage: "arrow.up") { session.beginAsk(clearDraftOnSuccess: true) }
                        .disabled(!session.canSubmit)
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(ShepherdActionStyle())
                }
            }
        }
        .shepherdPanel()
        .overlay {
            if typing {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(ShepherdPalette.accent, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Try a question").font(.headline)
            ForEach(examples, id: \.self) { example in
                Button {
                    session.question = example
                    typing = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.left").foregroundStyle(ShepherdPalette.accent)
                        Text(example).multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
    }

    private var turnsList: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(session.turns) { turn in
                turnCard(turn)
            }
        }
    }

    private func turnCard(_ turn: ConversationTurn) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(turn.question)
                        .font(.headline)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Text("\(turnStatusTitle(turn)) · \(turn.model) · \(turn.mode.rawValue)")
                            .font(.caption)
                            .foregroundStyle(ShepherdPalette.secondary)
                        Text(turn.updatedAt, format: .dateTime.hour().minute())
                            .font(.caption)
                            .foregroundStyle(ShepherdPalette.secondary)
                    }
                }
                Spacer()
                Button("Retry", systemImage: "arrow.clockwise") {
                    session.beginRetryTurn(turn.id)
                }
                .font(.caption)
                .disabled(session.working || session.modelNotice != nil)
            }

            if session.isTurnStale(turn) {
                Label("Ledger updated since this answer — results may be stale. Retry to refresh.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if turn.status == .reviewRequired {
                reviewRequest(turn)
            } else {
                Text(turn.answer)
                    .textSelection(.enabled)
            }

            if !turn.evidence.isEmpty {
                Divider()
                ToolEvidenceView(evidence: turn.evidence)
            } else if turn.status == .completed, !turn.sql.isEmpty {
                Label("Custom read. This total may differ from your dashboard.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
            }

            if !turn.rows.isEmpty {
                Divider()
                DisclosureGroup(turn.truncated ? "View data (\(turn.rows.count) · partial)" : "View data (\(turn.rows.count))") {
                    if turn.evidence.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(turn.rows.indices, id: \.self) { index in
                                let row = turn.rows[index]
                                Text(row.keys.sorted().map { "\($0): \(row[$0] ?? "")" }.joined(separator: ", "))
                                    .font(.callout)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.top, 8)
                    } else {
                        ToolRowsView(rows: turn.rows).padding(.top, 8)
                    }
                }
            }
            if !turn.sql.isEmpty {
                Divider()
                DisclosureGroup("View SQL") {
                    Text(turn.sql).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }

    @ViewBuilder
    private func reviewRequest(_ turn: ConversationTurn) -> some View {
        if let pending = session.pendingReview, pending.turnID == turn.id {
            ReviewRequestView(
                request: pending.request,
                disabled: !session.canDecideReview(for: turn),
                needsModel: session.modelNotice != nil,
                approve: { session.beginReviewAction { await $0.approveReview() } },
                overview: { session.beginReviewAction { await $0.useOverviewInstead() } },
                cancel: { session.beginReviewAction { await $0.cancelReview() } }
            )
        } else {
            Text("This question needed a full review, and that request has ended. Choose Retry to be asked again.")
                .textSelection(.enabled)
        }
    }

    private func turnStatusTitle(_ turn: ConversationTurn) -> String {
        switch turn.status {
        case .completed: turn.evidence.isEmpty ? "Answer" : "Calculated by Shepherd"
        case .clarification: "Clarification needed"
        case .failed: "Couldn’t answer"
        case .cancelled: "Cancelled"
        case .reviewRequired: "Needs your approval"
        }
    }

    private var legacySingleResult: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.failed ? "Query failed" : "Answer").font(.title2.weight(.semibold))
            Text("Model · \(session.turnModel)").font(.subheadline).foregroundStyle(ShepherdPalette.secondary)
            Text(session.answer).textSelection(.enabled)
            if !session.rows.isEmpty {
                Divider()
                DisclosureGroup("View data (\(session.rows.count))") {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(session.rows.indices, id: \.self) { index in
                            let row = session.rows[index]
                            Text(row.keys.sorted().map { "\($0): \(row[$0] ?? "")" }.joined(separator: ", "))
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            if !session.sql.isEmpty {
                Divider()
                DisclosureGroup("View SQL") {
                    Text(session.sql).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }
}
