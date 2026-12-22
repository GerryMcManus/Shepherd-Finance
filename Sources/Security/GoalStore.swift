import Foundation
import GRDB

/// Saves goals and decisions about them. Nothing here reads model output or touches a balance.
protocol GoalStore: Sendable {
    /// Goals the user approved, by name, with a number that moves whenever one changes.
    func readGoals() async throws -> (approved: [FinancialGoal], revision: Int64)
    func fetchGoals(ids: Set<UUID>) async throws -> [FinancialGoal]
    func saveSuggestedGoal(_ goal: FinancialGoal) async throws
    func saveGoal(_ goal: FinancialGoal, standing: GoalStanding?, today: LedgerDay) async throws -> FinancialGoal
    func declineGoal(_ id: UUID) async throws
    func deleteGoal(_ id: UUID) async throws
    func discardSuggestedGoal(_ id: UUID) async throws
}

extension DatabaseManager {
    static func createGoalTables(_ db: Database) throws {
        // A goal outlives the chat that suggested it, so the thread isn’t a foreign key.
        try db.execute(sql: """
            CREATE TABLE goals (
                id TEXT PRIMARY KEY NOT NULL,
                status TEXT NOT NULL,
                revision INTEGER NOT NULL,
                replaces TEXT,
                thread_id TEXT,
                source TEXT NOT NULL,
                payload_json BLOB NOT NULL,
                created_at REAL NOT NULL
            );
            CREATE INDEX goals_thread ON goals(thread_id);
            CREATE TABLE goal_state (id INTEGER PRIMARY KEY CHECK(id = 1), revision INTEGER NOT NULL);
            INSERT INTO goal_state (id, revision) VALUES (1, 1);

            CREATE TRIGGER goal_revision_insert AFTER INSERT ON goals WHEN NEW.status = 'approved' AND NEW.replaces IS NULL
            BEGIN UPDATE goal_state SET revision = revision + 1 WHERE id = 1; END;
            CREATE TRIGGER goal_revision_update AFTER UPDATE OF status, payload_json ON goals WHEN NEW.status = 'approved' AND NEW.replaces IS NULL
            BEGIN UPDATE goal_state SET revision = revision + 1 WHERE id = 1; END;
            CREATE TRIGGER goal_revision_delete AFTER DELETE ON goals WHEN OLD.status = 'approved' AND OLD.replaces IS NULL
            BEGIN UPDATE goal_state SET revision = revision + 1 WHERE id = 1; END;

            ALTER TABLE analyst_turns ADD COLUMN goal_id TEXT;
            """)
    }

    private static func goal(_ row: Row) throws -> FinancialGoal {
        guard let id = UUID(uuidString: row["id"]), let status = FinancialGoal.Status(rawValue: row["status"]) else { throw DatabaseError.unsupportedSchema }
        var value = try JSONDecoder().decode(FinancialGoal.self, from: row["payload_json"] as Data)
        guard value.id == id else { throw DatabaseError.unsupportedSchema }
        value.status = status
        value.revision = row["revision"]
        value.threadID = (row["thread_id"] as String?).flatMap(UUID.init(uuidString:))
        value.source = row["source"]
        return value
    }

    private static func goal(_ db: Database, _ id: UUID) throws -> FinancialGoal? {
        try Row.fetchOne(db, sql: "SELECT * FROM goals WHERE id = ?", arguments: [id.uuidString]).map(goal)
    }

    private static func save(_ db: Database, _ goal: FinancialGoal) throws {
        try db.execute(sql: """
            INSERT INTO goals (id, status, revision, replaces, thread_id, source, payload_json, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, revision = excluded.revision, payload_json = excluded.payload_json
            """, arguments: [goal.id.uuidString, goal.status.rawValue, goal.revision, goal.replaces?.uuidString, goal.threadID?.uuidString, goal.source,
                             try JSONEncoder().encode(goal), goal.createdAt.timeIntervalSince1970])
    }

    private static func approvedGoals(_ db: Database) throws -> [FinancialGoal] {
        try Row.fetchAll(db, sql: "SELECT * FROM goals WHERE status = 'approved' AND replaces IS NULL ORDER BY created_at, rowid").map(goal)
    }

    private func goalWriter() throws -> DatabasePool {
        guard let writer else { throw DatabaseError.locked }
        return writer
    }

    func goalsRevision() async throws -> Int64 {
        try await goalWriter().read { db in try Int64.fetchOne(db, sql: "SELECT revision FROM goal_state WHERE id = 1") ?? 1 }
    }
}

extension DatabaseManager: GoalStore {
    func readGoals() async throws -> (approved: [FinancialGoal], revision: Int64) {
        try await goalWriter().read { db in
            (try Self.approvedGoals(db), try Int64.fetchOne(db, sql: "SELECT revision FROM goal_state WHERE id = 1") ?? 1)
        }
    }

    func fetchGoals(ids: Set<UUID>) async throws -> [FinancialGoal] {
        try await goalWriter().read { db in try ids.compactMap { try Self.goal(db, $0) } }
    }

    /// Saving a suggestion never approves it.
    func saveSuggestedGoal(_ goal: FinancialGoal) async throws {
        var next = goal
        next.status = .suggested; next.decidedAt = nil; next.revision = 1; next.startedOn = nil; next.startedWith = nil
        try await goalWriter().write { [next] db in
            guard try Self.goal(db, next.id) == nil else { throw GoalError.alreadyDecided }
            try Self.save(db, next)
        }
    }

    /// Saves a new goal, an edit, or a suggestion the user accepted. Call this only from the user’s Save button.
    func saveGoal(_ goal: FinancialGoal, standing: GoalStanding?, today: LedgerDay) async throws -> FinancialGoal {
        let problems = goal.problems(today: today)
        guard problems.isEmpty else { throw GoalError.invalid(problems) }
        return try await goalWriter().write { db in
            let now = Date(), stored = try Self.goal(db, goal.id)
            var next = goal
            next.name = goal.name.trimmingCharacters(in: .whitespacesAndNewlines)
            next.replaces = nil; next.replacesRevision = nil
            next.status = .approved
            if let standing { next.currency = standing.currency }

            var current: FinancialGoal?
            if let stored, stored.status != .approved || stored.replaces != nil {
                // A suggestion. The saved copy says what it may replace, not the form.
                guard stored.status == .suggested else { throw GoalError.alreadyDecided }
                if let replaced = stored.replaces {
                    guard let found = try Self.goal(db, replaced), found.status == .approved else { throw GoalError.gone }
                    guard found.revision == stored.replacesRevision else { throw GoalError.stale }
                    current = found
                    var used = stored
                    used.status = .approved; used.decidedAt = now
                    try Self.save(db, used)
                }
            } else if let stored {
                guard stored.revision == goal.revision else { throw GoalError.stale }
                current = stored
            } else if goal.threadID != nil || goal.revision > 1 || goal.decidedAt != nil {
                // Its chat, or the goal itself, was deleted while this was open.
                throw GoalError.gone
            }

            if let current {
                next.id = current.id; next.threadID = current.threadID; next.source = current.source
                next.createdAt = current.createdAt; next.decidedAt = current.decidedAt
                next.revision = current.revision + 1; next.editedAt = now
                next.startedOn = current.startedOn; next.startedWith = current.startedWith
            } else {
                next.revision = 1; next.decidedAt = now
            }
            // Progress is measured from approval, and starts over if the money behind the goal is different money.
            if current == nil || current?.accountIDs != next.accountIDs {
                next.startedOn = standing.map { _ in today }; next.startedWith = standing?.amount
            }
            guard try !Self.approvedGoals(db).contains(where: { $0.id != next.id && $0.name.caseInsensitiveCompare(next.name) == .orderedSame }) else {
                throw GoalError.invalid(["Another goal is already called “\(next.name)”."])
            }
            try Self.save(db, next)
            return next
        }
    }

    func declineGoal(_ id: UUID) async throws {
        try await goalWriter().write { db in
            guard var goal = try Self.goal(db, id), goal.status == .suggested else { throw GoalError.alreadyDecided }
            goal.status = .declined; goal.decidedAt = Date()
            try Self.save(db, goal)
        }
    }

    func deleteGoal(_ id: UUID) async throws {
        try await goalWriter().write { db in
            try db.execute(sql: "DELETE FROM goals WHERE id = ? OR replaces = ?", arguments: [id.uuidString, id.uuidString])
        }
    }

    func discardSuggestedGoal(_ id: UUID) async throws {
        try await goalWriter().write { db in
            try db.execute(sql: "DELETE FROM goals WHERE id = ? AND status = 'suggested'", arguments: [id.uuidString])
        }
    }
}
