import XCTest
import GRDB
@testable import LocalFinanceApp

final class DatabaseTests: XCTestCase {
    func testLegacyLinksAndDuplicateProtectionSurviveUpgrade() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 42, count: 32)
        let account = Account(name: "Test", institution: "Example", kind: .brokerage, balance: 10)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        try await store.importBrokeragePositions(account: account, brokerageNumber: "DEMO", holdings: [])
        var row = Transaction(accountID: account.id, postedAt: Date(), merchant: "Example", amount: 1, sourceID: "legacy|\(account.id.uuidString)|sample")
        try await store.save(transactions: [row])

        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let legacy = try DatabaseQueue(path: directory.appendingPathComponent("finance.sqlite").path, configuration: config)
        try await legacy.write { db in
            try db.execute(sql: """
                ALTER TABLE brokerage_account_links RENAME TO example_account_links;
                ALTER TABLE example_account_links RENAME COLUMN brokerageNumber TO exampleNumber;
                UPDATE grdb_migrations SET identifier = 'v2_example_positions' WHERE identifier = 'v3_generic_imports';
                """)
        }
        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        row.id = UUID()
        row.sourceID = "credit-union|\(account.id.uuidString)|sample"
        let count = try await upgraded.importTransactions(account: account, transactions: [row])
        XCTAssertEqual(count, 0)
        do {
            try await upgraded.importBrokeragePositions(account: account, brokerageNumber: "OTHER", holdings: [])
            XCTFail("Existing account link was lost")
        } catch CSVError.invalid(_) {}
    }

    func testEncryptedPersistenceAndReadOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 42, count: 32)
        let store = DatabaseManager(directory: directory)
        try await store.open(key: key)
        let account = Account(name: "Test", institution: "Example", kind: .checking, balance: 123.45)
        try await store.save(accounts: [account])
        try await store.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Test merchant", amount: -12.34)])
        let second = DatabaseManager(directory: directory)
        try await second.open(key: key)
        let accounts = try await second.fetchAccounts()
        let transactions = try await second.fetchTransactions()
        XCTAssertEqual(accounts.first?.balance, 123.45)
        XCTAssertEqual(transactions.first?.merchant, "Test merchant")
        let rows = try await second.executeReadOnly(sql: "SELECT name FROM accounts")
        XCTAssertEqual(rows.rows.count, 1)
        do { _ = try await second.executeReadOnly(sql: "DELETE FROM accounts"); XCTFail("Write accepted") } catch {}
        let encrypted = try Data(contentsOf: directory.appendingPathComponent("finance.sqlite"))
        XCTAssertFalse(encrypted.starts(with: Data("SQLite format 3".utf8)))
        let wrong = DatabaseManager(directory: directory)
        do { try await wrong.open(key: Data(repeating: 1, count: 32)); XCTFail("Wrong key accepted") } catch {}
        try await wrong.validateRecoveryKey(key)
        do { try await wrong.validateRecoveryKey(Data(repeating: 1, count: 32)); XCTFail("Wrong recovery key accepted") } catch {}
    }

    func testUpgradesPreConversationDatabaseAndCascadesThreadDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 55, count: 32)
        let path = directory.appendingPathComponent("finance.sqlite").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Build a synthetic encrypted pre-v8 database (v1..v7 schema without conversation tables).
        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let legacy = try DatabaseQueue(path: path, configuration: config)
        let accountID = UUID()
        try await legacy.write { db in
            try db.execute(sql: """
                CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                INSERT INTO grdb_migrations VALUES ('v1'), ('v3_generic_imports'), ('v4_portfolio'), ('v5_pending'), ('v6_investment_trades'), ('v7_card_alerts');
                CREATE TABLE accounts (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, institution TEXT NOT NULL, kind TEXT NOT NULL, balance TEXT NOT NULL, isActive INTEGER NOT NULL);
                CREATE TABLE transactions (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), postedAt REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL, category TEXT, memo TEXT, sourceID TEXT UNIQUE, needsReview INTEGER NOT NULL, isTransfer INTEGER NOT NULL);
                CREATE INDEX transactions_date ON transactions(postedAt);
                CREATE TABLE holdings (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), symbol TEXT NOT NULL, name TEXT NOT NULL, quantity TEXT NOT NULL, costBasis TEXT NOT NULL, marketPrice TEXT);
                ALTER TABLE holdings ADD COLUMN currentValue TEXT;
                CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, parent_group TEXT NOT NULL, monthly_budget TEXT);
                CREATE TABLE categorization_rules (id INTEGER PRIMARY KEY, match_pattern TEXT NOT NULL, category_id INTEGER NOT NULL REFERENCES categories(id), priority INTEGER NOT NULL DEFAULT 100);
                CREATE TABLE market_securities (symbol TEXT PRIMARY KEY, name TEXT, asset_class TEXT, last_price TEXT, updated_at REAL, instrument TEXT, fetched_at REAL, profile_json BLOB);
                CREATE TABLE price_history (symbol TEXT NOT NULL REFERENCES market_securities(symbol), price_date REAL NOT NULL, adj_close TEXT NOT NULL, PRIMARY KEY(symbol, price_date));
                CREATE TABLE investment_profile (id INTEGER PRIMARY KEY CHECK(id=1), time_horizon_years INTEGER NOT NULL, risk_tolerance TEXT NOT NULL, emergency_fund_months INTEGER NOT NULL, target_allocations_json TEXT NOT NULL);
                CREATE TABLE ingestion_log (id INTEGER PRIMARY KEY, source_type TEXT NOT NULL, source_identifier TEXT NOT NULL UNIQUE, records_added INTEGER NOT NULL DEFAULT 0, processed_at REAL NOT NULL);
                CREATE TABLE brokerage_account_links (accountID TEXT PRIMARY KEY REFERENCES accounts(id), brokerageNumber TEXT NOT NULL UNIQUE);
                CREATE TABLE portfolio_records (accountID TEXT NOT NULL REFERENCES accounts(id), day REAL NOT NULL, imported_at REAL NOT NULL, value TEXT NOT NULL, PRIMARY KEY(accountID, day));
                CREATE TABLE allocation_settings (id INTEGER PRIMARY KEY CHECK(id=1), preferences BLOB NOT NULL);
                CREATE TABLE pending_transactions (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), day REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL, sourceID TEXT NOT NULL, isTransfer INTEGER NOT NULL DEFAULT 0, postedID TEXT UNIQUE REFERENCES transactions(id), dismissed INTEGER NOT NULL DEFAULT 0, UNIQUE(accountID, sourceID), CHECK (postedID IS NULL OR dismissed = 0));
                CREATE TABLE investment_trades (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), symbol TEXT NOT NULL, day REAL NOT NULL, kind TEXT NOT NULL, shares TEXT NOT NULL, amount TEXT NOT NULL);
                INSERT INTO accounts VALUES ('\(accountID.uuidString)', 'Fictional Checking', 'Demo Bank', 'checking', '1500', 1);
                """)
        }

        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)
        let accounts = try await upgraded.fetchAccounts()
        XCTAssertEqual(accounts.map(\.name), ["Fictional Checking"])
        let initialRevision = try await upgraded.fetchLedgerRevision()
        XCTAssertEqual(initialRevision, 1)

        // Saving a transaction must bump the ledger revision atomically.
        try await upgraded.save(transactions: [Transaction(accountID: accountID, postedAt: Date(), merchant: "Market", amount: -45)])
        let bumpedRevision = try await upgraded.fetchLedgerRevision()
        XCTAssertGreaterThan(bumpedRevision, initialRevision)

        // Persist, rename, search, and cascade-delete encrypted threads and turns.
        let thread = ConversationThread(id: UUID(), title: "Groceries check", createdAt: Date(), updatedAt: Date())
        try await upgraded.saveConversationThread(thread)
        let turn = ConversationTurn(
            id: UUID(),
            threadID: thread.id,
            sequence: 0,
            question: "How much at Market?",
            answer: "You spent 45 at Market.",
            status: .completed,
            model: "fake:9b",
            mode: .balanced,
            sql: "SELECT merchant, amount FROM transactions",
            rows: [["merchant": "Market", "amount": "-45"]],
            truncated: false,
            scope: nil,
            ledgerRevision: bumpedRevision,
            elapsedMilliseconds: 12,
            createdAt: Date(),
            updatedAt: Date()
        )
        try await upgraded.saveConversationTurn(turn)
        try await upgraded.renameConversationThread(id: thread.id, title: "Market 100% spend")
        let searched = try await upgraded.fetchConversationThreads(matching: "100%")
        XCTAssertEqual(searched.map(\.id), [thread.id])
        XCTAssertEqual(searched.first?.title, "Market 100% spend")

        try await upgraded.deleteConversationThread(id: thread.id)
        let remainingTurns = try await upgraded.fetchConversationTurns(threadID: thread.id)
        XCTAssertTrue(remainingTurns.isEmpty)

        // Verify conversation data is encrypted on disk.
        let rawDB = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertNil(String(data: rawDB, encoding: .utf8)?.range(of: "Market 100% spend"))
    }

    func testUpgradesPreReconciliationDatabasePreservingFlagsAndPortfolioHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 77, count: 32)
        let path = directory.appendingPathComponent("finance.sqlite").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var config = Configuration()
        config.prepareDatabase { try $0.usePassphrase(key) }
        let preV9 = try DatabaseQueue(path: path, configuration: config)
        let checkingID = UUID()
        let brokerageID = UUID()
        let txID = UUID()
        try await preV9.write { db in
            try db.execute(sql: """
                CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                INSERT INTO grdb_migrations VALUES ('v1'), ('v3_generic_imports'), ('v4_portfolio'), ('v5_pending'), ('v6_investment_trades'), ('v7_card_alerts'), ('v8_analyst_conversations');
                CREATE TABLE accounts (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, institution TEXT NOT NULL, kind TEXT NOT NULL, balance TEXT NOT NULL, isActive INTEGER NOT NULL);
                CREATE TABLE transactions (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), postedAt REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL, category TEXT, memo TEXT, sourceID TEXT UNIQUE, needsReview INTEGER NOT NULL, isTransfer INTEGER NOT NULL);
                CREATE INDEX transactions_date ON transactions(postedAt);
                CREATE TABLE holdings (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), symbol TEXT NOT NULL, name TEXT NOT NULL, quantity TEXT NOT NULL, costBasis TEXT NOT NULL, marketPrice TEXT, currentValue TEXT);
                CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, parent_group TEXT NOT NULL, monthly_budget TEXT);
                CREATE TABLE categorization_rules (id INTEGER PRIMARY KEY, match_pattern TEXT NOT NULL, category_id INTEGER NOT NULL REFERENCES categories(id), priority INTEGER NOT NULL DEFAULT 100);
                CREATE TABLE market_securities (symbol TEXT PRIMARY KEY, name TEXT, asset_class TEXT, last_price TEXT, updated_at REAL, instrument TEXT, fetched_at REAL, profile_json BLOB);
                CREATE TABLE price_history (symbol TEXT NOT NULL REFERENCES market_securities(symbol), price_date REAL NOT NULL, adj_close TEXT NOT NULL, PRIMARY KEY(symbol, price_date));
                CREATE TABLE investment_profile (id INTEGER PRIMARY KEY CHECK(id=1), time_horizon_years INTEGER NOT NULL, risk_tolerance TEXT NOT NULL, emergency_fund_months INTEGER NOT NULL, target_allocations_json TEXT NOT NULL);
                CREATE TABLE ingestion_log (id INTEGER PRIMARY KEY, source_type TEXT NOT NULL, source_identifier TEXT NOT NULL UNIQUE, records_added INTEGER NOT NULL DEFAULT 0, processed_at REAL NOT NULL);
                CREATE TABLE brokerage_account_links (accountID TEXT PRIMARY KEY REFERENCES accounts(id), brokerageNumber TEXT NOT NULL UNIQUE);
                CREATE TABLE portfolio_records (accountID TEXT NOT NULL REFERENCES accounts(id), day REAL NOT NULL, imported_at REAL NOT NULL, value TEXT NOT NULL, PRIMARY KEY(accountID, day));
                CREATE TABLE allocation_settings (id INTEGER PRIMARY KEY CHECK(id=1), preferences BLOB NOT NULL);
                CREATE TABLE pending_transactions (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), day REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL, sourceID TEXT NOT NULL, isTransfer INTEGER NOT NULL DEFAULT 0, postedID TEXT UNIQUE REFERENCES transactions(id), dismissed INTEGER NOT NULL DEFAULT 0, UNIQUE(accountID, sourceID), CHECK (postedID IS NULL OR dismissed = 0));
                CREATE TABLE investment_trades (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), symbol TEXT NOT NULL, day REAL NOT NULL, kind TEXT NOT NULL, shares TEXT NOT NULL, amount TEXT NOT NULL);
                CREATE TABLE analyst_ledger_state (id INTEGER PRIMARY KEY CHECK(id = 1), revision INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL);
                INSERT INTO analyst_ledger_state (id, revision, updated_at) VALUES (1, 3, 1700000000);
                CREATE TABLE analyst_threads (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, created_at REAL NOT NULL, updated_at REAL NOT NULL, resolved_scope_json TEXT);
                CREATE TABLE analyst_turns (id TEXT PRIMARY KEY NOT NULL, thread_id TEXT NOT NULL REFERENCES analyst_threads(id) ON DELETE CASCADE, sequence INTEGER NOT NULL, question TEXT NOT NULL, answer TEXT NOT NULL, status TEXT NOT NULL, model TEXT NOT NULL, mode TEXT NOT NULL, sql TEXT NOT NULL, rows_json BLOB NOT NULL, truncated INTEGER NOT NULL DEFAULT 0, resolved_scope_json TEXT, ledger_revision INTEGER NOT NULL, elapsed_ms INTEGER, created_at REAL NOT NULL, updated_at REAL NOT NULL, UNIQUE(thread_id, sequence));

                INSERT INTO accounts VALUES ('\(checkingID.uuidString)', 'Checking', 'Bank', 'checking', '1000', 1);
                INSERT INTO accounts VALUES ('\(brokerageID.uuidString)', 'Brokerage', 'Brokerage', 'brokerage', '5000', 1);
                INSERT INTO transactions VALUES ('\(txID.uuidString)', '\(checkingID.uuidString)', 1700000000, 'Prior Transfer', '-250', 'Transfer', NULL, 'prior-1', 0, 1);
                INSERT INTO portfolio_records VALUES ('\(brokerageID.uuidString)', 1700000000, 1700000000, '5000');
                """)
        }

        let upgraded = DatabaseManager(directory: directory)
        try await upgraded.open(key: key)

        let transactions = try await upgraded.fetchTransactions()
        XCTAssertEqual(transactions.first?.isTransfer, true)
        XCTAssertEqual(transactions.first?.needsReview, false)
        let portfolio = try await upgraded.portfolioData(symbols: [])
        XCTAssertEqual(portfolio.records.count, 1)
        XCTAssertEqual(portfolio.records.first?.value, 5000)

        let candidates = try await upgraded.syncTransferCandidates()
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.kind, .missingLeg)
    }

    func testResetLedgerDataClearsAccountsAndPreservesSchema() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 19, count: 32))

        let account = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 1_200)
        try await db.save(accounts: [account])
        try await db.save(transactions: [Transaction(accountID: account.id, postedAt: Date(), merchant: "Market", amount: -25)])
        try await db.addPending([PendingTransaction(accountID: account.id, day: PendingTransaction.ledgerDay(.now), merchant: "Cafe", amount: -5, sourceID: "p1")])
        try await db.saveBalanceObservation(BalanceObservation(accountID: account.id, effectiveDate: Date(), rawAmount: 1_200, accountKind: .checking, sourceKind: .manual, provenance: "Test"))
        let thread = ConversationThread(id: UUID(), title: "Test thread", createdAt: Date(), updatedAt: Date())
        try await db.saveConversationThread(thread)

        try await db.resetLedgerData()

        let accountsAfter = try await db.fetchAccounts()
        let transactionsAfter = try await db.fetchTransactions()
        let pendingAfter = try await db.fetchPending()
        let observationsAfter = try await db.fetchBalanceObservations()
        let threadsAfter = try await db.fetchConversationThreads()
        let revisionAfter = try await db.fetchLedgerRevision()
        XCTAssertTrue(accountsAfter.isEmpty)
        XCTAssertTrue(transactionsAfter.isEmpty)
        XCTAssertTrue(pendingAfter.isEmpty)
        XCTAssertTrue(observationsAfter.isEmpty)
        XCTAssertTrue(threadsAfter.isEmpty)
        XCTAssertEqual(revisionAfter, 1)

        // Fresh account import continues working cleanly after reset.
        let fresh = Account(name: "Fresh", institution: "Bank", kind: .checking, balance: 0)
        let added = try await db.importTransactions(account: fresh, transactions: [Transaction(accountID: fresh.id, postedAt: Date(), merchant: "Bakery", amount: -8, sourceID: "fresh-1")])
        XCTAssertEqual(added, 1)
    }
}
