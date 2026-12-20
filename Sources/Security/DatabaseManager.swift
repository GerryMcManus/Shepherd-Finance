import Foundation
import GRDB

enum DatabaseError: LocalizedError {
    case unsupportedSchema, locked, mutationRejected, encryptionUnavailable
    var errorDescription: String? { switch self { case .unsupportedSchema: "The existing account links could not be upgraded safely."; case .locked: "Database is locked."; case .mutationRejected: "Only a single read-only SELECT is allowed."; case .encryptionUnavailable: "SQLCipher is unavailable." } }
}

actor DatabaseManager {
    static let shared = DatabaseManager()
    private var writer: DatabasePool?
    private var reader: DatabasePool?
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
        try migrator.migrate(db)
        var readonly = config; readonly.readonly = true
        let ro = try DatabasePool(path: path, configuration: readonly)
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
    private static func transaction(_ r: Row) -> Transaction {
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
            try db.execute(sql: "DELETE FROM holdings WHERE accountID = ?", arguments: [account.id.uuidString])
            for h in holdings { try db.execute(sql: "INSERT INTO holdings (id, accountID, symbol, name, quantity, costBasis, marketPrice, currentValue) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", arguments: [h.id.uuidString, h.accountID.uuidString, h.symbol, h.name, h.quantity.map { "\($0)" } ?? "", h.costBasis.map { "\($0)" } ?? "", h.marketPrice.map { "\($0)" }, h.currentValue.map { "\($0)" }]) }
        }
    }
    func executeReadOnly(sql: String) throws -> [[String: String]] {
        guard let reader else { throw DatabaseError.locked }
        let query = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.uppercased().hasPrefix("SELECT "), !query.contains(";") else { throw DatabaseError.mutationRejected }
        return try reader.read { db in try Row.fetchAll(db, sql: query).map { row in Dictionary(row.map { ($0.0, String(describing: $0.1)) }, uniquingKeysWith: { first, _ in first }) } }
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
    }

    func removeInvestmentTrade(_ trade: InvestmentTrade) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM investment_trades WHERE id = ? AND accountID = ?",
                           arguments: [trade.id.uuidString, trade.key.accountID.uuidString])
        }
    }
}
