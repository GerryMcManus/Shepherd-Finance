import XCTest
@testable import LocalFinanceApp

private actor MockAnalystModel: LocalModelProvider {
    private var names: [String]? = ["fake:9b", "fake:27b", "fake:cloud", "fake:9b"]
    private var calls: [String] = []
    func setModels(_ models: [String]?) { names = models }
    func installedModels() throws -> [String] {
        guard let names else { throw ModelError.offline }
        return names
    }
    func usedModels() -> [String] { calls }
    func complete(prompt: String, model: String) throws -> String {
        calls.append(model)
        guard try installedModels().contains(model) else { throw ModelError.unavailable(model) }
        return generate(prompt)
    }

    private var requests: [String] = []
    func generate(_ prompt: String) -> String {
        requests.append(prompt)
        if requests.count == 3 { return #"{"answer":"You spent 10 at Example."}"# }
        if requests.count == 1 { return #"{"sql":"SELECT UNIX_TIMESTAMP(NOW()) FROM transactions"}"# }
        return #"{"sql":"SELECT merchant, amount FROM transactions WHERE postedAt >= CAST(strftime('%s', 'now', '-30 days') AS INTEGER)"}"#
    }
    func allRequests() -> [String] { requests }
}

private actor RuntimeAnalystModel: LocalModelProvider {
    private var unloads = 0
    private var delay: Duration
    private var ignoreCancellation: Bool

    init(delay: Duration = .zero, ignoreCancellation: Bool = false) {
        self.delay = delay; self.ignoreCancellation = ignoreCancellation
    }
    func installedModels() -> [String] { ["fake:9b", "fake:27b"] }
    func complete(prompt: String, model: String) async throws -> String {
        if delay > .zero {
            if ignoreCancellation { try? await Task.sleep(for: delay) }
            else { try await Task.sleep(for: delay) }
        }
        return prompt.contains("Executed query:") ? #"{"answer":"Verified answer."}"# : #"{"sql":"SELECT name FROM accounts"}"#
    }
    func capabilities(for model: String) async -> ModelCapabilities {
        ModelCapabilities(supportsStreaming: false, supportsThinking: false, supportsUnload: true)
    }
    func runtimeStatus(for model: String) async -> ModelRuntimeStatus { .loaded(memoryBytes: 12_000_000_000) }
    func unload(model: String) async { unloads += 1 }
    func unloadCount() -> Int { unloads }
}

final class AnalystTests: XCTestCase {
    @MainActor
    func testRuntimeModeSettingsPersistAndIdleUnload() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RuntimeAnalystModel()
        let session = AnalystSession(provider: model, defaults: defaults, execute: { _ in [] })
        await session.refreshModels()
        session.selectModel("fake:9b")
        session.mode = .fast
        var settings = session.settings
        settings.contextTokens = 99_999
        settings.timeoutSeconds = 1
        settings.idleUnloadSeconds = 0.05
        settings.voicePreference = "Friendly, but precise"
        session.settings = settings
        XCTAssertEqual(session.settings.contextTokens, 32_768)
        XCTAssertEqual(session.settings.timeoutSeconds, 5)
        XCTAssertEqual(session.settings.voicePreference, "Friendly, but precise")
        XCTAssertTrue(session.settingsNotice.contains("buffered"))
        XCTAssertTrue(session.runtimeStatus.label.contains("Loaded"))
        session.question = "List accounts"
        await session.ask()
        try await Task.sleep(for: .milliseconds(150))
        let unloads = await model.unloadCount()
        XCTAssertEqual(unloads, 1)
        let restored = AnalystSession(provider: model, defaults: defaults, execute: { _ in [] })
        XCTAssertEqual(restored.mode, .fast)
        XCTAssertEqual(restored.settings.contextTokens, 32_768)
    }

    @MainActor
    func testStopPreservesDraftAndRejectsLateProviderReply() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RuntimeAnalystModel(delay: .milliseconds(100), ignoreCancellation: true)
        let session = AnalystSession(provider: model, defaults: defaults, execute: { _ in [["name": "Checking"]] })
        await session.refreshModels()
        session.selectModel("fake:27b")
        session.question = "Keep this exact draft"
        session.beginAsk()
        await Task.yield()
        XCTAssertTrue(session.working)
        session.stop()
        XCTAssertFalse(session.working)
        XCTAssertEqual(session.question, "Keep this exact draft")
        XCTAssertEqual(session.selectedModel, "fake:27b")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(session.answer.isEmpty)
        XCTAssertTrue(session.sql.isEmpty)
    }

    @MainActor
    func testRetriesInvalidSQLiteAndReturnsResults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory); try await db.open(key: Data(repeating: 71, count: 32))
        let account = Account(name: "Test", institution: "Test", kind: .checking, balance: 0)
        try await db.save(accounts: [account])
        try await db.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Example", amount: -10)])
        let model = MockAnalystModel()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let result = AnalystSession(provider: model, defaults: defaults, execute: { try await db.executeReadOnly(sql: $0) })
        result.question = "Transactions in the last 30 days"
        XCTAssertFalse(result.canSubmit)
        await result.refreshModels()
        XCTAssertEqual(result.models, ["fake:27b", "fake:9b"])
        XCTAssertEqual(result.selectedModel, "qwen3.5:9b")
        XCTAssertFalse(result.canSubmit)
        result.selectModel("fake:27b")
        await result.ask()
        XCTAssertEqual(result.rows.count, 1)
        let calls = await model.usedModels()
        XCTAssertEqual(calls, Array(repeating: "fake:27b", count: 3))
        result.selectModel("fake:9b")
        XCTAssertEqual(result.turnModel, "fake:27b")
        XCTAssertEqual(AnalystSession(provider: model, defaults: defaults).selectedModel, "fake:9b")
        let prompts = await model.allRequests(); XCTAssertEqual(prompts.count, 3)
        XCTAssertEqual(result.answer, "You spent 10 at Example.")
        let summary = try XCTUnwrap(prompts.last)
        XCTAssertTrue(summary.contains(result.sql))
        XCTAssertTrue(summary.contains("Transactions in the last 30 days"))
        XCTAssertTrue(summary.contains("Example"))
        XCTAssertTrue(summary.contains("-10"))
        XCTAssertTrue(prompts[1].contains("previous SQLite query failed"))
    }
    @MainActor
    func testNoFallbackWhenModelDisappearsOrOllamaStops() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = MockAnalystModel()
        let session = AnalystSession(provider: provider, defaults: defaults, execute: { _ in [] })
        session.question = "List accounts"
        await session.refreshModels()
        session.selectModel("fake:9b")
        session.selectModel("fake:cloud")
        await session.ask()
        XCTAssertEqual(session.turnModel, "fake:9b")
        XCTAssertTrue(session.answer.contains("couldn’t find"))
        XCTAssertFalse(session.sql.isEmpty)
        await provider.setModels(["fake:27b"])
        await session.ask()
        XCTAssertTrue(session.failed)
        XCTAssertTrue(session.answer.contains("fake:9b"))
        XCTAssertTrue(session.sql.isEmpty)
        await session.refreshModels()
        XCTAssertTrue(session.modelNotice?.contains("fake:9b") == true)
        XCTAssertFalse(session.canSubmit)
        await provider.setModels([])
        await session.refreshModels()
        XCTAssertTrue(session.modelNotice?.contains("Install") == true)
        await provider.setModels(nil)
        await session.refreshModels()
        XCTAssertTrue(session.modelNotice?.contains("Start Ollama") == true)
        await session.ask()
        XCTAssertEqual(session.question, "List accounts")
        let calls = await provider.usedModels()
        XCTAssertEqual(calls, ["fake:9b", "fake:9b"])
        await provider.setModels(["fake:9b"])
        await session.refreshModels()
        XCTAssertTrue(session.canSubmit)
    }

    func testRemoteAliasAndUnexpectedResponseModelAreRejected() async throws {
        for remote in [true, false] {
            let client = QwenClient { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, "127.0.0.1")
                XCTAssertEqual(url.port, 11434)
                let body = try XCTUnwrap(request.httpBody)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(payload["model"] as? String, "alias:latest")
                let json: String
                if url.path == "/api/show" {
                    XCTAssertNil(payload["prompt"])
                    json = remote ? #"{"remote_host":"https://example.invalid","details":{"format":"gguf"}}"#
                                  : #"{"details":{"format":"gguf"}}"#
                } else {
                    XCTAssertFalse(remote)
                    XCTAssertEqual(url.path, "/api/generate")
                    XCTAssertEqual(payload["prompt"] as? String, "Fictional")
                    json = #"{"model":"other:latest","response":"wrong model"}"#
                }
                return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            do {
                _ = try await client.complete(prompt: "Fictional", model: "alias:latest")
                XCTFail("Unexpected completion")
            } catch ModelError.unavailable { XCTAssertTrue(remote) }
              catch ModelError.invalidResponse { XCTAssertFalse(remote) }
        }
    }

    func testSlowGenerationIsDistinguishedFromOfflineOllama() async throws {
        let client = QwenClient { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/api/show":
                return (Data(#"{"details":{"format":"safetensors"}}"#.utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            case "/api/generate":
                XCTAssertEqual(request.timeoutInterval, 180)
                throw URLError(.timedOut)
            default:
                throw URLError(.cannotConnectToHost)
            }
        }
        do {
            _ = try await client.complete(prompt: "Fictional", model: "fake:27b")
            XCTFail("Expected timeout")
        } catch ModelError.timedOut {}
        do {
            _ = try await client.installedModels()
            XCTFail("Expected connection failure")
        } catch ModelError.offline {}
    }

    func testConfigured27BMemoryRefusalKeepsTheSelectedModel() async throws {
        let client = QwenClient { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/api/show" {
                return (Data(#"{"details":{"format":"gguf"}}"#.utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            XCTAssertEqual(url.path, "/api/generate")
            XCTAssertEqual(request.timeoutInterval, 60)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual((payload["options"] as? [String: Int])?["num_ctx"], 2_048)
            return (Data(#"{"error":"model requires more memory than available"}"#.utf8),
                    HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
        }
        let settings = ModelRuntimeSettings(contextTokens: 2_048, timeoutSeconds: 60, idleUnloadSeconds: 60)
        do {
            _ = try await client.complete(request: ModelRequest(prompt: "Fictional", model: "fake:27b", settings: settings))
            XCTFail("Expected memory refusal")
        } catch ModelError.insufficientMemory {}
    }

    func testRejectsCloudNamesBeforeTransport() async throws {
        let client = QwenClient { _ in
            XCTFail("Attempted transport")
            throw ModelError.offline
        }
        for name in ["qwen:cloud", "qwen:27b-cloud", "qwen@cloud"] {
            do {
                _ = try await client.complete(prompt: "Fictional", model: name)
                XCTFail("Accepted cloud model")
            } catch ModelError.unavailable(let rejected) { XCTAssertEqual(rejected, name) }
        }
    }

    func testNoRowsSkipsSummary() async throws {
        let service = SQLAnalystService(generate: { prompt in
            XCTAssertFalse(prompt.contains("Executed query:"))
            return #"{"sql":"SELECT name FROM accounts"}"#
        }, execute: { _ in [] })
        let result = try await service.answer(question: "List accounts")
        XCTAssertTrue(result.answer.contains("couldn’t find"))
    }

    func testMalformedSummaryKeepsData() async throws {
        let service = SQLAnalystService(generate: { _ in #"{"sql":"SELECT name FROM accounts"}"# },
                                        execute: { _ in [["name": "Checking"]] })
        let result = try await service.answer(question: "List accounts")
        XCTAssertTrue(result.answer.contains("View data"))
        XCTAssertEqual(result.rows.first?["name"], "Checking")
    }

    func testLocalQwenWithSyntheticAccount() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_LOCAL_QWEN"] == "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 71, count: 32))
        try await db.save(accounts: [Account(name: "Checking", institution: "Test", kind: .checking, balance: 425)])
        let client = QwenClient()
        let models = try await client.installedModels()
        let name = ProcessInfo.processInfo.environment["TEST_QWEN_MODEL"] ?? QwenClient.defaultModel
        XCTAssertTrue(models.contains(name))
        let service = SQLAnalystService(provider: client, model: name, execute: { try await db.executeReadOnly(sql: $0) })
        let result = try await service.answer(question: "What is the balance of each account?")
        XCTAssertTrue(result.answer.contains("425"))
        XCTAssertFalse(result.answer.uppercased().contains("SELECT "))
    }

    func testAcceptsFormattedSelectButRejectsMultipleStatements() async throws {
        let formatted = SQLAnalystService(generate: { _ in #"{"sql":"SELECT\n name FROM accounts;"}"# },
                                           execute: { sql in
            XCTAssertEqual(sql, "SELECT name FROM accounts")
            return []
        })
        _ = try await formatted.answer(question: "List accounts")
        let multiple = SQLAnalystService(generate: { _ in #"{"sql":"SELECT 1; SELECT 2;"}"# },
                                          execute: { _ in XCTFail("Multiple statements executed"); return [] })
        do {
            _ = try await multiple.answer(question: "test")
            XCTFail("Multiple statements accepted")
        } catch AnalystError.invalidResponse {}
    }

    func testRejectsMutation() async throws {
        let service = SQLAnalystService(generate: { _ in #"{"sql":"DELETE FROM accounts"}"# }, execute: { _ in XCTFail("Mutation must not execute"); return [] })
        do { _ = try await service.answer(question: "test"); XCTFail("Mutation accepted") } catch {}
    }

    @MainActor
    func testNovemberGroceriesOctoberFollowUpComparisonAndNewThreadFresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 88, count: 32))
        let account = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 3_000)
        try await db.save(accounts: [account])

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let oct10 = utc.date(from: DateComponents(year: 2026, month: 10, day: 10))!
        let oct22 = utc.date(from: DateComponents(year: 2026, month: 10, day: 22))!
        let nov05 = utc.date(from: DateComponents(year: 2026, month: 11, day: 5))!
        let nov19 = utc.date(from: DateComponents(year: 2026, month: 11, day: 19))!

        try await db.save(transactions: [
            Transaction(accountID: account.id, postedAt: oct10, merchant: "Corner Grocer", amount: -120, category: "Groceries"),
            Transaction(accountID: account.id, postedAt: oct22, merchant: "Fresh Mart", amount: -80, category: "Groceries"),
            Transaction(accountID: account.id, postedAt: oct22, merchant: "Bistro", amount: -50, category: "Dining"),
            Transaction(accountID: account.id, postedAt: nov05, merchant: "Corner Grocer", amount: -150, category: "Groceries"),
            Transaction(accountID: account.id, postedAt: nov19, merchant: "Fresh Mart", amount: -100, category: "Groceries"),
            Transaction(accountID: account.id, postedAt: nov19, merchant: "Bistro", amount: -40, category: "Dining")
        ])

        actor FollowUpModel: LocalModelProvider {
            private(set) var prompts: [String] = []
            func installedModels() -> [String] { ["fake:9b"] }
            func complete(prompt: String, model: String) -> String {
                prompts.append(prompt)
                if prompt.contains("Executed query:") {
                    if prompt.contains("250") && prompt.contains("200") {
                        return #"{"answer":"Groceries were 250 in November 2026 vs 200 in October 2026 (up 50), across Corner Grocer and Fresh Mart."}"#
                    }
                    if prompt.contains("250") {
                        return #"{"answer":"You spent 250 on groceries in November 2026."}"#
                    }
                    if prompt.contains("200") {
                        return #"{"answer":"You spent 200 on groceries in October 2026."}"#
                    }
                    return #"{"answer":"Summary ready."}"#
                }
                if prompt.contains("Compare periods: November 2026") && prompt.contains("October 2026") && prompt.contains("Category: groceries") {
                    let nov = ConversationScopeResolver.makeMonthPeriod(year: 2026, month: 11, monthName: "November")!
                    let oct = ConversationScopeResolver.makeMonthPeriod(year: 2026, month: 10, monthName: "October")!
                    return #"{"sql":"SELECT CASE WHEN postedAt >= \#(Int(nov.startUnix)) AND postedAt < \#(Int(nov.endUnix)) THEN 'November 2026' ELSE 'October 2026' END AS period, merchant, ABS(CAST(amount AS REAL)) AS spend, SUM(ABS(CAST(amount AS REAL))) OVER (PARTITION BY CASE WHEN postedAt >= \#(Int(nov.startUnix)) AND postedAt < \#(Int(nov.endUnix)) THEN 'nov' ELSE 'oct' END) AS period_total FROM transactions WHERE lower(category) = 'groceries' AND ((postedAt >= \#(Int(oct.startUnix)) AND postedAt < \#(Int(oct.endUnix))) OR (postedAt >= \#(Int(nov.startUnix)) AND postedAt < \#(Int(nov.endUnix)))) ORDER BY postedAt"}"#
                }
                if prompt.contains("Period: October 2026") && prompt.contains("Category: groceries") {
                    let oct = ConversationScopeResolver.makeMonthPeriod(year: 2026, month: 10, monthName: "October")!
                    return #"{"sql":"SELECT SUM(ABS(CAST(amount AS REAL))) AS total FROM transactions WHERE lower(category) = 'groceries' AND postedAt >= \#(Int(oct.startUnix)) AND postedAt < \#(Int(oct.endUnix))"}"#
                }
                let nov = ConversationScopeResolver.makeMonthPeriod(year: 2026, month: 11, monthName: "November")!
                return #"{"sql":"SELECT SUM(ABS(CAST(amount AS REAL))) AS total FROM transactions WHERE lower(category) = 'groceries' AND postedAt >= \#(Int(nov.startUnix)) AND postedAt < \#(Int(nov.endUnix))"}"#
            }
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = FollowUpModel()
        let session = AnalystSession(
            provider: model,
            defaults: defaults,
            execute: { try await db.executeReadOnly(sql: $0) },
            store: db
        )
        await session.loadConversations()
        await session.refreshModels()
        session.selectModel("fake:9b")

        session.question = "What did I spend on groceries in November 2026?"
        await session.ask(clearDraftOnSuccess: true)
        XCTAssertTrue(session.answer.contains("250"))
        XCTAssertTrue(session.question.isEmpty)

        session.question = "And October?"
        await session.ask(clearDraftOnSuccess: true)
        XCTAssertTrue(session.answer.contains("200"))

        session.question = "Compare those"
        await session.ask(clearDraftOnSuccess: true)
        XCTAssertTrue(session.answer.contains("up 50"))
        XCTAssertEqual(session.rows.count, 4) // 4 supporting grocery purchases across both months
        XCTAssertEqual(session.turns.count, 3)
        XCTAssertEqual(session.turns.map(\.sequence), [0, 1, 2])

        // New thread must start completely fresh without leaking groceries/2026 from Thread 1.
        session.newThread()
        XCTAssertTrue(session.turns.isEmpty)
        session.question = "And October?"
        await session.ask(clearDraftOnSuccess: true)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns[0].status, .clarification)
        XCTAssertTrue(session.turns[0].sql.isEmpty)
        XCTAssertFalse(session.answer.lowercased().contains("groceries"))
    }

    @MainActor
    func testAmbiguousPurchaseAsksClarificationBeforeSQLAndFollowUpProceeds() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        actor CountingExecutor {
            var executions = 0
            func run(_ sql: String) -> LedgerResult {
                executions += 1
                return [["balance": "2400"]]
            }
        }
        let executor = CountingExecutor()
        let model = RuntimeAnalystModel()
        let fixedNow = ISO8601DateFormatter().date(from: "2026-11-15T12:00:00Z")!

        let session = AnalystSession(
            provider: model,
            defaults: defaults,
            execute: { await executor.run($0) },
            store: nil,
            clock: { fixedNow }
        )
        await session.refreshModels()
        session.selectModel("fake:9b")

        session.question = "How much can I afford?"
        await session.ask(clearDraftOnSuccess: true)
        let firstExecutions = await executor.executions
        XCTAssertEqual(firstExecutions, 0)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns[0].status, .clarification)
        XCTAssertTrue(session.answer.contains("timeframe"))

        session.question = "A $500 bike this month from Checking"
        await session.ask(clearDraftOnSuccess: true)
        let secondExecutions = await executor.executions
        XCTAssertEqual(secondExecutions, 1)
        XCTAssertEqual(session.turns.count, 2)
        XCTAssertEqual(session.turns[1].status, .completed)
        XCTAssertEqual(session.turns[1].scope?.constraints, ["A $500 bike this month from Checking"])
    }

    @MainActor
    func testEncryptedRelaunchStaleDetectionRetryAndSearch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 91, count: 32)
        let account = Account(name: "Checking", institution: "Demo", kind: .checking, balance: 100)

        let db1 = DatabaseManager(directory: directory)
        try await db1.open(key: key)
        try await db1.save(accounts: [account])
        try await db1.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Bakery", amount: -10)])

        actor RevisionModel: LocalModelProvider {
            func installedModels() -> [String] { ["fake:9b"] }
            func complete(prompt: String, model: String) -> String {
                if prompt.contains("Executed query:") {
                    if prompt.contains("-35") { return #"{"answer":"Updated spend is 35."}"# }
                    return #"{"answer":"Initial spend is 10."}"#
                }
                return #"{"sql":"SELECT SUM(CAST(amount AS REAL)) AS total FROM transactions"}"#
            }
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = RevisionModel()
        let session1 = AnalystSession(provider: model, defaults: defaults, execute: { try await db1.executeReadOnly(sql: $0) }, store: db1)
        await session1.loadConversations()
        await session1.refreshModels()
        session1.selectModel("fake:9b")
        session1.question = "Total spending?"
        await session1.ask(clearDraftOnSuccess: true)
        XCTAssertEqual(session1.answer, "Initial spend is 10.")
        let threadID = try XCTUnwrap(session1.activeThreadID)
        await session1.renameThread(threadID, to: "Bakery audit")

        // Simulate app relaunch with fresh DatabaseManager and AnalystSession instances.
        let db2 = DatabaseManager(directory: directory)
        try await db2.open(key: key)
        let session2 = AnalystSession(provider: model, defaults: defaults, execute: { try await db2.executeReadOnly(sql: $0) }, store: db2)
        await session2.loadConversations()
        await session2.refreshModels()

        XCTAssertEqual(session2.threads.count, 1)
        XCTAssertEqual(session2.threads[0].title, "Bakery audit")
        XCTAssertEqual(session2.turns.count, 1)
        XCTAssertEqual(session2.turns[0].answer, "Initial spend is 10.")
        XCTAssertFalse(session2.isTurnStale(session2.turns[0]))

        await session2.searchThreads("Initial spend")
        XCTAssertEqual(session2.threads.map(\.id), [threadID])
        await session2.searchThreads("NoMatchXYZ")
        XCTAssertTrue(session2.threads.isEmpty)
        await session2.searchThreads("")
        XCTAssertEqual(session2.threads.count, 1)

        // Modifying the ledger invalidates earlier turn evidence as stale until retried.
        try await db2.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Bakery", amount: -25)])
        await session2.refreshLedgerRevision()
        XCTAssertTrue(session2.isTurnStale(session2.turns[0]))

        await session2.retryTurn(session2.turns[0].id)
        XCTAssertEqual(session2.answer, "Updated spend is 35.")
        XCTAssertFalse(session2.isTurnStale(session2.turns[0]))
    }

    @MainActor
    func testContextTrimmingPreservesConstraintsAndNoCrossThreadLeakage() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        actor PromptRecorder: LocalModelProvider {
            private(set) var generationPrompts: [String] = []
            func installedModels() -> [String] { ["fake:9b"] }
            func complete(prompt: String, model: String) -> String {
                if prompt.contains("Executed query:") {
                    return #"{"answer":"Recorded detailed answer with extra context words to exercise trimming budget."}"#
                }
                generationPrompts.append(prompt)
                return #"{"sql":"SELECT name FROM accounts"}"#
            }
        }

        let model = PromptRecorder()
        let session = AnalystSession(
            provider: model,
            defaults: defaults,
            execute: { _ in [["name": "Checking"]] },
            store: nil,
            historyBudgetOverride: 260
        )
        await session.refreshModels()
        session.selectModel("fake:9b")

        // Thread 1 builds 4 turns on groceries in 2026; budget forces earlier turns to trim.
        session.question = "What did I spend on groceries in November 2026?"
        await session.ask(clearDraftOnSuccess: true)
        session.question = "And October?"
        await session.ask(clearDraftOnSuccess: true)
        session.question = "And September?"
        await session.ask(clearDraftOnSuccess: true)
        session.question = "And August?"
        await session.ask(clearDraftOnSuccess: true)

        let promptsAfterThread1 = await model.generationPrompts
        let lastThread1Prompt = try XCTUnwrap(promptsAfterThread1.last)
        XCTAssertTrue(lastThread1Prompt.contains("earlier turn(s) in this thread omitted"))
        XCTAssertTrue(lastThread1Prompt.contains("Category: groceries"))
        XCTAssertFalse(lastThread1Prompt.contains("November 2026?"))

        // Thread 2 must have zero leakage from Thread 1.
        session.newThread()
        session.question = "What did I spend on utilities in January 2025?"
        await session.ask(clearDraftOnSuccess: true)
        let promptsAfterThread2 = await model.generationPrompts
        let thread2Prompt = try XCTUnwrap(promptsAfterThread2.last)
        XCTAssertFalse(thread2Prompt.contains("groceries"))
        XCTAssertFalse(thread2Prompt.contains("2026"))
    }

    @MainActor
    func testDeletingActiveThreadMidRequestDiscardsLateReplyAndCascades() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 99, count: 32))

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = RuntimeAnalystModel(delay: .milliseconds(120), ignoreCancellation: true)
        let session = AnalystSession(
            provider: model,
            defaults: defaults,
            execute: { _ in [["name": "Checking"]] },
            store: db
        )
        await session.loadConversations()
        await session.refreshModels()
        session.selectModel("fake:9b")

        session.question = "Thread to delete mid-flight"
        session.beginAsk()
        await Task.yield()
        let doomedID = try XCTUnwrap(session.activeThreadID)
        await session.deleteThread(doomedID)
        try await Task.sleep(for: .milliseconds(220))

        XCTAssertNil(session.activeThreadID)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(session.answer.isEmpty)
        let persistedThreads = try await db.fetchConversationThreads()
        XCTAssertTrue(persistedThreads.isEmpty)
        let persistedTurns = try await db.fetchConversationTurns(threadID: doomedID)
        XCTAssertTrue(persistedTurns.isEmpty)
    }
}
