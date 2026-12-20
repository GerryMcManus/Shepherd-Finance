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
        return try writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM transactions ORDER BY postedAt DESC").map { r in
            Transaction(id: UUID(uuidString: r["id"])!, accountID: UUID(uuidString: r["accountID"])!, postedAt: Date(timeIntervalSince1970: r["postedAt"]), merchant: r["merchant"], amount: Decimal(string: r["amount"])!, category: r["category"], memo: r["memo"], sourceID: r["sourceID"], needsReview: r["needsReview"], isTransfer: r["isTransfer"])
        } }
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
    func importTransactions(account: Account, transactions: [Transaction]) throws -> Int {
        guard let writer else { throw DatabaseError.locked }
        return try writer.write { db in
            try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING", arguments: [account.id.uuidString, account.name, account.institution, account.kind.rawValue, "\(account.balance)", account.isActive])
            var added = 0
            for t in transactions {
                try db.execute(sql: "INSERT INTO transactions VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(sourceID) DO NOTHING", arguments: [t.id.uuidString, t.accountID.uuidString, t.postedAt.timeIntervalSince1970, t.merchant, "\(t.amount)", t.category, t.memo, t.sourceID, t.needsReview, t.isTransfer])
                added += db.changesCount
            }
            return added
        }
    }
    func save(holdings: [Holding]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in for h in holdings { try db.execute(sql: "INSERT INTO holdings (id, accountID, symbol, name, quantity, costBasis, marketPrice, currentValue) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET accountID=excluded.accountID, symbol=excluded.symbol, name=excluded.name, quantity=excluded.quantity, costBasis=excluded.costBasis, marketPrice=excluded.marketPrice, currentValue=excluded.currentValue", arguments: [h.id.uuidString, h.accountID.uuidString, h.symbol, h.name, h.quantity.map { "\($0)" } ?? "", h.costBasis.map { "\($0)" } ?? "", h.marketPrice.map { "\($0)" }, h.currentValue.map { "\($0)" }]) } }
    }
    func importBrokeragePositions(account: Account, brokerageNumber: String, holdings: [Holding]) throws {
        guard let writer else { throw DatabaseError.locked }
        try writer.write { db in
            let linked: String? = try String.fetchOne(db, sql: "SELECT brokerageNumber FROM brokerage_account_links WHERE accountID = ?", arguments: [account.id.uuidString])
            guard linked == nil || linked == brokerageNumber else { throw CSVError.invalid("This account is linked to a different brokerage account.") }
            let other: String? = try String.fetchOne(db, sql: "SELECT accountID FROM brokerage_account_links WHERE brokerageNumber = ?", arguments: [brokerageNumber])
            guard other == nil || other == account.id.uuidString else { throw CSVError.invalid("This brokerage account is already linked to another account.") }
            try db.execute(sql: "INSERT INTO accounts VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET balance=excluded.balance", arguments: [account.id.uuidString, account.name, account.institution, account.kind.rawValue, "\(account.balance)", account.isActive])
            try db.execute(sql: "INSERT INTO brokerage_account_links VALUES (?, ?) ON CONFLICT(accountID) DO NOTHING", arguments: [account.id.uuidString, brokerageNumber])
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
