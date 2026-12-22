import Foundation
import GRDB

enum DatabaseError: LocalizedError {
    case unsupportedSchema, locked, mutationRejected, encryptionUnavailable
    var errorDescription: String? { switch self { case .unsupportedSchema: "The existing account links could not be upgraded safely."; case .locked: "Database is locked."; case .mutationRejected: "Only a single read-only SELECT is allowed."; case .encryptionUnavailable: "SQLCipher is unavailable." } }
}

actor DatabaseManager {
    static let shared = DatabaseManager()
    private(set) var writer: DatabasePool?
    private var reader: LedgerReader?
    private let directory: URL
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalFinanceApp")) { self.directory = directory }
    func prepare() throws {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Inbox"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
    func open() throws { try open(key: KeychainManager.shared.databasePassphrase(createIfMissing: !FileManager.default.fileExists(atPath: directory.appendingPathComponent("finance.sqlite").path))) }
    func validateRecoveryKey(_ key: Data) throws {
        let path = directory.appendingPathComponent("finance.sqlite").path
        guard FileManager.default.fileExists(atPath: path) else { throw DatabaseError.locked }
        var config = Configuration(); config.readonly = true
        config.prepareDatabase { db in try db.usePassphrase(key) }
        let candidate = try DatabasePool(path: path, configuration: config)
        try candidate.read { db in _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }
    }
    func open(key: Data) throws {
        try prepare()
        let path = directory.appendingPathComponent("finance.sqlite").path
        var config = Configuration()
        config.prepareDatabase { db in
            guard let version = try String.fetchOne(db, sql: "PRAGMA cipher_version"), !version.isEmpty else { throw DatabaseError.encryptionUnavailable }
            try db.usePassphrase(key)
        }
        let db = try DatabasePool(path: path, configuration: config)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE accounts (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, institution TEXT NOT NULL, kind TEXT NOT NULL, balance TEXT NOT NULL, isActive INTEGER NOT NULL);
            CREATE TABLE transactions (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), postedAt REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL, category TEXT, memo TEXT, sourceID TEXT UNIQUE, needsReview INTEGER NOT NULL, isTransfer INTEGER NOT NULL);
            CREATE INDEX transactions_date ON transactions(postedAt);
            CREATE TABLE holdings (id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id), symbol TEXT NOT NULL, name TEXT NOT NULL, quantity TEXT NOT NULL, costBasis TEXT NOT NULL, marketPrice TEXT);
            CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, parent_group TEXT NOT NULL, monthly_budget TEXT);
            CREATE TABLE categorization_rules (id INTEGER PRIMARY KEY, match_pattern TEXT NOT NULL, category_id INTEGER NOT NULL REFERENCES categories(id), priority INTEGER NOT NULL DEFAULT 100);
            CREATE TABLE market_securities (symbol TEXT PRIMARY KEY, name TEXT, asset_class TEXT, last_price TEXT, updated_at REAL);
            CREATE TABLE price_history (symbol TEXT NOT NULL REFERENCES market_securities(symbol), price_date REAL NOT NULL, adj_close TEXT NOT NULL, PRIMARY KEY(symbol, price_date));
            CREATE TABLE investment_profile (id INTEGER PRIMARY KEY CHECK(id=1), time_horizon_years INTEGER NOT NULL, risk_tolerance TEXT NOT NULL, emergency_fund_months INTEGER NOT NULL, target_allocations_json TEXT NOT NULL);
            CREATE TABLE ingestion_log (id INTEGER PRIMARY KEY, source_type TEXT NOT NULL, source_identifier TEXT NOT NULL UNIQUE, records_added INTEGER NOT NULL DEFAULT 0, processed_at REAL NOT NULL);
            """)
        }
        migrator.registerMigration("v3_generic_imports") { db in
            // Older installations already have the positions column and one
            // provider-specific link table. Preserve its unique constraints.
            if try db.columns(in: "holdings").contains(where: { $0.name == "currentValue" }) {
                let tables = try String.fetchAll(db, sql: """
                    SELECT name FROM sqlite_master
                    WHERE type = 'table' AND name GLOB '*_account_links'
                    """)
                guard tables.count == 1, let table = tables.first else { throw DatabaseError.unsupportedSchema }
                let columns = try db.columns(in: table).map(\.name)
                guard columns.count == 2, columns[0] == "accountID", columns[1].hasSuffix("Number")
                else { throw DatabaseError.unsupportedSchema }
                try db.rename(table: table, to: "brokerage_account_links")
                try db.alter(table: "brokerage_account_links") { t in
                    t.rename(column: columns[1], to: "brokerageNumber")
                }
                // Only the posted-transaction parser produced prefixed IDs.
                try db.execute(sql: """
                    UPDATE transactions SET sourceID = 'credit-union' || substr(sourceID, instr(sourceID, '|'))
                    WHERE instr(sourceID, '|') > 1
                    """)
                return
            }
            try db.execute(sql: "ALTER TABLE holdings ADD COLUMN currentValue TEXT")
            try db.execute(sql: "CREATE TABLE brokerage_account_links (accountID TEXT PRIMARY KEY REFERENCES accounts(id), brokerageNumber TEXT NOT NULL UNIQUE)")
        }
        migrator.registerMigration("v4_portfolio") { db in
            try db.execute(sql: """
                ALTER TABLE market_securities ADD COLUMN instrument TEXT;
                ALTER TABLE market_securities ADD COLUMN fetched_at REAL;
                ALTER TABLE market_securities ADD COLUMN profile_json BLOB;
                CREATE TABLE portfolio_records (
                    accountID TEXT NOT NULL REFERENCES accounts(id), day REAL NOT NULL,
                    imported_at REAL NOT NULL, value TEXT NOT NULL, PRIMARY KEY(accountID, day)
                );
                CREATE TABLE allocation_settings (id INTEGER PRIMARY KEY CHECK(id=1), preferences BLOB NOT NULL);
                """)
        }
        migrator.registerMigration("v5_pending") { db in
            try db.execute(sql: """
                CREATE TABLE pending_transactions (
                    id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id),
                    day REAL NOT NULL, merchant TEXT NOT NULL, amount TEXT NOT NULL,
                    sourceID TEXT NOT NULL, isTransfer INTEGER NOT NULL DEFAULT 0, postedID TEXT UNIQUE REFERENCES transactions(id),
                    dismissed INTEGER NOT NULL DEFAULT 0,
                    UNIQUE(accountID, sourceID), CHECK (postedID IS NULL OR dismissed = 0)
                );
                CREATE INDEX pending_open ON pending_transactions(accountID, day)
                    WHERE postedID IS NULL AND dismissed = 0;
                """)
        }
        migrator.registerMigration("v6_investment_trades") { db in
            try db.execute(sql: """
                CREATE TABLE investment_trades (
                    id TEXT PRIMARY KEY NOT NULL, accountID TEXT NOT NULL REFERENCES accounts(id),
                    symbol TEXT NOT NULL, day REAL NOT NULL, kind TEXT NOT NULL,
                    shares TEXT NOT NULL, amount TEXT NOT NULL
                );
                CREATE INDEX investment_history ON investment_trades(accountID, symbol, day);
                """)
        }
        migrator.registerMigration("v7_card_alerts") { db in
            // Legacy purchase IDs used an 11-character issuer prefix and a SHA-256 digest.
            try db.execute(sql: """
                UPDATE pending_transactions SET sourceID = 'card:' || substr(sourceID, 13)
                WHERE length(sourceID) = 76 AND sourceID GLOB '???????-???:*'
                  AND substr(sourceID, 13) NOT GLOB '*[^0-9a-f]*'
                """)
        }
        migrator.registerMigration("v8_analyst_conversations") { db in
            try db.execute(sql: """
                CREATE TABLE analyst_ledger_state (
                    id INTEGER PRIMARY KEY CHECK(id = 1),
                    revision INTEGER NOT NULL DEFAULT 1,
                    updated_at REAL NOT NULL
                );
                INSERT INTO analyst_ledger_state (id, revision, updated_at)
                VALUES (1, 1, strftime('%s', 'now'));

                CREATE TABLE analyst_threads (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    resolved_scope_json TEXT
                );
                CREATE INDEX analyst_threads_updated ON analyst_threads(updated_at DESC);

                CREATE TABLE analyst_turns (
                    id TEXT PRIMARY KEY NOT NULL,
                    thread_id TEXT NOT NULL REFERENCES analyst_threads(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL,
                    question TEXT NOT NULL,
                    answer TEXT NOT NULL,
                    status TEXT NOT NULL,
                    model TEXT NOT NULL,
                    mode TEXT NOT NULL,
                    sql TEXT NOT NULL,
                    rows_json BLOB NOT NULL,
                    truncated INTEGER NOT NULL DEFAULT 0,
                    resolved_scope_json TEXT,
                    ledger_revision INTEGER NOT NULL,
                    elapsed_ms INTEGER,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    UNIQUE(thread_id, sequence)
                );
                CREATE INDEX analyst_turns_thread ON analyst_turns(thread_id, sequence);
                """)

            for table in ["accounts", "transactions", "holdings", "categories"] {
                for event in ["INSERT", "UPDATE", "DELETE"] {
                    try db.execute(sql: """
                        CREATE TRIGGER analyst_revision_\(table)_\(event.lowercased())
                        AFTER \(event) ON \(table)
                        BEGIN
                            UPDATE analyst_ledger_state
                            SET revision = revision + 1, updated_at = strftime('%s', 'now')
                            WHERE id = 1;
                        END;
                        """)
                }
            }
        }
        migrator.registerMigration("v9_import_reconciliation") { db in
            try db.execute(sql: """
                CREATE TABLE import_batches (
                    id TEXT PRIMARY KEY NOT NULL,
                    account_id TEXT NOT NULL REFERENCES accounts(id),
                    source_type TEXT NOT NULL,
                    source_name TEXT NOT NULL,
                    file_fingerprint TEXT NOT NULL,
                    status TEXT NOT NULL,
                    parsed_count INTEGER NOT NULL,
                    new_count INTEGER NOT NULL,
                    duplicate_count INTEGER NOT NULL,
                    conflict_count INTEGER NOT NULL,
                    skipped_count INTEGER NOT NULL,
                    date_start REAL,
                    date_end REAL,
                    sign_summary TEXT NOT NULL,
                    balance_effect TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    rolled_back_at REAL
                );
                CREATE INDEX import_batches_created ON import_batches(created_at DESC);

                CREATE TABLE import_batch_items (
                    batch_id TEXT NOT NULL REFERENCES import_batches(id) ON DELETE CASCADE,
                    transaction_id TEXT NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
                    action TEXT NOT NULL,
                    previous_row_json BLOB,
                    PRIMARY KEY (batch_id, transaction_id)
                );

                CREATE TABLE balance_observations (
                    id TEXT PRIMARY KEY NOT NULL,
                    account_id TEXT NOT NULL REFERENCES accounts(id),
                    effective_date REAL NOT NULL,
                    cutoff_boundary TEXT NOT NULL,
                    recorded_at REAL NOT NULL,
                    raw_amount TEXT NOT NULL,
                    signed_balance TEXT NOT NULL,
                    debt_convention TEXT NOT NULL,
                    currency TEXT NOT NULL,
                    source_kind TEXT NOT NULL,
                    provenance TEXT NOT NULL,
                    import_batch_id TEXT REFERENCES import_batches(id)
                );
                CREATE INDEX balance_observations_account ON balance_observations(account_id, effective_date);

                CREATE TABLE transfer_candidates (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    outflow_id TEXT REFERENCES transactions(id) ON DELETE CASCADE,
                    secondary_outflow_id TEXT REFERENCES transactions(id) ON DELETE CASCADE,
                    inflow_id TEXT REFERENCES transactions(id) ON DELETE CASCADE,
                    amount TEXT NOT NULL,
                    fee_difference TEXT,
                    crosses_month INTEGER NOT NULL DEFAULT 0,
                    requires_review INTEGER NOT NULL DEFAULT 1,
                    uncertainty_reason TEXT,
                    evidence TEXT NOT NULL,
                    status TEXT NOT NULL,
                    prev_outflow_is_transfer INTEGER,
                    prev_secondary_outflow_is_transfer INTEGER,
                    prev_inflow_is_transfer INTEGER,
                    decided_at REAL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX transfer_candidates_status ON transfer_candidates(status, created_at DESC);
                """)
        }
        migrator.registerMigration("v10_verified_tools") { db in
            try db.execute(sql: "ALTER TABLE analyst_turns ADD COLUMN evidence_json BLOB")
            // Tools also read these tables, so a change to them makes saved answers stale. Price
            // refreshes are left out: portfolio answers state their own price date.
            for table in ["balance_observations", "pending_transactions", "investment_trades"] {
                for event in ["INSERT", "UPDATE", "DELETE"] {
                    try db.execute(sql: """
                        CREATE TRIGGER analyst_revision_\(table)_\(event.lowercased())
                        AFTER \(event) ON \(table)
                        BEGIN
                            UPDATE analyst_ledger_state
                            SET revision = revision + 1, updated_at = strftime('%s', 'now')
                            WHERE id = 1;
                        END;
                        """)
                }
            }
        }
        migrator.registerMigration("v11_memory_proposals", migrate: Self.createProposalTables)
        migrator.registerMigration("v12_investigations") { db in
            try db.execute(sql: "ALTER TABLE analyst_turns ADD COLUMN investigation_json BLOB")
        }
        migrator.registerMigration("v13_reply_wording") { db in
            try db.execute(sql: "ALTER TABLE analyst_turns ADD COLUMN reply_wording TEXT")
        }
        migrator.registerMigration("v14_reports") { db in
            try db.execute(sql: """
                CREATE TABLE reports (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    as_of TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    ledger_revision INTEGER NOT NULL,
                    report_json BLOB NOT NULL
                );
                CREATE INDEX reports_created ON reports(created_at DESC);
                """)
        }
        migrator.registerMigration("v15_goals", migrate: Self.createGoalTables)
        migrator.registerMigration("v16_market_history", migrate: Self.createMarketHistoryTable)
        try migrator.migrate(db)
        let ro = try LedgerReader(path: path, key: key)
        writer = db; reader = ro
    }
    func fetchAccounts() throws -> [Account] {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM accounts").map { r in
            Account(id: UUID(uuidString: r["id"])!, name: r["name"], institution: r["institution"], kind: AccountKind(rawValue: r["kind"])!, balance: Decimal(string: r["balance"])!, isActive: r["isActive"])
        } }
    }
    func fetchTransactions() throws -> [Transaction] {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions ORDER BY postedAt DESC").map(Self.transaction)
        }
    }
    private static func account(_ r: Row) -> Account {
        Account(id: UUID(uuidString: r["id"])!, name: r["name"], institution: r["institution"], kind: AccountKind(rawValue: r["kind"])!, balance: Decimal(string: r["balance"])!, isActive: r["isActive"])
    }

    static func transaction(_ r: Row) -> Transaction {
        Transaction(id: UUID(uuidString: r["id"])!, accountID: UUID(uuidString: r["accountID"])!, postedAt: Date(timeIntervalSince1970: r["postedAt"]), merchant: r["merchant"], amount: Decimal(string: r["amount"])!, category: r["category"], memo: r["memo"], sourceID: r["sourceID"], needsReview: r["needsReview"], isTransfer: r["isTransfer"])
    }
    func fetchHoldings() throws -> [Holding] {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM holdings").map { r in
            let price: String? = r["marketPrice"]
            let cost: String = r["costBasis"]; let value: String? = r["currentValue"]
            let quantity: String = r["quantity"]
            return Holding(id: UUID(uuidString: r["id"])!, accountID: UUID(uuidString: r["accountID"])!, symbol: r["symbol"], name: r["name"], quantity: Decimal(string: quantity), costBasis: Decimal(string: cost), marketPrice: price.flatMap { Decimal(string: $0) }, currentValue: value.flatMap { Decimal(string: $0) })
        } }
    }
    func save(accounts: [Account]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in for a in accounts { try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=excluded.name, institution=excluded.institution, kind=excluded.kind, balance=excluded.balance, isActive=excluded.isActive", arguments: [a.id.uuidString, a.name, a.institution, a.kind.rawValue, "\(a.balance)", a.isActive]) } }
    }
    func save(transactions: [Transaction]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in for t in transactions { try db.execute(sql: "INSERT INTO transactions VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING", arguments: [t.id.uuidString, t.accountID.uuidString, t.postedAt.timeIntervalSince1970, t.merchant, "\(t.amount)", t.category, t.memo, t.sourceID, t.needsReview, t.isTransfer]) } }
    }
    func importTransactions(account: Account, transactions: [Transaction], today: Date = PendingTransaction.ledgerDay(.now)) throws -> Int {
        guard let writer else { throw DatabaseError.locked }
        return try writer.write { db in
            try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING", arguments: [account.id.uuidString, account.name, account.institution, account.kind.rawValue, "\(account.balance)", account.isActive])
            var added = 0
            for t in transactions {
                try db.execute(sql: "INSERT INTO transactions VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(sourceID) DO NOTHING", arguments: [t.id.uuidString, t.accountID.uuidString, t.postedAt.timeIntervalSince1970, t.merchant, "\(t.amount)", t.category, t.memo, t.sourceID, t.needsReview, t.isTransfer])
                added += db.changesCount
            }
            if added > 0 { try Self.reconcilePending(db, today: today) }
            return added
        }
    }
    func save(holdings: [Holding]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in for h in holdings { try db.execute(sql: "INSERT INTO holdings (id, accountID, symbol, name, quantity, costBasis, marketPrice, currentValue) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET accountID=excluded.accountID, symbol=excluded.symbol, name=excluded.name, quantity=excluded.quantity, costBasis=excluded.costBasis, marketPrice=excluded.marketPrice, currentValue=excluded.currentValue", arguments: [h.id.uuidString, h.accountID.uuidString, h.symbol, h.name, h.quantity.map { "\($0)" } ?? "", h.costBasis.map { "\($0)" } ?? "", h.marketPrice.map { "\($0)" }, h.currentValue.map { "\($0)" }]) } }
    }
    func importBrokeragePositions(account: Account, brokerageNumber: String, holdings: [Holding], importedAt: Date = Date()) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            try Self.importBrokeragePositionsInTransaction(
                db,
                account: account,
                brokerageNumber: brokerageNumber,
                holdings: holdings,
                importedAt: importedAt
            )
        }
    }

    private static func importBrokeragePositionsInTransaction(
        _ db: Database,
        account: Account,
        brokerageNumber: String,
        holdings: [Holding],
        importedAt: Date = Date()
    ) throws {
        let linked: String? = try String.fetchOne(db, sql: "SELECT brokerageNumber FROM brokerage_account_links WHERE accountID = ?", arguments: [account.id.uuidString])
        guard linked == nil || linked == brokerageNumber else { throw CSVError.invalid("This account is linked to a different brokerage account.") }
        let other: String? = try String.fetchOne(db, sql: "SELECT accountID FROM brokerage_account_links WHERE brokerageNumber = ?", arguments: [brokerageNumber])
        guard other == nil || other == account.id.uuidString else { throw CSVError.invalid("This brokerage account is already linked to another account.") }
        try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET balance=excluded.balance", arguments: [account.id.uuidString, account.name, account.institution, account.kind.rawValue, "\(account.balance)", account.isActive])
        try db.execute(sql: "INSERT INTO brokerage_account_links VALUES (?, ?) ON CONFLICT(accountID) DO NOTHING", arguments: [account.id.uuidString, brokerageNumber])
        try db.execute(sql: """
            INSERT INTO portfolio_records (accountID, day, imported_at, value) VALUES (?, ?, ?, ?)
            ON CONFLICT(accountID, day) DO UPDATE SET imported_at=excluded.imported_at, value=excluded.value
            """, arguments: [account.id.uuidString, MarketDay.date(importedAt).timeIntervalSince1970,
                               importedAt.timeIntervalSince1970, account.balance.description])
        let observation = BalanceObservation(
            accountID: account.id,
            effectiveDate: importedAt,
            cutoffBoundary: .endOfDay,
            recordedAt: importedAt,
            rawAmount: account.balance,
            accountKind: account.kind,
            debtConvention: .signed,
            currency: "USD",
            sourceKind: .brokerageSnapshot,
            provenance: "brokerage:\(brokerageNumber)"
        )
        try Self.insertBalanceObservation(db, observation: observation)
        try db.execute(sql: "DELETE FROM holdings WHERE accountID = ?", arguments: [account.id.uuidString])
        for h in holdings { try db.execute(sql: "INSERT INTO holdings (id, accountID, symbol, name, quantity, costBasis, marketPrice, currentValue) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", arguments: [h.id.uuidString, h.accountID.uuidString, h.symbol, h.name, h.quantity.map { "\($0)" } ?? "", h.costBasis.map { "\($0)" } ?? "", h.marketPrice.map { "\($0)" }, h.currentValue.map { "\($0)" }]) }
    }
    func executeReadOnly(sql: String, access: LedgerAccess = .targeted) async throws -> LedgerResult {
        guard let reader else { throw DatabaseError.locked }
        return try await reader.read(sql.trimmingCharacters(in: .whitespacesAndNewlines), access: access)
    }
}

extension DatabaseManager {
    func saveMarketData(_ items: [MarketSecurity]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            let insert = try db.makeStatement(sql: "INSERT INTO price_history (symbol, price_date, adj_close) VALUES (?, ?, ?)")
            for item in items {
                let profile = try item.profile.map { try JSONEncoder().encode($0) }
                try db.execute(sql: """
                    INSERT INTO market_securities (symbol, last_price, updated_at, instrument, fetched_at, profile_json)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(symbol) DO UPDATE SET last_price=excluded.last_price, updated_at=excluded.updated_at,
                        instrument=excluded.instrument, fetched_at=excluded.fetched_at,
                        profile_json=COALESCE(excluded.profile_json, market_securities.profile_json)
                    WHERE excluded.updated_at >= market_securities.updated_at OR market_securities.updated_at IS NULL
                    """, arguments: [item.symbol, item.price.description, item.asOf.timeIntervalSince1970,
                                      item.instrument, item.fetchedAt.timeIntervalSince1970, profile])
                guard db.changesCount > 0, item.history.count > 1 else { continue }
                // Replace a whole adjusted series together so revisions and splits don't create jumps.
                try db.execute(sql: "DELETE FROM price_history WHERE symbol = ?", arguments: [item.symbol])
                for (date, close) in item.history {
                    try insert.execute(arguments: [item.symbol, date.timeIntervalSince1970, String(close)])
                }
            }
        }
    }

    func saveAllocation(_ preferences: AllocationPreferences) throws {
        guard let writer else { throw DatabaseError.locked }
        guard preferences.valid else { throw CSVError.invalid("Allocation targets must total 100%.") }
        let json = try JSONEncoder().encode(preferences)
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO allocation_settings (id, preferences) VALUES (1, ?)
                ON CONFLICT(id) DO UPDATE SET preferences=excluded.preferences
                """, arguments: [json])
        }
    }

    func portfolioData(symbols: Set<String>) throws -> PortfolioData {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read { db in
            var result = PortfolioData()
            result.trades = try Self.readInvestmentTrades(db)
            result.stockHistory = try Self.stockHistory(db)
            for link in try Row.fetchAll(db, sql: "SELECT accountID, brokerageNumber FROM brokerage_account_links") {
                if let id = UUID(uuidString: link["accountID"]) { result.brokerageNumbers[id] = link["brokerageNumber"] }
            }
            if let json = try Data.fetchOne(db, sql: "SELECT preferences FROM allocation_settings WHERE id = 1") {
                result.preferences = try JSONDecoder().decode(AllocationPreferences.self, from: json)
            }
            result.records = try Row.fetchAll(db, sql: "SELECT * FROM portfolio_records ORDER BY imported_at").compactMap { row in
                guard let id = UUID(uuidString: row["accountID"]), let value = Decimal(string: row["value"]) else { return nil }
                return PortfolioRecord(accountID: id, importedAt: Date(timeIntervalSince1970: row["imported_at"]), value: value)
            }
            for symbol in symbols.union([MarketDataClient.benchmark]) {
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM market_securities WHERE symbol = ?", arguments: [symbol]),
                      let raw: String = row["last_price"], let price = Decimal(string: raw),
                      let asOf: Double = row["updated_at"], let fetched: Double = row["fetched_at"],
                      let instrument: String = row["instrument"] else { continue }
                let json: Data? = row["profile_json"]
                let profile = json.flatMap { try? JSONDecoder().decode(SecurityProfile.self, from: $0) }
                var history: [Date: Double] = [:]
                let rows = try Row.fetchCursor(db, sql: "SELECT price_date, adj_close FROM price_history WHERE symbol = ?", arguments: [symbol])
                while let point = try rows.next() {
                    if let close = Double(point["adj_close"] as String), close.isFinite, close > 0 {
                        history[Date(timeIntervalSince1970: point["price_date"])] = close
                    }
                }
                result.securities[symbol] = MarketSecurity(symbol: symbol, price: price, asOf: Date(timeIntervalSince1970: asOf),
                    fetchedAt: Date(timeIntervalSince1970: fetched), instrument: instrument, history: history, profile: profile)
            }
            return result
        }
    }
}

extension DatabaseManager {
    private static func openPending(_ db: Database) throws -> [PendingTransaction] {
        try Row.fetchAll(db, sql: """
            SELECT * FROM pending_transactions WHERE postedID IS NULL AND dismissed = 0 ORDER BY day DESC
            """).map { row in
                guard let id = UUID(uuidString: row["id"]), let accountID = UUID(uuidString: row["accountID"]),
                      let amount = Decimal(string: row["amount"]) else { throw DatabaseError.unsupportedSchema }
                return PendingTransaction(id: id, accountID: accountID, day: Date(timeIntervalSince1970: row["day"]),
                                          merchant: row["merchant"], amount: amount, sourceID: row["sourceID"], isTransfer: row["isTransfer"])
            }
    }

    func fetchPending() throws -> [PendingTransaction] {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read(Self.openPending)
    }

    /// A stable source ID makes retries safe even after resolution.
    @discardableResult
    func addPending(_ items: [PendingTransaction], today: Date = PendingTransaction.ledgerDay(.now)) throws -> Int {
        guard let writer else { throw DatabaseError.locked }
        return try writer.write { db in
            try Self.insertPending(db, items: items, today: today)
        }
    }

    private static func insertPending(_ db: Database, items: [PendingTransaction], today: Date) throws -> Int {
        var added = 0
        for item in items {
            guard !item.merchant.isEmpty, !item.sourceID.isEmpty, !item.amount.isNaN, item.amount != 0 else {
                throw CSVError.invalid("Provide a merchant, source identifier and nonzero amount.")
            }
            try db.execute(sql: """
                INSERT INTO pending_transactions (id, accountID, day, merchant, amount, sourceID, isTransfer)
                VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(accountID, sourceID) DO NOTHING
                """, arguments: [item.id.uuidString, item.accountID.uuidString, item.day.timeIntervalSince1970,
                                  item.merchant, item.amount.description, item.sourceID, item.isTransfer])
            added += db.changesCount
        }
        if added > 0 { try Self.reconcilePending(db, today: today) }
        return added
    }

    func applySummary(account: Account, balance: Decimal?, summary: GmailSummary,
                      items: [PendingTransaction]) throws -> Int {
        guard let writer else { throw DatabaseError.locked }
        guard items.allSatisfy({ $0.accountID == account.id }), balance != nil || !items.isEmpty else {
            throw GmailError("Review the selected account and amounts.")
        }
        return try writer.write { db in
            let id = account.id.uuidString
            guard let row = try Row.fetchOne(db, sql: """
                SELECT balance FROM accounts WHERE id = ? AND isActive = 1 AND kind IN ('checking', 'savings')
                """, arguments: [id]), Decimal(string: row["balance"]) == account.balance else {
                throw GmailError("Account changed. Refresh and review the balance again.")
            }
            if let balance {
                let source = "cu-balance:" + id
                let timestamp = summary.date.timeIntervalSince1970
                let latest = try Double.fetchOne(db, sql: "SELECT MAX(processed_at) FROM ingestion_log WHERE source_type = ?", arguments: [source])
                guard !balance.isNaN, latest.map({ timestamp > $0 }) ?? true else {
                    throw GmailError("This balance is already saved or a newer summary was applied. Skip the balance to import transactions only.")
                }
                try db.execute(sql: "UPDATE accounts SET balance = ? WHERE id = ?", arguments: [balance.description, id])
                try db.execute(sql: """
                    INSERT INTO ingestion_log (source_type, source_identifier, records_added, processed_at)
                    VALUES (?, ?, 1, ?)
                    """, arguments: [source, source + ":" + StatementPreview.fingerprint(summary.id), timestamp])
                let kind = AccountKind(rawValue: try String.fetchOne(db, sql: "SELECT kind FROM accounts WHERE id = ?", arguments: [id]) ?? "checking") ?? .checking
                let observation = BalanceObservation(
                    accountID: account.id,
                    effectiveDate: summary.date,
                    cutoffBoundary: .endOfDay,
                    recordedAt: Date(),
                    rawAmount: balance,
                    accountKind: kind,
                    debtConvention: .signed,
                    currency: "USD",
                    sourceKind: .gmailSummary,
                    provenance: "gmail:\(StatementPreview.fingerprint(summary.id))"
                )
                try Self.insertBalanceObservation(db, observation: observation)
            }
            return try Self.insertPending(db, items: items, today: PendingTransaction.ledgerDay(.now))
        }
    }
}

extension DatabaseManager {
    private static func pendingReviews(_ db: Database) throws -> [ReconciliationEngine.Review] {
        let pending = try openPending(db)
        guard let earliest = pending.map(\.day).min() else { return [] }
        let available = try Row.fetchAll(db, sql: """
            SELECT t.* FROM transactions t WHERE t.postedAt >= ?
            AND NOT EXISTS (SELECT 1 FROM pending_transactions p WHERE p.postedID = t.id)
            ORDER BY t.postedAt DESC
            """, arguments: [earliest.timeIntervalSince1970]).map(transaction)
        return ReconciliationEngine().reviews(pending, available: available)
    }

    func pendingReviews() throws -> [ReconciliationEngine.Review] {
        guard let writer else { throw DatabaseError.locked }
        return try writer.read(Self.pendingReviews)
    }

    private static func reconcilePending(_ db: Database, today: Date) throws {
        for review in try pendingReviews(db) where !review.isStale(on: today) {
            if let postedID = review.automatic {
                try resolve(db, id: review.id, postedID: postedID)
            }
        }
    }

    private static func resolve(_ db: Database, id: UUID, postedID: UUID?) throws {
        try db.execute(sql: """
            UPDATE pending_transactions SET postedID = ?, dismissed = ?
            WHERE id = ? AND postedID IS NULL AND dismissed = 0
            """, arguments: [postedID?.uuidString, postedID == nil, id.uuidString])
        guard db.changesCount == 1 else { throw CSVError.invalid("This item was already resolved.") }
    }

    func resolvePending(id: UUID, postedID: UUID?) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            if let postedID {
                let review = try Self.pendingReviews(db).first { $0.id == id }
                guard review?.candidates.contains(where: { $0.id == postedID }) == true else {
                    throw CSVError.invalid("This posting is no longer a possible match. Refresh and try again.")
                }
            }
            try Self.resolve(db, id: id, postedID: postedID)
        }
    }
}

extension DatabaseManager {
    private static func readInvestmentTrades(_ db: Database) throws -> [InvestmentTrade] {
        try Row.fetchAll(db, sql: "SELECT * FROM investment_trades ORDER BY day DESC, rowid DESC").map { row in
            guard let id = UUID(uuidString: row["id"]), let account = UUID(uuidString: row["accountID"]),
                  let kind = InvestmentTrade.Kind(rawValue: row["kind"]),
                  let shares = Decimal(string: row["shares"]), let amount = Decimal(string: row["amount"])
            else { throw CSVError.invalid("An investment activity record could not be read.") }
            return try InvestmentTrade(id: id, accountID: account, symbol: row["symbol"],
                                       day: Date(timeIntervalSince1970: row["day"]), kind: kind, shares: shares, amount: amount)
        }
    }

    func addInvestmentHistory(_ batch: InvestmentHistoryImport, accountID: UUID) throws -> Int {
        guard let writer else { throw DatabaseError.locked }
        return try writer.write { db in
            try Self.addInvestmentHistoryInTransaction(db, batch: batch, accountID: accountID)
        }
    }

    private static func addInvestmentHistoryInTransaction(_ db: Database, batch: InvestmentHistoryImport, accountID: UUID) throws -> Int {
        let linked = try String.fetchOne(db, sql: "SELECT brokerageNumber FROM brokerage_account_links WHERE accountID = ?",
                                         arguments: [accountID.uuidString])
        guard let linked, batch.accountNumber == nil || batch.accountNumber == linked,
              batch.trades.allSatisfy({ $0.key.accountID == accountID }) else {
            throw CSVError.invalid("This activity does not match the selected positions account. Check the export and account.")
        }
        let additions = InvestmentTrade.additions(batch.trades, existing: try Self.readInvestmentTrades(db))
        let insert = try db.makeStatement(sql: """
            INSERT INTO investment_trades (id, accountID, symbol, day, kind, shares, amount) VALUES (?, ?, ?, ?, ?, ?, ?)
            """)
        for row in additions {
            try insert.execute(arguments: [row.id.uuidString, accountID.uuidString, row.key.symbol,
                row.day.timeIntervalSince1970, row.kind.rawValue, row.shares.description, row.amount.description])
        }
        return additions.count
    }

    func removeInvestmentTrade(_ trade: InvestmentTrade) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM investment_trades WHERE id = ? AND accountID = ?",
                           arguments: [trade.id.uuidString, trade.key.accountID.uuidString])
        }
    }

    /// Clears all accounts, transactions, holdings, reconciliation records, and saved
    /// analyst conversations while preserving the encrypted database file, Keychain key,
    /// schema migrations, and Gmail credentials.
    func resetLedgerData() async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            let tables = [
                "reports",
                "goals",
                "analyst_turns",
                "analyst_threads",
                "change_proposals",
                "memories",
                "transfer_candidates",
                "balance_observations",
                "import_batch_items",
                "import_batches",
                "pending_transactions",
                "investment_trades",
                "portfolio_records",
                "brokerage_account_links",
                "holdings",
                "transactions",
                "accounts",
                "ingestion_log",
                "allocation_settings",
                "investment_profile",
                "categorization_rules",
                "categories",
            ]
            for table in tables {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.execute(
                sql: "UPDATE analyst_ledger_state SET revision = 1, updated_at = ? WHERE id = 1",
                arguments: [Date().timeIntervalSince1970]
            )
        }
    }
}

extension DatabaseManager: ConversationStore {
    func fetchLedgerRevision() async throws -> Int64 {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT revision FROM analyst_ledger_state WHERE id = 1") ?? 1
        }
    }

    func fetchConversationThreads(matching query: String = "") async throws -> [ConversationThread] {
        guard let writer else { throw DatabaseError.locked }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await writer.read { db in
            let rows: [Row]
            let sqlBase = """
                SELECT th.id, th.title, th.created_at, th.updated_at, th.resolved_scope_json,
                       (SELECT COUNT(*) FROM analyst_turns tr WHERE tr.thread_id = th.id) AS turn_count,
                       COALESCE((SELECT tr.question FROM analyst_turns tr WHERE tr.thread_id = th.id ORDER BY tr.sequence DESC LIMIT 1), '') AS last_question
                FROM analyst_threads th
                """
            if trimmed.isEmpty {
                rows = try Row.fetchAll(db, sql: sqlBase + " ORDER BY th.updated_at DESC, th.rowid DESC")
            } else {
                let escaped = trimmed
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                let pattern = "%\(escaped)%"
                rows = try Row.fetchAll(db, sql: sqlBase + """
                     WHERE th.title LIKE ? ESCAPE '\\'
                        OR EXISTS (
                            SELECT 1 FROM analyst_turns tr
                            WHERE tr.thread_id = th.id
                              AND (tr.question LIKE ? ESCAPE '\\' OR tr.answer LIKE ? ESCAPE '\\')
                        )
                     ORDER BY th.updated_at DESC, th.rowid DESC
                    """, arguments: [pattern, pattern, pattern])
            }
            let decoder = JSONDecoder()
            return try rows.map { row in
                guard let id = UUID(uuidString: row["id"]) else { throw DatabaseError.unsupportedSchema }
                let scopeJSON: String? = row["resolved_scope_json"]
                let scope = scopeJSON.flatMap { try? decoder.decode(ConversationScope.self, from: Data($0.utf8)) }
                return ConversationThread(
                    id: id,
                    title: row["title"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
                    scope: scope,
                    lastTurnPreview: row["last_question"],
                    turnCount: row["turn_count"]
                )
            }
        }
    }

    func fetchConversationTurns(threadID: UUID) async throws -> [ConversationTurn] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM analyst_turns WHERE thread_id = ? ORDER BY sequence ASC
                """, arguments: [threadID.uuidString])
            let decoder = JSONDecoder()
            return try rows.map { row in
                guard let id = UUID(uuidString: row["id"]),
                      let tid = UUID(uuidString: row["thread_id"]),
                      let status = TurnStatus(rawValue: row["status"]),
                      let mode = AnalystMode(rawValue: row["mode"])
                else { throw DatabaseError.unsupportedSchema }
                let rowsData: Data = row["rows_json"]
                let decodedRows = (try? decoder.decode([[String: String]].self, from: rowsData)) ?? []
                let scopeJSON: String? = row["resolved_scope_json"]
                let scope = scopeJSON.flatMap { try? decoder.decode(ConversationScope.self, from: Data($0.utf8)) }
                let truncatedInt: Int = row["truncated"]
                return ConversationTurn(
                    id: id,
                    threadID: tid,
                    sequence: row["sequence"],
                    question: row["question"],
                    answer: row["answer"],
                    status: status,
                    model: row["model"],
                    mode: mode,
                    sql: row["sql"],
                    rows: decodedRows,
                    truncated: truncatedInt != 0,
                    scope: scope,
                    ledgerRevision: row["ledger_revision"],
                    elapsedMilliseconds: row["elapsed_ms"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
                    evidence: (row["evidence_json"] as Data?).flatMap { try? decoder.decode([ToolEvidence].self, from: $0) } ?? [],
                    proposalID: (row["proposal_id"] as String?).flatMap(UUID.init(uuidString:)),
                    memoryID: (row["memory_id"] as String?).flatMap(UUID.init(uuidString:)),
                    memoryRevision: row["memory_revision"],
                    investigation: (row["investigation_json"] as Data?).flatMap { try? decoder.decode(Investigation.self, from: $0) },
                    wording: (row["reply_wording"] as String?).flatMap(ReplyWording.init(rawValue:)),
                    goalID: (row["goal_id"] as String?).flatMap(UUID.init(uuidString:))
                )
            }
        }
    }

    func saveConversationThread(_ thread: ConversationThread) async throws {
        guard let writer else { throw DatabaseError.locked }
        let encoder = JSONEncoder()
        let scopeJSON = try thread.scope.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO analyst_threads (id, title, created_at, updated_at, resolved_scope_json)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    updated_at = excluded.updated_at,
                    resolved_scope_json = excluded.resolved_scope_json
                """, arguments: [
                    thread.id.uuidString,
                    thread.title,
                    thread.createdAt.timeIntervalSince1970,
                    thread.updatedAt.timeIntervalSince1970,
                    scopeJSON
                ])
        }
    }

    func saveConversationTurn(_ turn: ConversationTurn) async throws {
        guard let writer else { throw DatabaseError.locked }
        let encoder = JSONEncoder()
        let rowsData = try encoder.encode(turn.rows)
        let evidenceData = turn.evidence.isEmpty ? nil : try encoder.encode(turn.evidence)
        let investigationData = try turn.investigation.map { try encoder.encode($0) }
        let scopeJSON = try turn.scope.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try await writer.write { db in
            let threadExists = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM analyst_threads WHERE id = ?)
                """, arguments: [turn.threadID.uuidString]) ?? false
            guard threadExists else { throw CancellationError() }

            try db.execute(sql: """
                INSERT INTO analyst_turns (
                    id, thread_id, sequence, question, answer, status, model, mode,
                    sql, rows_json, truncated, resolved_scope_json, ledger_revision,
                    elapsed_ms, created_at, updated_at, evidence_json,
                    proposal_id, memory_id, memory_revision, investigation_json, reply_wording, goal_id
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    question = excluded.question,
                    answer = excluded.answer,
                    status = excluded.status,
                    model = excluded.model,
                    mode = excluded.mode,
                    sql = excluded.sql,
                    rows_json = excluded.rows_json,
                    truncated = excluded.truncated,
                    resolved_scope_json = excluded.resolved_scope_json,
                    ledger_revision = excluded.ledger_revision,
                    elapsed_ms = excluded.elapsed_ms,
                    evidence_json = excluded.evidence_json,
                    proposal_id = excluded.proposal_id,
                    memory_id = excluded.memory_id,
                    memory_revision = excluded.memory_revision,
                    investigation_json = excluded.investigation_json,
                    reply_wording = excluded.reply_wording,
                    goal_id = excluded.goal_id,
                    updated_at = excluded.updated_at
                """, arguments: [
                    turn.id.uuidString,
                    turn.threadID.uuidString,
                    turn.sequence,
                    turn.question,
                    turn.answer,
                    turn.status.rawValue,
                    turn.model,
                    turn.mode.rawValue,
                    turn.sql,
                    rowsData,
                    turn.truncated ? 1 : 0,
                    scopeJSON,
                    turn.ledgerRevision,
                    turn.elapsedMilliseconds,
                    turn.createdAt.timeIntervalSince1970,
                    turn.updatedAt.timeIntervalSince1970,
                    evidenceData,
                    turn.proposalID?.uuidString,
                    turn.memoryID?.uuidString,
                    turn.memoryRevision,
                    investigationData,
                    turn.wording?.rawValue,
                    turn.goalID?.uuidString
                ])

            try db.execute(sql: """
                UPDATE analyst_threads
                SET updated_at = ?, resolved_scope_json = (
                    SELECT resolved_scope_json FROM analyst_turns
                    WHERE thread_id = analyst_threads.id ORDER BY sequence DESC LIMIT 1
                )
                WHERE id = ?
                """, arguments: [
                    turn.updatedAt.timeIntervalSince1970,
                    turn.threadID.uuidString
                ])
        }
    }

    func renameConversationThread(id: UUID, title: String) async throws {
        guard let writer else { throw DatabaseError.locked }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE analyst_threads SET title = ?, updated_at = ? WHERE id = ?
                """, arguments: [trimmed, Date().timeIntervalSince1970, id.uuidString])
        }
    }

    func deleteConversationThread(id: UUID) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            try Self.detachChanges(db, threadID: id)
            try db.execute(sql: "DELETE FROM analyst_threads WHERE id = ?", arguments: [id.uuidString])
        }
    }
}

// MARK: - Phase 05: Staged Imports, Balance Observations & Transfer Candidates

extension DatabaseManager {
    func stageTransactionImport(
        account: Account,
        isNewAccount: Bool,
        parsed: [Transaction],
        sourceType: String,
        sourceName: String,
        fileFingerprint: String,
        signInterpretation: String
    ) async throws -> StagedTransactionImport {
        guard let writer else { throw DatabaseError.locked }
        let existing = try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions WHERE accountID = ?", arguments: [account.id.uuidString])
                .map(Self.transaction)
        }
        return ImportStagingEngine.stage(
            account: account,
            isNewAccount: isNewAccount,
            parsed: parsed,
            existing: existing,
            sourceType: sourceType,
            sourceName: sourceName,
            fileFingerprint: fileFingerprint,
            signInterpretation: signInterpretation
        )
    }

    @discardableResult
    func commitStagedImport(
        _ staged: StagedTransactionImport,
        today: Date = PendingTransaction.ledgerDay(.now)
    ) async throws -> ImportBatchRecord {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.write { db in
            try Self.commitStagedImportInTransaction(db, staged: staged, today: today)
        }
    }

    private static func commitStagedImportInTransaction(
        _ db: Database,
        staged: StagedTransactionImport,
        today: Date
    ) throws -> ImportBatchRecord {
        let now = Date()
        let batch = ImportBatchRecord(
            id: staged.id,
            accountID: staged.account.id,
            sourceType: staged.sourceType,
            sourceName: staged.sourceName,
            fileFingerprint: staged.fileFingerprint,
            status: "committed",
            parsedCount: staged.parsedCount,
            newCount: staged.newCount,
            duplicateCount: staged.duplicateCount,
            conflictCount: staged.conflictCount,
            skippedCount: staged.skippedCount,
            dateStart: staged.dateRange?.lowerBound,
            dateEnd: staged.dateRange?.upperBound,
            signSummary: staged.signInterpretation,
            balanceEffect: staged.balanceEffect,
            createdAt: now,
            rolledBackAt: nil
        )

        try db.execute(sql: """
            INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING
            """, arguments: [
                staged.account.id.uuidString, staged.account.name, staged.account.institution,
                staged.account.kind.rawValue, "\(staged.account.balance)", staged.account.isActive
            ])

        try db.execute(sql: """
            INSERT INTO import_batches (
                id, account_id, source_type, source_name, file_fingerprint, status,
                parsed_count, new_count, duplicate_count, conflict_count, skipped_count,
                date_start, date_end, sign_summary, balance_effect, created_at, rolled_back_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
            """, arguments: [
                batch.id.uuidString, batch.accountID.uuidString, batch.sourceType, batch.sourceName,
                batch.fileFingerprint, batch.status, batch.parsedCount, batch.newCount,
                batch.duplicateCount, batch.conflictCount, batch.skippedCount,
                batch.dateStart?.timeIntervalSince1970, batch.dateEnd?.timeIntervalSince1970,
                batch.signSummary, batch.balanceEffect, batch.createdAt.timeIntervalSince1970
            ])

        var changed = 0
        let encoder = JSONEncoder()

        func insertNew(_ t: Transaction, derivedSourceID: String? = nil) throws {
            let effectiveSource = derivedSourceID ?? t.sourceID
            try db.execute(sql: """
                INSERT INTO transactions VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    t.id.uuidString, t.accountID.uuidString, t.postedAt.timeIntervalSince1970,
                    t.merchant, "\(t.amount)", t.category, t.memo, effectiveSource,
                    t.needsReview, t.isTransfer
                ])
            changed += db.changesCount
            try db.execute(sql: """
                INSERT INTO import_batch_items (batch_id, transaction_id, action, previous_row_json)
                VALUES (?, ?, 'inserted', NULL)
                """, arguments: [batch.id.uuidString, t.id.uuidString])
        }

        for t in staged.newTransactions {
            try insertNew(t)
        }

        for conflict in staged.conflicts {
            switch conflict.resolution {
            case .skip:
                continue
            case .importAsNew:
                let derived: String?
                if conflict.reason == .sameSourceDifferentContent, let sid = conflict.incoming.sourceID {
                    derived = "\(sid)|sep|\(conflict.incoming.id.uuidString)"
                } else {
                    derived = conflict.incoming.sourceID
                }
                try insertNew(conflict.incoming, derivedSourceID: derived)
            case .replaceExisting:
                guard let existingRow = try Row.fetchOne(db, sql: "SELECT * FROM transactions WHERE id = ?", arguments: [conflict.existing.id.uuidString]) else {
                    throw CSVError.invalid("The conflicting transaction is no longer in the ledger.")
                }
                let previous = Self.transaction(existingRow)
                let previousData = try encoder.encode(previous)
                try db.execute(sql: """
                    UPDATE transactions
                    SET postedAt = ?, merchant = ?, amount = ?,
                        category = CASE WHEN needsReview = 0 THEN category ELSE COALESCE(?, category) END,
                        memo = COALESCE(?, memo)
                    WHERE id = ?
                    """, arguments: [
                        conflict.incoming.postedAt.timeIntervalSince1970,
                        conflict.incoming.merchant,
                        "\(conflict.incoming.amount)",
                        conflict.incoming.category,
                        conflict.incoming.memo,
                        conflict.existing.id.uuidString
                    ])
                changed += db.changesCount
                try db.execute(sql: """
                    INSERT INTO import_batch_items (batch_id, transaction_id, action, previous_row_json)
                    VALUES (?, ?, 'replaced', ?)
                    """, arguments: [batch.id.uuidString, conflict.existing.id.uuidString, previousData])
            }
        }

        if changed > 0 {
            try Self.reconcilePending(db, today: today)
        }
        return batch
    }

    func fetchImportBatches(limit: Int = 50) async throws -> [ImportBatchRecord] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM import_batches ORDER BY created_at DESC LIMIT ?
                """, arguments: [limit]).map { row in
                guard let id = UUID(uuidString: row["id"]),
                      let accountID = UUID(uuidString: row["account_id"]) else {
                    throw DatabaseError.unsupportedSchema
                }
                let start: Double? = row["date_start"]
                let end: Double? = row["date_end"]
                let rolled: Double? = row["rolled_back_at"]
                return ImportBatchRecord(
                    id: id,
                    accountID: accountID,
                    sourceType: row["source_type"],
                    sourceName: row["source_name"],
                    fileFingerprint: row["file_fingerprint"],
                    status: row["status"],
                    parsedCount: row["parsed_count"],
                    newCount: row["new_count"],
                    duplicateCount: row["duplicate_count"],
                    conflictCount: row["conflict_count"],
                    skippedCount: row["skipped_count"],
                    dateStart: start.map { Date(timeIntervalSince1970: $0) },
                    dateEnd: end.map { Date(timeIntervalSince1970: $0) },
                    signSummary: row["sign_summary"],
                    balanceEffect: row["balance_effect"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    rolledBackAt: rolled.map { Date(timeIntervalSince1970: $0) }
                )
            }
        }
    }

    func rollbackImportBatch(id: UUID, today: Date = PendingTransaction.ledgerDay(.now)) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            guard let batchRow = try Row.fetchOne(db, sql: "SELECT status FROM import_batches WHERE id = ?", arguments: [id.uuidString]) else {
                throw CSVError.invalid("Import batch could not be found.")
            }
            guard (batchRow["status"] as String) == "committed" else {
                throw CSVError.invalid("This import batch has already been rolled back.")
            }
            let items = try Row.fetchAll(db, sql: """
                SELECT transaction_id, action, previous_row_json FROM import_batch_items WHERE batch_id = ?
                """, arguments: [id.uuidString])
            let decoder = JSONDecoder()
            for item in items {
                let txID: String = item["transaction_id"]
                let action: String = item["action"]
                if action == "inserted" {
                    try db.execute(sql: "UPDATE pending_transactions SET postedID = NULL WHERE postedID = ?", arguments: [txID])
                    let linkedCandidates = try Self.readTransferCandidates(db).filter {
                        $0.outflowID?.uuidString == txID || $0.secondaryOutflowID?.uuidString == txID || $0.inflowID?.uuidString == txID
                    }
                    for candidate in linkedCandidates where candidate.status == .approved {
                        if let oid = candidate.outflowID, oid.uuidString != txID, let prev = candidate.previousOutflowIsTransfer {
                            try db.execute(sql: "UPDATE transactions SET isTransfer = ? WHERE id = ?", arguments: [prev, oid.uuidString])
                        }
                        if let sid = candidate.secondaryOutflowID, sid.uuidString != txID, let prev = candidate.previousSecondaryOutflowIsTransfer {
                            try db.execute(sql: "UPDATE transactions SET isTransfer = ? WHERE id = ?", arguments: [prev, sid.uuidString])
                        }
                        if let iid = candidate.inflowID, iid.uuidString != txID, let prev = candidate.previousInflowIsTransfer {
                            try db.execute(sql: "UPDATE transactions SET isTransfer = ? WHERE id = ?", arguments: [prev, iid.uuidString])
                        }
                    }
                    try db.execute(sql: "DELETE FROM transfer_candidates WHERE outflow_id = ? OR secondary_outflow_id = ? OR inflow_id = ?", arguments: [txID, txID, txID])
                    try db.execute(sql: "DELETE FROM transactions WHERE id = ?", arguments: [txID])
                } else if action == "replaced", let data: Data = item["previous_row_json"] {
                    let prev = try decoder.decode(Transaction.self, from: data)
                    try db.execute(sql: """
                        UPDATE transactions
                        SET postedAt = ?, merchant = ?, amount = ?, category = ?, memo = ?, needsReview = ?, isTransfer = ?
                        WHERE id = ?
                        """, arguments: [
                            prev.postedAt.timeIntervalSince1970, prev.merchant, "\(prev.amount)",
                            prev.category, prev.memo, prev.needsReview, prev.isTransfer, txID
                        ])
                }
            }
            try db.execute(sql: "DELETE FROM import_batch_items WHERE batch_id = ?", arguments: [id.uuidString])
            try db.execute(sql: "UPDATE import_batches SET status = 'rolledBack', rolled_back_at = ? WHERE id = ?", arguments: [Date().timeIntervalSince1970, id.uuidString])
            try Self.reconcilePending(db, today: today)
        }
    }

    private static func insertBalanceObservation(_ db: Database, observation: BalanceObservation) throws {
        try db.execute(sql: """
            INSERT INTO balance_observations (
                id, account_id, effective_date, cutoff_boundary, recorded_at,
                raw_amount, signed_balance, debt_convention, currency,
                source_kind, provenance, import_batch_id
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                observation.id.uuidString,
                observation.accountID.uuidString,
                observation.effectiveDate.timeIntervalSince1970,
                observation.cutoffBoundary.rawValue,
                observation.recordedAt.timeIntervalSince1970,
                observation.rawAmount.description,
                observation.signedBalance.description,
                observation.debtConvention.rawValue,
                observation.currency,
                observation.sourceKind.rawValue,
                observation.provenance,
                observation.importBatchID?.uuidString
            ])
    }

    func saveBalanceObservation(_ observation: BalanceObservation) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            try Self.insertBalanceObservation(db, observation: observation)
        }
    }

    /// Saves a dated balance, and the account if it is new. The account's stored balance follows
    /// its newest entry. Investment accounts keep the value from their positions file.
    func recordBalance(_ observation: BalanceObservation, newAccount: Account? = nil, now: Date = Date()) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            if let account = newAccount {
                try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?)", arguments: [
                    account.id.uuidString, account.name, account.institution, account.kind.rawValue, "\(account.balance)", account.isActive
                ])
            }
            try Self.recordBalanceInTransaction(db, observation, now: now)
        }
    }

    private static func recordBalanceInTransaction(_ db: Database, _ observation: BalanceObservation, now: Date) throws {
        let id = observation.accountID.uuidString
        guard let kind = try String.fetchOne(db, sql: "SELECT kind FROM accounts WHERE id = ?", arguments: [id]).flatMap(AccountKind.init(rawValue:)) else {
            throw CSVError.invalid("The account is no longer available.")
        }
        try insertBalanceObservation(db, observation: observation)
        let endOfToday = PendingTransaction.ledgerDay(now).addingTimeInterval(86_399)
        guard !kind.isInvestment, observation.effectiveDate <= endOfToday else { return }
        let newer = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM balance_observations WHERE account_id = ? AND effective_date > ? AND effective_date <= ?
            """, arguments: [id, observation.effectiveDate.timeIntervalSince1970, endOfToday.timeIntervalSince1970]) ?? 0
        guard newer == 0 else { return }
        try db.execute(sql: "UPDATE accounts SET balance = ? WHERE id = ?", arguments: [observation.signedBalance.description, id])
    }

    func fetchBalanceObservations(accountID: UUID? = nil) async throws -> [BalanceObservation] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            let rows: [Row]
            if let accountID {
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM balance_observations WHERE account_id = ?
                    ORDER BY effective_date ASC, recorded_at ASC
                    """, arguments: [accountID.uuidString])
            } else {
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM balance_observations ORDER BY effective_date ASC, recorded_at ASC
                    """)
            }
            return try rows.map { row in
                guard let id = UUID(uuidString: row["id"]),
                      let accID = UUID(uuidString: row["account_id"]),
                      let boundary = CutoffBoundary(rawValue: row["cutoff_boundary"]),
                      let rawAmount = Decimal(string: row["raw_amount"]),
                      let signedBalance = Decimal(string: row["signed_balance"]),
                      let convention = DebtSignConvention(rawValue: row["debt_convention"]),
                      let sourceKind = ObservationSource(rawValue: row["source_kind"]) else {
                    throw DatabaseError.unsupportedSchema
                }
                let batchStr: String? = row["import_batch_id"]
                return BalanceObservation(
                    id: id,
                    accountID: accID,
                    effectiveDate: Date(timeIntervalSince1970: row["effective_date"]),
                    cutoffBoundary: boundary,
                    recordedAt: Date(timeIntervalSince1970: row["recorded_at"]),
                    rawAmount: rawAmount,
                    signedBalance: signedBalance,
                    debtConvention: convention,
                    currency: row["currency"],
                    sourceKind: sourceKind,
                    provenance: row["provenance"],
                    importBatchID: batchStr.flatMap(UUID.init(uuidString:))
                )
            }
        }
    }

    @discardableResult
    func syncTransferCandidates() async throws -> [TransferCandidate] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.write { db in
            try Self.syncTransferCandidatesInTransaction(db)
        }
    }

    private static func syncTransferCandidatesInTransaction(_ db: Database) throws -> [TransferCandidate] {
        let accounts = try Row.fetchAll(db, sql: "SELECT * FROM accounts").map(Self.account)
        let transactions = try Row.fetchAll(db, sql: "SELECT * FROM transactions ORDER BY postedAt DESC").map(Self.transaction)
        let existing = try Self.readTransferCandidates(db)
        let detected = TransferCandidateDetector.detect(accounts: accounts, transactions: transactions, existingDecisions: existing)

        let detectedIDs = Set(detected.map { $0.id.uuidString })
        for old in existing where !detectedIDs.contains(old.id.uuidString) && old.status == .pendingReview {
            try db.execute(sql: "DELETE FROM transfer_candidates WHERE id = ?", arguments: [old.id.uuidString])
        }

        for candidate in detected {
            let reasonCode = Self.encodeUncertainty(candidate.uncertaintyReason)
            try db.execute(sql: """
                INSERT INTO transfer_candidates (
                    id, kind, outflow_id, secondary_outflow_id, inflow_id, amount,
                    fee_difference, crosses_month, requires_review, uncertainty_reason,
                    evidence, status, prev_outflow_is_transfer, prev_secondary_outflow_is_transfer,
                    prev_inflow_is_transfer, decided_at, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    crosses_month = excluded.crosses_month,
                    requires_review = excluded.requires_review,
                    uncertainty_reason = excluded.uncertainty_reason,
                    evidence = excluded.evidence
                """, arguments: [
                    candidate.id.uuidString,
                    candidate.kind.rawValue,
                    candidate.outflowID?.uuidString,
                    candidate.secondaryOutflowID?.uuidString,
                    candidate.inflowID?.uuidString,
                    candidate.amount.description,
                    candidate.feeDifference?.description,
                    candidate.crossesMonth ? 1 : 0,
                    candidate.requiresReview ? 1 : 0,
                    reasonCode,
                    candidate.evidence,
                    candidate.status.rawValue,
                    candidate.previousOutflowIsTransfer.map { $0 ? 1 : 0 },
                    candidate.previousSecondaryOutflowIsTransfer.map { $0 ? 1 : 0 },
                    candidate.previousInflowIsTransfer.map { $0 ? 1 : 0 },
                    candidate.decidedAt?.timeIntervalSince1970,
                    candidate.createdAt.timeIntervalSince1970
                ])
        }
        return try Self.readTransferCandidates(db)
    }

    func fetchTransferCandidates() async throws -> [TransferCandidate] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read(Self.readTransferCandidates)
    }

    func resolveTransferCandidate(id: UUID, decision: TransferCandidateStatus) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in try Self.resolveTransferCandidate(db, id: id, decision: decision) }
    }

    /// Approves the pairs the user saw listed, all or none. Each must still be an obvious match now.
    func approveObviousTransfers(ids: Set<UUID>) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in
            let obvious = TransferCandidateDetector.obviousMatches(
                in: try Self.syncTransferCandidatesInTransaction(db),
                accounts: try Row.fetchAll(db, sql: "SELECT * FROM accounts").map(Self.account),
                transactions: try Row.fetchAll(db, sql: "SELECT * FROM transactions").map(Self.transaction)
            )
            guard ids.isSubset(of: Set(obvious.map(\.id))) else {
                throw CSVError.invalid("These matches have changed. Check the list and try again.")
            }
            for id in ids { try Self.resolveTransferCandidate(db, id: id, decision: .approved) }
        }
    }

    private static func resolveTransferCandidate(_ db: Database, id: UUID, decision: TransferCandidateStatus) throws {
        let existing = try Self.readTransferCandidates(db).first { $0.id == id }
        guard var candidate = existing else {
            throw CSVError.invalid("This transfer candidate is no longer available.")
        }
        let now = Date()

        func currentFlag(_ txID: UUID?) throws -> Bool? {
            guard let txID else { return nil }
            return try Bool.fetchOne(db, sql: "SELECT isTransfer FROM transactions WHERE id = ?", arguments: [txID.uuidString])
        }

        func setFlag(_ txID: UUID?, to value: Bool) throws {
            guard let txID else { return }
            try db.execute(sql: "UPDATE transactions SET isTransfer = ? WHERE id = ?", arguments: [value, txID.uuidString])
        }

        switch decision {
        case .approved:
            let legs = Set(candidate.legIDs)
            if try Self.readTransferCandidates(db).contains(where: {
                $0.id != id && $0.status == .approved && !legs.isDisjoint(with: $0.legIDs)
            }) {
                throw CSVError.invalid("One of these transactions already belongs to an approved transfer. Undo that approval first.")
            }
            if candidate.status != .approved {
                candidate.previousOutflowIsTransfer = try currentFlag(candidate.outflowID)
                candidate.previousSecondaryOutflowIsTransfer = try currentFlag(candidate.secondaryOutflowID)
                candidate.previousInflowIsTransfer = try currentFlag(candidate.inflowID)
            }
            try setFlag(candidate.outflowID, to: true)
            try setFlag(candidate.secondaryOutflowID, to: true)
            try setFlag(candidate.inflowID, to: true)
            candidate.status = .approved
            candidate.decidedAt = now

        case .rejected, .pendingReview:
            if candidate.status == .approved {
                if let prev = candidate.previousOutflowIsTransfer {
                    try setFlag(candidate.outflowID, to: prev)
                }
                if let prevSec = candidate.previousSecondaryOutflowIsTransfer {
                    try setFlag(candidate.secondaryOutflowID, to: prevSec)
                }
                if let prevIn = candidate.previousInflowIsTransfer {
                    try setFlag(candidate.inflowID, to: prevIn)
                }
            }
            candidate.status = decision
            candidate.decidedAt = decision == .pendingReview ? nil : now
        }

        try db.execute(sql: """
            UPDATE transfer_candidates
            SET status = ?,
                prev_outflow_is_transfer = ?,
                prev_secondary_outflow_is_transfer = ?,
                prev_inflow_is_transfer = ?,
                decided_at = ?
            WHERE id = ?
            """, arguments: [
                candidate.status.rawValue,
                candidate.previousOutflowIsTransfer.map { $0 ? 1 : 0 },
                candidate.previousSecondaryOutflowIsTransfer.map { $0 ? 1 : 0 },
                candidate.previousInflowIsTransfer.map { $0 ? 1 : 0 },
                candidate.decidedAt?.timeIntervalSince1970,
                id.uuidString
            ])
    }

    static func readTransferCandidates(_ db: Database) throws -> [TransferCandidate] {
        try Row.fetchAll(db, sql: "SELECT * FROM transfer_candidates ORDER BY created_at DESC").map { row in
            guard let id = UUID(uuidString: row["id"]),
                  let kind = TransferCandidateKind(rawValue: row["kind"]),
                  let amount = Decimal(string: row["amount"]),
                  let status = TransferCandidateStatus(rawValue: row["status"]) else {
                throw DatabaseError.unsupportedSchema
            }
            let outStr: String? = row["outflow_id"]
            let secOutStr: String? = row["secondary_outflow_id"]
            let inStr: String? = row["inflow_id"]
            let feeStr: String? = row["fee_difference"]
            let reasonStr: String? = row["uncertainty_reason"]
            let prevOut: Int? = row["prev_outflow_is_transfer"]
            let prevSec: Int? = row["prev_secondary_outflow_is_transfer"]
            let prevIn: Int? = row["prev_inflow_is_transfer"]
            let decided: Double? = row["decided_at"]
            return TransferCandidate(
                id: id,
                kind: kind,
                outflowID: outStr.flatMap(UUID.init(uuidString:)),
                secondaryOutflowID: secOutStr.flatMap(UUID.init(uuidString:)),
                inflowID: inStr.flatMap(UUID.init(uuidString:)),
                amount: amount,
                feeDifference: feeStr.flatMap { Decimal(string: $0) },
                crossesMonth: (row["crosses_month"] as Int) != 0,
                requiresReview: (row["requires_review"] as Int) != 0,
                uncertaintyReason: Self.decodeUncertainty(reasonStr),
                evidence: row["evidence"],
                status: status,
                previousOutflowIsTransfer: prevOut.map { $0 != 0 },
                previousSecondaryOutflowIsTransfer: prevSec.map { $0 != 0 },
                previousInflowIsTransfer: prevIn.map { $0 != 0 },
                decidedAt: decided.map { Date(timeIntervalSince1970: $0) },
                createdAt: Date(timeIntervalSince1970: row["created_at"])
            )
        }
    }

    private static func encodeUncertainty(_ reason: TransferUncertaintyReason?) -> String? {
        guard let reason else { return nil }
        switch reason {
        case .competingMatches: return "competingMatches"
        case .missingCounterpart: return "missingCounterpart"
        case .feeDifference(let fee): return "feeDifference:\(fee.description)"
        case .splitPayment: return "splitPayment"
        case .crossMonthSettlement: return "crossMonthSettlement"
        }
    }

    private static func decodeUncertainty(_ raw: String?) -> TransferUncertaintyReason? {
        guard let raw else { return nil }
        if raw == "competingMatches" { return .competingMatches }
        if raw == "missingCounterpart" { return .missingCounterpart }
        if raw == "splitPayment" { return .splitPayment }
        if raw == "crossMonthSettlement" { return .crossMonthSettlement }
        if raw.hasPrefix("feeDifference:"), let dec = Decimal(string: String(raw.dropFirst("feeDifference:".count))) {
            return .feeDifference(dec)
        }
        return nil
    }
}

struct BatchFolderCommitResult: Equatable, Sendable {
    var committedFiles: Int
    var newTransactions: Int
    var replacedTransactions: Int
    var skippedTransactions: Int
    var duplicateTransactions: Int
    var positionsImported: Int
    var investmentTradesAdded: Int
    var batchIDs: [UUID]
    var transferCandidatesCount: Int
}

extension DatabaseManager {
    func fetchBrokerageLinks() async throws -> [UUID: String] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            var links: [UUID: String] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT accountID, brokerageNumber FROM brokerage_account_links")
            for row in rows {
                if let accStr: String = row["accountID"],
                   let id = UUID(uuidString: accStr),
                   let number: String = row["brokerageNumber"] {
                    links[id] = number
                }
            }
            return links
        }
    }

    @discardableResult
    func commitBatchFolderImport(
        _ plan: BatchFolderImportPlan,
        today: Date = PendingTransaction.ledgerDay(.now),
        importedAt: Date = Date()
    ) async throws -> BatchFolderCommitResult {
        guard let writer else { throw DatabaseError.locked }
        let selected = plan.items.filter(\.included)
        for item in selected {
            if item.selectedAccount == nil {
                throw CSVError.invalid("Choose an account or uncheck “\(item.fileName)” before committing.")
            }
            if let error = item.errorMessage {
                throw CSVError.invalid("Fix or uncheck “\(item.fileName)”: \(error)")
            }
        }
        let commitItems = selected.filter(\.canCommit)
        guard !commitItems.isEmpty else {
            throw CSVError.invalid("No new transactions, positions, or investment trades are ready to commit.")
        }

        return try await writer.write { db in
            var committedFiles = 0
            var newTransactions = 0
            var replacedTransactions = 0
            var skippedTransactions = 0
            var duplicateTransactions = 0
            var positionsImported = 0
            var investmentTradesAdded = 0
            var batchIDs: [UUID] = []

            for item in commitItems where item.format == .brokeragePositions {
                guard var account = item.selectedAccount, let snapshot = item.positionsSnapshot else { continue }
                account.balance = snapshot.total
                let holdings = snapshot.positions.map {
                    Holding(
                        accountID: account.id,
                        symbol: $0.symbol,
                        name: $0.name,
                        quantity: $0.quantity,
                        costBasis: $0.costBasis,
                        marketPrice: $0.price,
                        currentValue: $0.value
                    )
                }
                try Self.importBrokeragePositionsInTransaction(
                    db,
                    account: account,
                    brokerageNumber: snapshot.number,
                    holdings: holdings,
                    importedAt: importedAt
                )
                positionsImported += holdings.count
                committedFiles += 1
            }

            for item in commitItems where item.format == .investmentHistory {
                guard let account = item.selectedAccount, let history = item.investmentHistory else { continue }
                let added = try Self.addInvestmentHistoryInTransaction(db, batch: history, accountID: account.id)
                investmentTradesAdded += added
                committedFiles += 1
            }

            for item in commitItems {
                guard [.bank, .postedActivity, .brokerageTransactions].contains(item.format),
                      let staged = item.stagedTransactions else { continue }
                let batch = try Self.commitStagedImportInTransaction(db, staged: staged, today: today)
                batchIDs.append(batch.id)
                newTransactions += staged.newCount
                replacedTransactions += staged.replacedCount
                skippedTransactions += staged.skippedCount
                duplicateTransactions += staged.duplicateCount
                committedFiles += 1
            }

            for observation in try plan.openingBalances(now: importedAt) {
                try Self.recordBalanceInTransaction(db, observation, now: importedAt)
            }

            let candidates = try Self.syncTransferCandidatesInTransaction(db)
            return BatchFolderCommitResult(
                committedFiles: committedFiles,
                newTransactions: newTransactions,
                replacedTransactions: replacedTransactions,
                skippedTransactions: skippedTransactions,
                duplicateTransactions: duplicateTransactions,
                positionsImported: positionsImported,
                investmentTradesAdded: investmentTradesAdded,
                batchIDs: batchIDs,
                transferCandidatesCount: candidates.count
            )
        }
    }
}

// MARK: - Phase 06: Shared Financial Snapshot Bridge

extension DatabaseManager {
    /// Applies a category the user chose, which also marks the rows reviewed. Passing nil
    /// clears the category. A group records what a new category name means.
    func setCategory(_ name: String?, group: CategoryGroup? = nil, transactionIDs: Set<UUID>) async throws {
        guard let writer else { throw DatabaseError.locked }
        let label = name.map(TransactionClassifier.canonicalLabel)
        guard label?.isEmpty != true else { throw CSVError.invalid("Enter a category name.") }
        try await writer.write { db in
            try Self.applyManualCategory(db, label: label, group: group, ids: transactionIDs)
        }
    }

    func fetchCategories() async throws -> [LedgerCategoryRecord] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, parent_group, monthly_budget FROM categories ORDER BY id ASC")
                .map { row in
                    let budgetRaw: String? = row["monthly_budget"]
                    return LedgerCategoryRecord(
                        id: row["id"],
                        name: row["name"],
                        parentGroup: row["parent_group"],
                        monthlyBudget: budgetRaw.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
                    )
                }
        }
    }

    /// Pairs a snapshot with its revision, reading again if a write lands in between.
    func readLedgerSnapshot() async throws -> LedgerSnapshotRead {
        for _ in 0..<3 {
            let revision = try await fetchLedgerRevision()
            let snapshot = try await fetchFinancialSnapshot()
            if try await fetchLedgerRevision() == revision {
                return LedgerSnapshotRead(snapshot: snapshot, revision: revision)
            }
            try Task.checkCancellation()
        }
        throw LedgerReadError.unavailable
    }

    func fetchFinancialSnapshot() async throws -> FinancialLedgerSnapshot {
        let accounts = try fetchAccounts()
        let transactions = try fetchTransactions()
        let pending = try fetchPending()
        let holdings = try fetchHoldings()
        let observations = try await fetchBalanceObservations()
        let candidates = try await fetchTransferCandidates()
        let categories = try await fetchCategories()
        let portfolio = try portfolioData(symbols: Set(holdings.compactMap(\.ticker)))
        let goals = try await readGoals()
        return FinancialLedgerSnapshot(
            accounts: accounts,
            transactions: transactions,
            pendingTransactions: pending,
            balanceObservations: observations,
            transferCandidates: candidates,
            holdings: holdings,
            portfolio: portfolio,
            categories: categories,
            goals: goals.approved,
            goalsRevision: goals.revision
        )
    }
}
