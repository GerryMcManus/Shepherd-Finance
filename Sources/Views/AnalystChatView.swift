import SwiftUI

@MainActor @Observable
final class AnalystSession {
    private static let preference = "analyst.selectedModel"
    private static let modePreference = "analyst.mode."
    private static let settingsPreference = "analyst.runtime."
    private static let briefPreference = "analyst.briefAnswers"
    private let provider: any LocalModelProvider
    private let defaults: UserDefaults
    private let execute: SQLAnalystService.Execute
    private let store: (any ConversationStore)?
    private let clock: @Sendable () -> Date
    private let historyBudgetOverride: Int?
    private let executeReview: SQLAnalystService.Execute
    private let executeInvestigation: InvestigationCoordinator.Query
    private let toolbox: FinancialToolbox?
    private let reviewGate: ReviewGate
    private let changes: (any ChangeStore)?
    private let goalStore: (any GoalStore)?
    private(set) var currentGoalsRevision: Int64?
    /// Goals suggested in this thread, as they are saved now, and what the form needs to show accounts.
    private(set) var suggestedGoals: [UUID: FinancialGoal] = [:]
    private(set) var goalAccounts: [Account] = []
    /// Previews and suggestions shown in this thread, as they are saved now.
    private(set) var proposals: [UUID: ChangeProposal] = [:]
    private(set) var memories: [ApprovedMemory] = []
    /// Why the last decision on a card did not go through, by proposal or memory.
    private(set) var changeErrors: [UUID: String] = [:]
    private(set) var memoryConflicts: Set<UUID> = []
    private(set) var deciding = false
    private(set) var currentMemoryRevision: Int64 = 0
    /// The one review waiting for an answer. It is kept in memory only.
    private(set) var pendingReview: (turnID: UUID, request: ReviewRequest)?

    private(set) var models: [String] = []
    private(set) var selectedModel: String
    private(set) var turnModel = ""
    private(set) var turnMode: AnalystMode = .balanced
    private(set) var refreshing = false
    private(set) var progress: AnalystProgress?
    /// The question being answered, shown in the thread before its turn is saved.
    private(set) var liveQuestion: String?
    /// The saved turn being answered again, if this is a retry or an approved review.
    private(set) var liveTurnID: UUID?
    private(set) var liveSteps: [AnalystProgress] = []
    /// Shepherd's calculated result, shown while the model's comment is still being checked.
    private(set) var liveResult: String?
    /// Verified findings from the running investigation. Stop keeps them.
    private var liveFindings: InvestigationDraft?
    private var liveThread: ConversationThread?
    /// Why Continue or an approval did not go through, by turn. The findings stay as they were.
    private(set) var investigationErrors: [UUID: String] = [:]
    private var submittedDraft: String?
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
        executeReview: @escaping SQLAnalystService.Execute = SQLAnalystService.readLedgerForReview,
        executeInvestigation: @escaping InvestigationCoordinator.Query = SQLAnalystService.readLedgerForInvestigation,
        changes: (any ChangeStore)? = nil,
        goals: (any GoalStore)? = nil
    ) {
        goalStore = goals
        self.changes = changes
        self.toolbox = toolbox
        self.executeReview = executeReview
        self.executeInvestigation = executeInvestigation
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
        briefAnswers = defaults.bool(forKey: Self.briefPreference)
    }

    var activeThread: ConversationThread? {
        guard let activeThreadID else { return nil }
        return threads.first { $0.id == activeThreadID }
    }

    var isCheckingModels: Bool { refreshing || !discovered }

    var modelNotice: String? {
        if isCheckingModels { return "Checking local models…" }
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

    /// Uses the app's own fixed sentences instead of a reply worded by the model. Applies to every model.
    var briefAnswers: Bool { didSet { defaults.set(briefAnswers, forKey: Self.briefPreference) } }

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
        if let toolbox, let revision = try? await toolbox.currentGoalsRevision() { currentGoalsRevision = revision }
    }

    func isTurnStale(_ turn: ConversationTurn) -> Bool {
        turn.isStale(currentRevision: currentLedgerRevision, goalsRevision: currentGoalsRevision) || usesChangedMemory(turn)
    }

    func usesChangedMemory(_ turn: ConversationTurn) -> Bool {
        turn.memoryRevision.map { $0 != currentMemoryRevision } ?? false
    }

    // MARK: - Changes & memories

    /// Reads what was decided, here or in Security, for the cards in this thread.
    func loadChanges() async {
        await loadGoals()
        guard let changes else { return }
        if let revision = try? await changes.memoryContext().revision { currentMemoryRevision = revision }
        memories = (try? await changes.fetchMemories()) ?? []
        let ids = Set(turns.compactMap(\.proposalID))
        let found = ids.isEmpty ? [] : (try? await changes.fetchProposals(ids: ids)) ?? []
        proposals = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func loadGoals() async {
        let ids = Set(turns.compactMap(\.goalID))
        guard let goalStore, !ids.isEmpty else { suggestedGoals = [:]; return }
        suggestedGoals = Dictionary(((try? await goalStore.fetchGoals(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let read = try? await toolbox?.load() { goalAccounts = read.snapshot.accounts }
    }

    /// Runs one decision the user just made about a goal. Only buttons on its card call this.
    private func decideGoal(_ id: UUID, _ action: (any GoalStore) async throws -> Void) async {
        guard let goalStore, !deciding else { return }
        deciding = true
        defer { deciding = false }
        changeErrors[id] = nil
        do { try await action(goalStore) } catch { changeErrors[id] = error.localizedDescription }
        await refreshLedgerRevision()
        await loadGoals()
    }

    func saveGoal(_ goal: FinancialGoal) async {
        guard let toolbox else { return }
        await decideGoal(goal.id) { store in
            let read = try await toolbox.load(), now = toolbox.clock(), today = LedgerDay(from: now, in: toolbox.policy.calendar)
            let problems = goal.problems(today: today)
            guard problems.isEmpty else { throw GoalError.invalid(problems) }
            _ = try await store.saveGoal(goal, standing: GoalStanding.read(goal, snapshot: read.snapshot, now: now, policy: toolbox.policy), today: today)
        }
    }
    func declineGoal(_ id: UUID) async { await decideGoal(id) { try await $0.declineGoal(id) } }

    func replacedRule(for proposal: ChangeProposal) -> ApprovedMemory? {
        guard case .category(let category?) = proposal.change, let merchant = proposal.selection?.merchant else { return nil }
        return ApprovedMemory(kind: .merchantCategory, merchant: merchant, category: category).conflicts(in: memories).first
    }

    /// Approved memories that came from this chat, shown before it is deleted.
    func memoriesFrom(thread id: UUID) async -> [ApprovedMemory] {
        guard let changes else { return [] }
        return ((try? await changes.fetchMemories()) ?? []).filter { $0.threadID == id && $0.status == .approved }
    }

    /// Runs one decision the user just made. Only buttons on a card call this.
    private func decide(_ id: UUID, _ action: (any ChangeStore) async throws -> Void) async {
        guard let changes, !deciding else { return }
        deciding = true
        defer { deciding = false }
        changeErrors[id] = nil; memoryConflicts.remove(id)
        do { try await action(changes) } catch {
            changeErrors[id] = error.localizedDescription
            if case MemoryError.conflict = error { memoryConflicts.insert(id) }
        }
        await refreshLedgerRevision()
        await loadChanges()
    }

    func applyChange(_ shown: ChangeProposal, group: CategoryGroup?, remember: Bool) async {
        await decide(shown.id) { _ = try await $0.applyProposal(shown, group: group, remember: remember) }
    }
    func declineChange(_ id: UUID) async { await decide(id) { try await $0.declineProposal(id) } }
    func undoChange(_ id: UUID) async { await decide(id) { _ = try await $0.undoProposal(id) } }
    func saveMemory(_ memory: ApprovedMemory, conflict: MemoryConflictChoice) async {
        await decide(memory.id) { try await $0.approveMemory(memory, conflict: conflict) }
    }
    func declineMemory(_ id: UUID) async { await decide(id) { try await $0.discardPending(proposal: nil, memory: id) } }

    /// Rebuilds a preview from the current ledger. The user still has to apply the new one.
    func updateChange(_ old: ChangeProposal) async {
        guard let toolbox else { return }
        await decide(old.id) { store in
            let plan = ChangePlanner(read: try await toolbox.load(), policy: toolbox.policy, now: toolbox.clock()).updated(old)
            switch plan {
            case .proposal(let next): try await store.replaceProposal(old.id, with: next)
            case .message(let text), .unclear(let text): throw CSVError.invalid(text)
            }
        }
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
        await loadChanges()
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

    func deleteThread(_ id: UUID, forgetting linked: [ApprovedMemory] = []) async {
        for memory in linked { try? await changes?.deleteMemory(memory.id) }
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
        // A new thread isn't saved until its first answer, so don't mistake it for a deleted one.
        if let currentID = activeThreadID, !working,
           searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !threads.contains(where: { $0.id == currentID }) {
            newThread()
            return
        }
        if selectingFirstIfNeeded, let first = threads.first {
            await selectThread(first.id)
        } else if let currentID = activeThreadID, let loaded = try? await store?.fetchConversationTurns(threadID: currentID) {
            turns = loaded
            await loadChanges()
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

    /// `clearDraftOnSuccess` empties the composer when the question is sent. Stopping puts the question back.
    func beginAsk(clearDraftOnSuccess: Bool = false) {
        guard activeTask == nil else { return }
        activeTask = Task { [weak self] in
            await self?.ask(clearDraftOnSuccess: clearDraftOnSuccess)
            self?.releaseFinishedTask()
        }
    }

    /// A request refused before it started has no cleanup of its own, and must not block the next one.
    private func releaseFinishedTask() {
        if !Task.isCancelled, !working { activeTask = nil }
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
        activeTask = Task { [weak self] in
            await self?.retryTurn(turnID)
            self?.releaseFinishedTask()
        }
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
        if pending.request.trigger == .step {
            do {
                let authorization = try reviewGate.approve(pending.request)
                await runTurn(questionText: turn.question, retryTurnID: turn.id, clearDraftOnSuccess: false,
                              access: .review(authorization), resuming: findings(of: turn))
            } catch {
                investigationErrors[turn.id] = "This request expired before you decided. Nothing more was read."
            }
            return
        }
        do {
            let authorization = try reviewGate.approve(pending.request)
            await runTurn(questionText: turn.question, retryTurnID: turn.id, clearDraftOnSuccess: false, access: .review(authorization))
        } catch {
            await settleReview(turn, status: .cancelled, answer: "This request expired before you decided. Nothing was read. Choose Retry to be asked again.")
        }
    }

    func useOverviewInstead() async {
        guard !working, modelNotice == nil, let pending = pendingReview, pending.request.trigger != .step,
              let turn = turns.first(where: { $0.id == pending.turnID }) else { return }
        endReview()
        await runTurn(questionText: turn.question, retryTurnID: turn.id, clearDraftOnSuccess: false, access: .overviewOnly)
    }

    func cancelReview() async {
        guard !working, let pending = pendingReview,
              let turn = turns.first(where: { $0.id == pending.turnID }) else { return }
        endReview()
        if pending.request.trigger == .step {
            await declineStep(turn, area: pending.request.scope.area)
            return
        }
        await settleReview(turn, status: .cancelled, answer: "Review cancelled. No review was run.")
    }

    /// Keeps the findings and records that the user said no.
    private func declineStep(_ turn: ConversationTurn, area: LedgerArea?) async {
        guard let thread = activeThread, let index = turns.firstIndex(where: { $0.id == turn.id }) else { return }
        turns[index].investigation?.stop = .declined
        turns[index].investigation?.declinedArea = area
        turns[index].truncated = false
        turns[index].updatedAt = clock()
        try? await persistTurn(turns[index], thread: thread, scope: turns.last?.scope, updatedAt: turns[index].updatedAt)
    }

    // MARK: - Investigations

    private func findings(of turn: ConversationTurn) -> InvestigationDraft? {
        turn.investigation.map { InvestigationDraft(record: $0, evidence: turn.evidence, revision: turn.ledgerRevision, scope: turn.scope ?? ConversationScope()) }
    }

    func canContinue(_ turn: ConversationTurn) -> Bool {
        turn.investigation?.canContinue == true && pendingReview?.turnID != turn.id && !isTurnStale(turn)
    }

    func beginContinuing(_ turnID: UUID) {
        guard activeTask == nil, !working, modelNotice == nil else { return }
        activeTask = Task { [weak self] in
            await self?.continueInvestigation(turnID)
            self?.releaseFinishedTask()
        }
    }

    /// Adds to the same answer with a fresh limit. Finished reads are not repeated.
    func continueInvestigation(_ turnID: UUID) async {
        guard !working, modelNotice == nil, let turn = turns.first(where: { $0.id == turnID }),
              canContinue(turn), let findings = findings(of: turn) else { return }
        await runTurn(questionText: turn.question, retryTurnID: turnID, clearDraftOnSuccess: false, resuming: findings)
    }

    func beginReviewAction(_ action: @escaping @MainActor (AnalystSession) async -> Void) {
        guard activeTask == nil, !working else { return }
        activeTask = Task { [weak self] in
            guard let self else { return }
            await action(self)
            releaseFinishedTask()
        }
    }

    private func settleReview(_ turn: ConversationTurn, status: TurnStatus, answer text: String) async {
        // No request ran, so there is no request cleanup to do this.
        defer { activeTask = nil }
        guard let thread = activeThread, let index = turns.firstIndex(where: { $0.id == turn.id }) else { return }
        turns[index].status = status
        turns[index].answer = text
        turns[index].wording = nil
        turns[index].updatedAt = clock()
        answer = text
        let previous = turns.last(where: { $0.status == .completed || $0.status == .clarification })?.scope
        try? await persistTurn(turns[index], thread: thread, scope: previous, updatedAt: turns[index].updatedAt)
    }

    private func runTurn(
        questionText: String,
        retryTurnID: UUID?,
        clearDraftOnSuccess: Bool,
        access: AnalystAccess = .ordinary,
        resuming: InvestigationDraft? = nil
    ) async {
        // A new question or a retry never inherits an earlier approval.
        pendingReview = nil
        if case .review = access {} else { reviewGate.end() }
        idleUnloadTask?.cancel(); idleUnloadTask = nil

        let request = UUID()
        activeRequest = request
        turnModel = selectedModel
        turnMode = mode
        liveQuestion = questionText
        liveTurnID = retryTurnID
        liveSteps = []
        liveResult = nil
        liveFindings = nil
        if let retryTurnID { investigationErrors[retryTurnID] = nil }
        submittedDraft = clearDraftOnSuccess ? question : nil
        if clearDraftOnSuccess { question = "" }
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

        liveThread = targetThread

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
                endLiveTurn()
                scheduleIdleUnload(model: turnModel, after: requestSettings.idleUnloadSeconds)
            }
        }

        await refreshLedgerRevision()
        guard activeRequest == request, !Task.isCancelled else { return }
        // A ledger change while the model works must leave this answer marked stale.
        let answeredRevision = currentLedgerRevision

        let budget = historyBudgetOverride ?? ConversationContextBuilder.defaultHistoryBudget(contextTokens: requestSettings.contextTokens)
        let memory = (try? await changes?.memoryContext()) ?? MemoryContext()
        guard activeRequest == request, !Task.isCancelled else { return }
        let promptContext = ConversationContextBuilder.build(
            question: questionText,
            turns: priorTurns,
            priorScope: priorScope,
            historyBudgetCharacters: budget,
            now: resolverNow,
            memoryRevision: memory.revision
        )

        let service = SQLAnalystService(provider: provider, model: turnModel, settings: requestSettings, mode: turnMode,
                                        toolbox: toolbox, memory: memory, offersChanges: changes != nil, offersGoals: goalStore != nil, briefAnswers: briefAnswers,
                                        execute: execute, executeReview: executeReview, executeInvestigation: executeInvestigation)

        do {
            let output = try await service.answerTurn(question: questionText, context: promptContext, access: access, resuming: resuming) { [weak self] update in
                await self?.record(progress: update, for: request)
            }
            guard activeRequest == request,
                  !Task.isCancelled,
                  !deletedThreadIDs.contains(targetThread.id),
                  activeThreadID == targetThread.id else { return }

            // Save the preview first, so a card never appears without a record behind it.
            var preview = output.proposal, suggestion = output.memory, goal = output.goal
            goal?.threadID = targetThread.id
            preview?.threadID = targetThread.id
            suggestion?.threadID = targetThread.id
            if let preview { try await changes?.saveProposal(preview) }
            if let suggestion { try await changes?.saveSuggestedMemory(suggestion) }
            if let goal { try await goalStore?.saveSuggestedGoal(goal) }
            if let retryTurnID, let old = turns.first(where: { $0.id == retryTurnID })?.goalID { try? await goalStore?.discardSuggestedGoal(old) }
            if let retryTurnID, let old = turns.first(where: { $0.id == retryTurnID }), old.proposalID != nil || old.memoryID != nil {
                try? await changes?.discardPending(proposal: old.proposalID, memory: old.memoryID)
            }
            guard activeRequest == request, !Task.isCancelled else {
                try? await changes?.discardPending(proposal: preview?.id, memory: suggestion?.id)
                if let goal { try? await goalStore?.discardSuggestedGoal(goal.id) }
                return
            }
            let memoryRevision = output.usedMemory ? memory.revision : nil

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
                edited.proposalID = preview?.id
                edited.memoryID = suggestion?.id
                edited.goalID = goal?.id
                edited.memoryRevision = memoryRevision
                edited.investigation = output.investigation
                edited.wording = output.wording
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
                    evidence: output.evidence,
                    proposalID: preview?.id,
                    memoryID: suggestion?.id,
                    memoryRevision: memoryRevision,
                    investigation: output.investigation,
                    wording: output.wording,
                    goalID: goal?.id
                )
                turns.append(freshTurn)
                updatedTurn = freshTurn
            }

            await loadChanges()
            guard activeRequest == request else { return }
            endLiveTurn()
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
            await refreshRuntimeStatus()
        } catch is CancellationError {
            guard activeRequest == request else { return }
            restoreDraft()
            restorePreviousPresentation(activeThreadID: targetThread.id)
        } catch {
            guard activeRequest == request,
                  !deletedThreadIDs.contains(targetThread.id),
                  activeThreadID == targetThread.id else { return }
            if resuming != nil, let retryTurnID {
                // The findings already shown are still good.
                investigationErrors[retryTurnID] = "Shepherd couldn’t continue. \(error.localizedDescription)"
                restorePreviousPresentation(activeThreadID: targetThread.id)
                return
            }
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
                edited.memoryRevision = nil
                edited.investigation = nil
                edited.wording = nil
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
            endLiveTurn()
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
        updatedAt: Date,
        allTurns: [ConversationTurn]? = nil
    ) async throws {
        // Stop saves in the background, when another thread may already be open.
        let turns = allTurns ?? self.turns
        guard !deletedThreadIDs.contains(thread.id) else { return }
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
        let kept = keepFindings()
        endReview()
        activeRequest = nil
        activeTask?.cancel(); activeTask = nil
        startedAt = nil
        progress = nil
        elapsed = nil
        if kept { presentationBeforeRequest = nil } else { restoreDraft() }
        endLiveTurn()
        if !kept { restorePreviousPresentation(activeThreadID: currentID) }
        // The request token above also rejects a provider that ignores cancellation.
        _ = request
    }

    /// Saves what a stopped investigation had already verified. False when there is nothing to keep.
    private func keepFindings() -> Bool {
        guard let liveFindings, let liveThread, let question = liveQuestion, activeThreadID == liveThread.id,
              !deletedThreadIDs.contains(liveThread.id) else { return false }
        let output = liveFindings.output, now = clock()
        let old = turns.firstIndex { $0.id == liveTurnID }
        var turn = old.map { turns[$0] } ?? ConversationTurn(
            id: UUID(), threadID: liveThread.id, sequence: (turns.map(\.sequence).max() ?? -1) + 1, question: question, answer: "", status: .completed,
            model: turnModel, mode: turnMode, sql: "", rows: [], truncated: true, scope: nil, ledgerRevision: 0, createdAt: now, updatedAt: now)
        turn.answer = output.answer; turn.status = output.status; turn.model = turnModel; turn.mode = turnMode
        turn.sql = ""; turn.rows = []; turn.truncated = output.truncated; turn.scope = output.resolvedScope
        turn.evidence = output.evidence; turn.ledgerRevision = liveFindings.revision; turn.investigation = output.investigation
        turn.memoryRevision = nil; turn.wording = nil; turn.updatedAt = now
        turn.elapsedMilliseconds = startedAt.map { Int($0.duration(to: .now) / .milliseconds(1)) }
        if let old { turns[old] = turn } else { turns.append(turn) }
        (answer, sql, rows, failed) = (turn.answer, "", [], false)
        inMemoryTurns[liveThread.id] = turns
        let saved = turns
        Task { try? await persistTurn(turn, thread: liveThread, scope: saved.last?.scope, updatedAt: now, allTurns: saved) }
        return true
    }

    private func record(progress: AnalystProgress, for request: UUID) {
        guard activeRequest == request else { return }
        if case .investigated(let findings) = progress { liveFindings = findings; return }
        if liveSteps.last == .choosingStep { liveSteps.removeLast() }
        if case .calculated(let result) = progress { liveResult = result; return }
        self.progress = progress
        if case .reviewing = progress, case .reviewing? = liveSteps.last { liveSteps.removeLast() }
        if liveSteps.last != progress { liveSteps.append(progress) }
    }

    private func endLiveTurn() {
        liveQuestion = nil
        liveTurnID = nil
        liveSteps = []
        liveResult = nil
        liveFindings = nil
        liveThread = nil
        submittedDraft = nil
    }

    /// Puts a stopped question back unless the user has already started another one.
    private func restoreDraft() {
        if let submittedDraft, question.isEmpty { question = submittedDraft }
        submittedDraft = nil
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
    /// Called after a card changes the ledger, so the other screens show it.
    var ledgerChanged: () async -> Void = {}
    var reports: ReportSession?
    @State private var deletingThread: (thread: ConversationThread, memories: [ApprovedMemory])?
    @FocusState private var typing: Bool
    @State private var renamingThread: ConversationThread?
    @State private var renameDraft = ""
    @State private var showThreadsSheet = false
    @State private var showSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let liveID = "live-turn"
    private static let columnWidth: CGFloat = 740

    private let examples = [
        "How am I doing this month?",
        "Why did my spending go up from last month?",
        "Which month did I spend the most this year?",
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
                threadPane(isNarrow: isNarrow)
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
        .confirmationDialog(
            "Delete this conversation?", isPresented: Binding(get: { deletingThread != nil }, set: { if !$0 { deletingThread = nil } }), presenting: deletingThread
        ) { item in
            Button("Delete chat and memories", role: .destructive) { Task { await session.deleteThread(item.thread.id, forgetting: item.memories) } }
            Button("Delete chat, keep memories", role: .destructive) { Task { await session.deleteThread(item.thread.id) } }
        } message: { item in
            Text("These saved memories came from it: \(item.memories.map { "“\($0.summary)”" }.joined(separator: ", "))")
        }
        .sheet(isPresented: Binding(get: { reports?.isShowing ?? false }, set: { if !$0 { reports?.close() } })) {
            if let reports { ReportsSheet(session: reports) }
        }
        .task {
            typing = true
            await session.loadConversations()
            await session.refreshModels()
        }
    }

    // MARK: Thread

    private var isEmpty: Bool { session.turns.isEmpty && session.liveQuestion == nil }

    private func threadPane(isNarrow: Bool) -> some View {
        let gutter: CGFloat = isNarrow ? 20 : 32
        return VStack(spacing: 0) {
            threadToolbar(isNarrow: isNarrow)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            if isEmpty {
                ScrollView {
                    welcome
                        .frame(maxWidth: Self.columnWidth)
                        .padding(.horizontal, gutter)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center)
            } else {
                messages(gutter: gutter)
            }
            VStack(spacing: 8) {
                notices
                composer
                Text("Answers use only what is recorded in Shepherd. Conversations stay encrypted on this Mac.")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: Self.columnWidth)
            .padding(.horizontal, gutter)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
    }

    private func messages(gutter: CGFloat) -> some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(session.turns) { turn in
                        Group {
                            if session.liveTurnID == turn.id {
                                liveTurn(turn.question)
                            } else {
                                savedTurn(turn)
                            }
                        }
                        .id(turn.id)
                    }
                    if let question = session.liveQuestion, session.liveTurnID == nil {
                        liveTurn(question).id(Self.liveID)
                    }
                }
                .frame(maxWidth: Self.columnWidth)
                .padding(.horizontal, gutter)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            // The newest question goes to the top, so a long answer starts where reading starts.
            .onChange(of: session.turns.last?.id, initial: true) { _, id in
                if let id, session.liveQuestion == nil { scroll(scroller, to: id, animated: false) }
            }
            .onChange(of: LiveState(session), initial: true) { _, live in
                if live.asking { scroll(scroller, to: Self.liveID, animated: true) }
            }
        }
    }

    private struct LiveState: Equatable {
        let asking: Bool
        let steps: Int
        let hasResult: Bool

        @MainActor init(_ session: AnalystSession) {
            asking = session.liveQuestion != nil && session.liveTurnID == nil
            steps = session.liveSteps.count
            hasResult = session.liveResult != nil
        }
    }

    private func scroll(_ scroller: ScrollViewProxy, to id: some Hashable & Sendable, animated: Bool) {
        // Wait for the new row to be laid out.
        Task { @MainActor in
            if animated, !reduceMotion {
                withAnimation(.easeOut(duration: 0.25)) { scroller.scrollTo(id, anchor: .top) }
            } else {
                scroller.scrollTo(id, anchor: .top)
            }
        }
    }

    private func savedTurn(_ turn: ConversationTurn) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            QuestionBubble(text: turn.question)
            ReplyRow {
                AnswerView(
                    turn: turn,
                    isStale: session.isTurnStale(turn),
                    canRetry: !session.working && session.modelNotice == nil,
                    retry: { session.beginRetryTurn(turn.id) },
                    memoryChanged: session.usesChangedMemory(turn),
                    continueReading: session.canContinue(turn) ? { session.beginContinuing(turn.id) } : nil,
                    investigationError: session.investigationErrors[turn.id],
                    openReport: reports.flatMap { reports in ReportBuilder.canReport(turn) ? { Task { await reports.open(turn) } } : nil }
                ) {
                    if turn.status == .proposal { changeCard(turn) }
                    else if turn.status == .reviewRequired || session.pendingReview?.turnID == turn.id { reviewRequest(turn) }
                }
            }
        }
    }

    private func liveTurn(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            QuestionBubble(text: question)
            ReplyRow {
                LiveAnswerView(steps: session.liveSteps, result: session.liveResult, start: session.startedAt)
            }
        }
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .shepherdPanel()
        } else {
            Text("This question needed a full review, and that request has ended. Choose Retry to be asked again.")
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func changeCard(_ turn: ConversationTurn) -> some View {
        if let id = turn.proposalID, let proposal = session.proposals[id] {
            ChangeProposalView(
                proposal: proposal, replacedRule: session.replacedRule(for: proposal), error: session.changeErrors[id], busy: session.deciding,
                apply: { group, remember in decide { await session.applyChange(proposal, group: group, remember: remember) } },
                decline: { decide { await session.declineChange(id) } },
                update: proposal.revision < session.currentLedgerRevision ? { decide { await session.updateChange(proposal) } } : nil,
                undo: { decide { await session.undoChange(id) } }
            )
        } else if let id = turn.memoryID, let memory = session.memories.first(where: { $0.id == id }) {
            MemorySuggestionView(
                memory: memory, error: session.changeErrors[id],
                conflicts: session.memoryConflicts.contains(id) ? memory.conflicts(in: session.memories) : [], busy: session.deciding,
                save: { draft, choice in decide { await session.saveMemory(draft, conflict: choice) } },
                decline: { decide { await session.declineMemory(id) } }
            )
        } else if let id = turn.goalID, let goal = session.suggestedGoals[id] {
            GoalSuggestionView(goal: goal, accounts: session.goalAccounts, error: session.changeErrors[id], busy: session.deciding,
                               save: { draft in decide { await session.saveGoal(draft) } }, decline: { decide { await session.declineGoal(id) } })
        } else if turn.goalID != nil {
            Text("This goal wasn’t saved, or it was deleted.").foregroundStyle(ShepherdPalette.secondary)
        } else {
            Text(turn.memoryID == nil ? "This preview is no longer available. Choose Retry to make a new one." : "This wasn’t saved, or it was deleted.")
                .foregroundStyle(ShepherdPalette.secondary)
        }
    }

    private func decide(_ action: @escaping () async -> Void) {
        Task {
            await action()
            await ledgerChanged()
        }
    }

    private func requestDelete(_ thread: ConversationThread) {
        Task {
            let linked = await session.memoriesFrom(thread: thread.id)
            if linked.isEmpty { await session.deleteThread(thread.id) } else { deletingThread = (thread, linked) }
        }
    }

    private func threadToolbar(isNarrow: Bool) -> some View {
        HStack(spacing: 10) {
            Button("Toggle conversations list", systemImage: "sidebar.left") {
                if isNarrow { showThreadsSheet = true } else { session.showThreadSidebar.toggle() }
            }
            .help("Show or hide conversations")
            if let thread = session.activeThread {
                Text(thread.title)
                    .font(.headline)
                    .lineLimit(1)
                Button("Rename conversation", systemImage: "pencil") {
                    renameDraft = thread.title
                    renamingThread = thread
                }
                .help("Rename conversation")
            }
            Spacer()
            if let reports {
                Button("Reports", systemImage: "doc.text") { Task { await reports.showSaved() } }
                    .labelStyle(.titleAndIcon)
                    .help("Open saved reports")
            }
            Button("New chat", systemImage: "square.and.pencil") { startNewChat() }
                .labelStyle(.titleAndIcon)
                .disabled(session.working)
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .frame(minHeight: 28)
    }

    private func startNewChat() {
        session.newThread()
        showThreadsSheet = false
        typing = true
    }

    // MARK: Welcome

    private var modelIsMissing: Bool { session.modelNotice != nil && !session.isCheckingModels }

    private var welcome: some View {
        VStack(spacing: 14) {
            (modelIsMissing ? ShepherdArtwork.puzzled : ShepherdArtwork.analyst)
                .resizable().scaledToFit()
                .frame(height: 130)
                .accessibilityHidden(true)
            Text("Ask Shepherd")
                .font(.system(size: 32, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Text("Ask about your spending, balances or investments. Shepherd does the math.")
                .foregroundStyle(ShepherdPalette.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                ForEach(examples, id: \.self) { example in
                    SuggestionButton(text: example) {
                        session.question = example
                        if session.canSubmit { send() } else { typing = true }
                    }
                }
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Composer

    private func send() {
        guard session.canSubmit else { return }
        session.beginAsk(clearDraftOnSuccess: true)
        typing = true
    }

    @ViewBuilder private var notices: some View {
        if let notice = session.modelNotice {
            HStack(spacing: 8) {
                Text(notice).foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if modelIsMissing {
                    Button("Check again") { Task { await session.refreshModels() } }
                }
            }
            .font(.callout)
        }
        if let warning = session.memoryNotice {
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(session.turns.isEmpty ? "What would you like to know?" : "Ask a follow-up", text: $session.question, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineLimit(1...7)
                .focused($typing)
                .onSubmit(send)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    let window = NSApp.currentEvent?.window ?? NSApp.keyWindow
                    guard let editor = window?.firstResponder as? NSTextView else { return .ignored }
                    editor.insertNewlineIgnoringFieldEditor(nil)
                    return .handled
                }
                .accessibilityHint("Return sends. Shift-Return adds a line.")
            HStack(spacing: 12) {
                modelMenu
                Button("Model settings", systemImage: "slider.horizontal.3") { showSettings.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Model settings and diagnostics")
                    .popover(isPresented: $showSettings, arrowEdge: .top) { AnalystSettingsView(session: session) }
                Spacer()
                Label("You approve changes", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .help("Shepherd can read your ledger and suggest changes. Nothing changes until you choose Apply.")
                if session.working {
                    Button("Stop", systemImage: "stop.fill") { session.stop() }
                        .buttonStyle(ComposerButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        .help("Stop and keep your question")
                        .accessibilityHint("Cancels the local model request and keeps your question")
                } else {
                    Button("Ask", systemImage: "arrow.up", action: send)
                        .buttonStyle(ComposerButtonStyle())
                        .disabled(!session.canSubmit)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Ask")
                }
            }
        }
        .shepherdPanel(padding: 14)
        .overlay {
            if typing {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(ShepherdPalette.accent, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }

    private var modelMenu: some View {
        Menu {
            Picker("Local model", selection: Binding(get: { session.selectedModel }, set: session.selectModel)) {
                if !session.models.contains(session.selectedModel) {
                    Text("\(session.selectedModel) (not installed)").tag(session.selectedModel)
                }
                ForEach(session.models, id: \.self) { name in Text(name).tag(name) }
            }
            .pickerStyle(.inline)
            Picker("Analysis mode", selection: $session.mode) {
                ForEach(AnalystMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Refresh models") { Task { await session.refreshModels() } }
        } label: {
            Text("\(session.selectedModel) · \(session.mode.rawValue)").lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.callout)
        .disabled(session.working || session.refreshing)
        .accessibilityLabel("Model and analysis mode")
        .accessibilityValue("\(session.selectedModel), \(session.mode.rawValue)")
    }

    // MARK: Conversations

    private var threadsSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conversations").font(.headline)
                Spacer()
                Button("New chat", systemImage: "plus") { startNewChat() }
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
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(session.threads) { threadRow($0) }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(ShepherdPalette.canvas)
    }

    private func threadRow(_ thread: ConversationThread) -> some View {
        let selected = session.activeThreadID == thread.id
        return HStack(spacing: 6) {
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
            .accessibilityAddTraits(selected ? .isSelected : [])

            Menu {
                Button("Rename") {
                    renameDraft = thread.title
                    renamingThread = thread
                }
                Button("Delete", role: .destructive) {
                    requestDelete(thread)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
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
