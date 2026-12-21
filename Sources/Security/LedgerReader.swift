import Foundation
import SQLCipher
import GRDB

struct LedgerResult: Sendable, ExpressibleByArrayLiteral {
    typealias Row = [String: String?]
    var rows: [Row]
    var truncated = false

    init(arrayLiteral elements: Row...) { rows = elements }
}

/// What one custom query may read. Ordinary questions stay in one area of the ledger.
enum LedgerAccess: Sendable {
    case targeted, approvedReview
    /// One step of an investigation. It sees only the purchases that question is about.
    case investigation(LedgerWindow)
}

/// The days and accounts one investigation may read, enforced by the reader and not by the query.
struct LedgerWindow: Equatable, Sendable {
    var start: LedgerDay
    var end: LedgerDay
    var accountIDs: Set<UUID>?

    static let schema = """
        accounts(id, isActive, kind, name)
        categories(id, name)
        transactions(accountID, amount, category, id, isTransfer, merchant, needsReview, postedAt)
        """

    /// Hides the real tables behind narrowed ones. It contains only numbers and account IDs, never text from a query.
    fileprivate var prefix: String {
        let ids = accountIDs.map { $0.map { "'\($0.uuidString)'" }.sorted().joined(separator: ", ") }
        func only(_ column: String) -> String { ids.map { " AND \(column) IN (\($0))" } ?? "" }
        let from = Int(start.startOfDay(in: LedgerCalendar.gmt).timeIntervalSince1970)
        let to = Int(end.exclusiveNextDayStart(in: LedgerCalendar.gmt).timeIntervalSince1970)
        return """
            WITH transactions AS (SELECT id, accountID, postedAt, merchant, amount, category, needsReview, isTransfer FROM main.transactions
            WHERE postedAt >= \(from) AND postedAt < \(to)\(only("accountID"))),
            accounts AS (SELECT id, name, kind, isActive FROM main.accounts WHERE 1\(only("id"))),
            categories AS (SELECT id, name FROM main.categories)

            """
    }
}

enum LedgerReadError: LocalizedError {
    case invalid, forbidden, exhausted, unavailable, needsReview

    var errorDescription: String? {
        switch self {
        case .invalid: "Invalid financial query. Try rephrasing your question."
        case .forbidden: "This query exceeds the permitted financial data or operations."
        case .exhausted: "The query reached a processing limit. Try a smaller date range or a simpler question."
        case .needsReview: "This query combines your spending with your investments, which needs a full review."
        case .unavailable: "The ledger could not be read. Please try again."
        }
    }
}

// Only this reader uses the queue. Prepare and step directly under the same
// authorizer, bypassing GRDB's statement cache on this isolated connection.
struct LedgerReader: Sendable {
    private let queue: DatabaseQueue
    private static let columns: [String: Set<String>] = [
        "accounts": ["id", "name", "institution", "kind", "balance", "isActive"],
        "transactions": ["id", "accountID", "postedAt", "merchant", "amount", "category", "memo", "needsReview", "isTransfer"],
        "holdings": ["id", "accountID", "symbol", "name", "quantity", "costBasis", "marketPrice", "currentValue"],
        "categories": ["id", "name", "parent_group", "monthly_budget"]
    ]
    static var schema: String {
        columns.keys.sorted().map { "\($0)(\(columns[$0]!.sorted().joined(separator: ", ")))" }
            .joined(separator: "\n")
    }
    private static let functions: Set<String> = [
        "count", "sum", "avg", "min", "max", "round", "abs", "coalesce", "ifnull", "nullif",
        "date", "time", "datetime", "julianday", "unixepoch", "strftime", "current_date",
        "current_timestamp", "lower", "upper", "trim", "length", "substr", "substring", "like", "instr"
    ]

    init(path: String, key: Data) throws {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase { database in
            try database.usePassphrase(key)
            try database.execute(sql: "PRAGMA temp_store=MEMORY; PRAGMA query_only=ON")
        }
        queue = try DatabaseQueue(path: path, configuration: configuration)
    }

    /// Tables the authorizer saw while a statement was prepared, subqueries included.
    private final class TablesRead {
        var names: Set<String> = []
        func needsReview(_ access: LedgerAccess) -> Bool {
            switch access {
            case .approvedReview: false
            case .targeted: names.isSuperset(of: ["transactions", "holdings"])
            case .investigation: names.contains("holdings")
            }
        }
    }

    private static func restrict(_ db: OpaquePointer, recording tables: TablesRead) throws {
        guard sqlite3_db_readonly(db, "main") == 1 else { throw LedgerReadError.unavailable }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 262144)
        sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 16384)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 32)
        sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 64)
        sqlite3_limit(db, SQLITE_LIMIT_COMPOUND_SELECT, 8)
        sqlite3_limit(db, SQLITE_LIMIT_LIKE_PATTERN_LENGTH, 256)
        sqlite3_limit(db, SQLITE_LIMIT_VDBE_OP, 25000)
        guard sqlite3_set_authorizer(db, { context, action, first, second, database, _ in
            switch action {
            case SQLITE_SELECT: return SQLITE_OK
            case SQLITE_READ:
                guard let first, let second, let allowed = LedgerReader.columns[String(cString: first)],
                      database.map({ String(cString: $0) == "main" }) ?? true else { return SQLITE_DENY }
                Unmanaged<TablesRead>.fromOpaque(context!).takeUnretainedValue().names.insert(String(cString: first))
                // SQLite reports an empty column for table-only reads such as COUNT(*).
                return second.pointee == 0 || allowed.contains(String(cString: second)) ? SQLITE_OK : SQLITE_DENY
            case SQLITE_FUNCTION:
                guard let second, LedgerReader.functions.contains(String(cString: second).lowercased()) else { return SQLITE_DENY }
                return SQLITE_OK
            default: return SQLITE_DENY
            }
        }, Unmanaged.passUnretained(tables).toOpaque()) == SQLITE_OK else { throw LedgerReadError.unavailable }
    }

    struct Limits: Sendable {
        var rows = 500
        var bytes = 128 * 1024
        var steps = 5_000_000
        var time: Duration = .seconds(2)
    }

    private final class Budget {
        let deadline: ContinuousClock.Instant
        var remaining: Int
        init(_ limits: Limits) {
            deadline = .now + limits.time
            remaining = limits.steps
        }
        var expired: Bool { remaining <= 0 || .now >= deadline }
        func check() throws {
            try Task.checkCancellation()
            if expired { throw LedgerReadError.exhausted }
        }
    }

    func read(_ sql: String, limits: Limits = Limits(), access: LedgerAccess = .targeted) async throws -> LedgerResult {
        try Task.checkCancellation()
        var limits = limits
        var prefix = ""
        if case .investigation(let window) = access {
            // Naming the schema is the only way around the narrowed tables.
            guard sql.range(of: #"\bmain\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { throw LedgerReadError.forbidden }
            prefix = window.prefix
            limits.rows = min(limits.rows, 50)
            limits.bytes = min(limits.bytes, 16 * 1024)
        }
        let (bounds, scope) = (limits, prefix)
        do {
            // GRDB interrupts the active statement when the awaiting task is cancelled.
            let result = try await queue.unsafeRead { database in
                guard let db = database.sqliteConnection else { throw LedgerReadError.unavailable }
                let tables = TablesRead()
                try Self.restrict(db, recording: tables)
                defer {
                    sqlite3_set_authorizer(db, nil, nil)
                    withExtendedLifetime(tables) {}
                }
                return try Self.run(sql, prefix: scope, limits: bounds, db: db) {
                    if tables.needsReview(access) { throw LedgerReadError.needsReview }
                }
            }
            try Task.checkCancellation()
            return result
        } catch {
            try Task.checkCancellation()
            throw error as? LedgerReadError ?? .unavailable
        }
    }

    private static func run(_ sql: String, prefix: String, limits: Limits, db: OpaquePointer,
                            authorize: () throws -> Void) throws -> LedgerResult {
        let budget = Budget(limits)
        try budget.check()
        guard sql.utf8.count <= 16384, sql.uppercased().hasPrefix("SELECT "),
              !sql.utf8.contains(0), !sql.utf8.contains(59) else { throw LedgerReadError.forbidden }
        sqlite3_progress_handler(db, 1000, { pointer in
            let budget = Unmanaged<Budget>.fromOpaque(pointer!).takeUnretainedValue()
            budget.remaining -= 1000
            return Task.isCancelled || budget.expired ? 1 : 0
        }, Unmanaged.passUnretained(budget).toOpaque())
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            withExtendedLifetime(budget) {}
        }
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v3(db, prefix + sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &statement, nil)
        defer { sqlite3_finalize(statement) }
        try budget.check()
        guard status == SQLITE_OK, let statement else {
            switch status {
            case SQLITE_ERROR: throw LedgerReadError.invalid
            case SQLITE_AUTH: throw LedgerReadError.forbidden
            case SQLITE_TOOBIG, SQLITE_NOMEM: throw LedgerReadError.exhausted
            default: throw LedgerReadError.unavailable
            }
        }
        guard sqlite3_stmt_readonly(statement) != 0, sqlite3_bind_parameter_count(statement) == 0
        else { throw LedgerReadError.forbidden }

        // Checked after preparation and before the first row is read.
        try authorize()

        let indices = 0..<sqlite3_column_count(statement)
        let names = try indices.map { index in
            guard let name = sqlite3_column_name(statement, index) else { throw LedgerReadError.unavailable }
            return String(cString: name)
        }
        guard Set(names).count == names.count else { throw LedgerReadError.invalid }
        let headerBytes = names.reduce(0) { $0 + $1.utf8.count }
        let encoder = JSONEncoder()
        var remaining = limits.bytes - 2 // JSON array brackets
        var result: LedgerResult = []
        while true {
            let step = sqlite3_step(statement)
            try budget.check()
            if step == SQLITE_DONE { return result }
            if step == SQLITE_TOOBIG { throw LedgerReadError.exhausted }
            guard step == SQLITE_ROW else { throw LedgerReadError.unavailable }
            // Probe one extra row for completeness, without copying its values.
            var size = headerBytes
            guard result.rows.count < limits.rows, size <= remaining else { break }
            var row: LedgerResult.Row = [:]
            for (index, name) in zip(indices, names) {
                if sqlite3_column_type(statement, index) == SQLITE_NULL {
                    row.updateValue(nil, forKey: name)
                } else {
                    guard sqlite3_column_type(statement, index) != SQLITE_BLOB,
                          let text = sqlite3_column_text(statement, index) else { throw LedgerReadError.forbidden }
                    let count = Int(sqlite3_column_bytes(statement, index))
                    size += count
                    guard size <= remaining else { result.truncated = true; return result }
                    row[name] = String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF8.self)
                }
            }
            let bytes = try encoder.encode(row).count + (result.rows.isEmpty ? 0 : 1)
            guard bytes <= remaining else { break }
            remaining -= bytes
            result.rows.append(row)
        }
        result.truncated = true
        return result
    }
}
