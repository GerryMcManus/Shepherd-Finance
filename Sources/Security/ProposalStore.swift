import Foundation
import GRDB

// MARK: - Phase 09: Approved memory and change proposals

extension DatabaseManager {
    static func createProposalTables(_ db: Database) throws {
        // Neither table references a chat or a transaction by key, because history outlives both.
        try db.execute(sql: """
            CREATE TABLE change_proposals (
                id TEXT PRIMARY KEY NOT NULL,
                thread_id TEXT,
                status TEXT NOT NULL,
                payload_json BLOB NOT NULL,
                created_at REAL NOT NULL,
                decided_at REAL,
                undone_at REAL
            );
            CREATE INDEX change_proposals_created ON change_proposals(created_at DESC);
            CREATE INDEX change_proposals_thread ON change_proposals(thread_id);

            CREATE TABLE memories (
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL,
                status TEXT NOT NULL,
                text TEXT NOT NULL,
                merchant TEXT NOT NULL,
                category TEXT NOT NULL,
                thread_id TEXT,
                source TEXT NOT NULL,
                created_at REAL NOT NULL,
                decided_at REAL,
                edited_at REAL,
                expires_at REAL
            );
            CREATE INDEX memories_status ON memories(status, created_at DESC);
            CREATE TABLE memory_state (id INTEGER PRIMARY KEY CHECK(id = 1), revision INTEGER NOT NULL);
            INSERT INTO memory_state (id, revision) VALUES (1, 1);

            CREATE TRIGGER memory_revision_insert AFTER INSERT ON memories WHEN NEW.status = 'approved'
            BEGIN UPDATE memory_state SET revision = revision + 1 WHERE id = 1; END;
            CREATE TRIGGER memory_revision_update AFTER UPDATE ON memories WHEN NEW.status = 'approved' OR OLD.status = 'approved'
            BEGIN UPDATE memory_state SET revision = revision + 1 WHERE id = 1; END;
            CREATE TRIGGER memory_revision_delete AFTER DELETE ON memories WHEN OLD.status = 'approved'
            BEGIN UPDATE memory_state SET revision = revision + 1 WHERE id = 1; END;

            ALTER TABLE analyst_turns ADD COLUMN proposal_id TEXT;
            ALTER TABLE analyst_turns ADD COLUMN memory_id TEXT;
            ALTER TABLE analyst_turns ADD COLUMN memory_revision INTEGER;
            """)
    }

    // MARK: Writing a decided change

    private static func currentRow(_ db: Database, _ id: UUID) throws -> Transaction? {
        try Row.fetchOne(db, sql: "SELECT * FROM transactions WHERE id = ?", arguments: [id.uuidString]).map(transaction)
    }

    private static func write(_ db: Database, _ state: LedgerRowState, to id: UUID) throws {
        try db.execute(sql: "UPDATE transactions SET category = ?, needsReview = ?, isTransfer = ? WHERE id = ?",
                       arguments: [state.category, state.needsReview, state.isTransfer, id.uuidString])
    }

    private static func revision(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT revision FROM analyst_ledger_state WHERE id = 1") ?? 1
    }

    /// Applies every row or none. The caller holds the write transaction.
    private static func apply(_ db: Database, _ proposal: inout ChangeProposal, group: CategoryGroup?, now: Date) throws {
        guard proposal.revision == (try revision(db)) else { throw ChangeError.stale }
        for row in proposal.rows {
            guard let current = try currentRow(db, row.id), row.matches(current, state: row.before) else { throw ChangeError.stale }
        }
        if case .category(let name?) = proposal.change {
            if proposal.needsGroup, group == nil { throw ChangeError.needsGroup }
            if let group {
                proposal.previousGroup = try String.fetchOne(db, sql: "SELECT parent_group FROM categories WHERE name = ?", arguments: [name])
                proposal.definedCategory = proposal.previousGroup == nil
                proposal.appliedGroup = group
                try db.execute(sql: """
                    INSERT INTO categories (name, parent_group) VALUES (?, ?)
                    ON CONFLICT(name) DO UPDATE SET parent_group = excluded.parent_group
                    """, arguments: [name, group.rawValue])
            }
        }
        for row in proposal.rows { try write(db, row.before.applying(proposal.change), to: row.id) }
        proposal.status = .applied
        proposal.decidedAt = now
        try save(db, proposal)
    }

    private static func save(_ db: Database, _ proposal: ChangeProposal) throws {
        try db.execute(sql: """
            INSERT INTO change_proposals (id, thread_id, status, payload_json, created_at, decided_at, undone_at) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, payload_json = excluded.payload_json,
                decided_at = excluded.decided_at, undone_at = excluded.undone_at
            """, arguments: [proposal.id.uuidString, proposal.threadID?.uuidString, proposal.status.rawValue, try JSONEncoder().encode(proposal),
                             proposal.createdAt.timeIntervalSince1970, proposal.decidedAt?.timeIntervalSince1970, proposal.undoneAt?.timeIntervalSince1970])
    }

    private static func proposal(_ row: Row) throws -> ChangeProposal {
        guard let status = ChangeProposal.Status(rawValue: row["status"]) else { throw DatabaseError.unsupportedSchema }
        var value = try JSONDecoder().decode(ChangeProposal.self, from: row["payload_json"] as Data)
        value.status = status
        value.threadID = (row["thread_id"] as String?).flatMap(UUID.init(uuidString:))
        return value
    }

    private static func proposal(_ db: Database, _ id: UUID) throws -> ChangeProposal? {
        try Row.fetchOne(db, sql: "SELECT * FROM change_proposals WHERE id = ?", arguments: [id.uuidString]).map(proposal)
    }

    /// Records and applies a change made directly in the category window, so it can be undone too.
    static func applyManualCategory(_ db: Database, label: String?, group: CategoryGroup?, ids: Set<UUID>, now: Date = Date()) throws {
        let names = Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, name FROM accounts").map { ($0["id"] as String, $0["name"] as String) })
        let rows = try ids.map { id in
            guard let row = try currentRow(db, id) else {
                throw CSVError.invalid("A selected transaction is no longer in the ledger. Refresh and try again.")
            }
            return ProposedRow(row, account: names[row.accountID.uuidString] ?? "Unknown account")
        }
        guard !rows.isEmpty else { return }
        var change = ChangeProposal(change: .category(label), rows: rows.sorted { $0.day > $1.day }, revision: try revision(db), source: .manual, createdAt: now)
        try apply(db, &change, group: group, now: now)
    }

    // MARK: Memories

    private static func memory(_ row: Row) throws -> ApprovedMemory {
        guard let id = UUID(uuidString: row["id"]), let kind = ApprovedMemory.Kind(rawValue: row["kind"]),
              let status = ApprovedMemory.Status(rawValue: row["status"]) else { throw DatabaseError.unsupportedSchema }
        func date(_ name: String) -> Date? { (row[name] as Double?).map(Date.init(timeIntervalSince1970:)) }
        return ApprovedMemory(
            id: id, kind: kind, text: row["text"], merchant: row["merchant"], category: row["category"], status: status,
            threadID: (row["thread_id"] as String?).flatMap(UUID.init(uuidString:)), source: row["source"],
            createdAt: date("created_at") ?? .distantPast, decidedAt: date("decided_at"), editedAt: date("edited_at"), expiresAt: date("expires_at"))
    }

    private static func save(_ db: Database, _ memory: ApprovedMemory) throws {
        try db.execute(sql: """
            INSERT INTO memories (id, kind, status, text, merchant, category, thread_id, source, created_at, decided_at, edited_at, expires_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, status = excluded.status, text = excluded.text, merchant = excluded.merchant,
                category = excluded.category, decided_at = excluded.decided_at, edited_at = excluded.edited_at, expires_at = excluded.expires_at
            """, arguments: [memory.id.uuidString, memory.kind.rawValue, memory.status.rawValue, memory.text, memory.merchant, memory.category,
                             memory.threadID?.uuidString, memory.source, memory.createdAt.timeIntervalSince1970, memory.decidedAt?.timeIntervalSince1970,
                             memory.editedAt?.timeIntervalSince1970, memory.expiresAt?.timeIntervalSince1970])
    }

    private static func allMemories(_ db: Database) throws -> [ApprovedMemory] {
        try Row.fetchAll(db, sql: "SELECT * FROM memories ORDER BY created_at DESC, rowid DESC").map(memory)
    }

    private static func expireMemories(_ db: Database, now: Date) throws {
        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memories WHERE status = 'approved' AND expires_at <= ?", arguments: [now.timeIntervalSince1970]) ?? 0 > 0 else { return }
        try db.execute(sql: "UPDATE memories SET status = 'expired' WHERE status = 'approved' AND expires_at <= ?", arguments: [now.timeIntervalSince1970])
    }

    private static func approve(_ db: Database, _ memory: ApprovedMemory, conflict: MemoryConflictChoice, now: Date) throws {
        var next = try memory.validated(now: now)
        let stored = try allMemories(db)
        if let old = stored.first(where: { $0.id == memory.id }), old.decidedAt != nil, old.summary != next.summary || old.expiresAt != next.expiresAt { next.editedAt = now }
        let others = next.conflicts(in: stored)
        // Two rules for one merchant can't both apply, so that choice is always ask or replace.
        if !others.isEmpty, conflict == .ask || (conflict == .keepBoth && next.kind == .merchantCategory) { throw MemoryError.conflict(others) }
        if conflict == .replace {
            for other in others { try db.execute(sql: "UPDATE memories SET status = 'removed' WHERE id = ?", arguments: [other.id.uuidString]) }
        }
        next.status = .approved
        next.decidedAt = now
        try save(db, next)
    }

    /// Unapproved suggestions go with their chat. Approved memories and past changes stay, without the link.
    static func detachChanges(_ db: Database, threadID: UUID) throws {
        let id = [threadID.uuidString]
        try db.execute(sql: "DELETE FROM change_proposals WHERE thread_id = ? AND status IN ('pending', 'declined')", arguments: StatementArguments(id))
        try db.execute(sql: "DELETE FROM memories WHERE thread_id = ? AND status = 'suggested'", arguments: StatementArguments(id))
        try db.execute(sql: "UPDATE change_proposals SET thread_id = NULL WHERE thread_id = ?", arguments: StatementArguments(id))
        try db.execute(sql: "UPDATE memories SET thread_id = NULL, source = 'Deleted chat' WHERE thread_id = ?", arguments: StatementArguments(id))
        try db.execute(sql: "DELETE FROM goals WHERE thread_id = ? AND (status <> 'approved' OR replaces IS NOT NULL)", arguments: StatementArguments(id))
        try db.execute(sql: "UPDATE goals SET thread_id = NULL, source = 'Deleted chat' WHERE thread_id = ?", arguments: StatementArguments(id))
    }
}

extension DatabaseManager: ChangeStore {
    private func openWriter() throws -> DatabasePool {
        guard let writer else { throw DatabaseError.locked }
        return writer
    }

    func saveProposal(_ proposal: ChangeProposal) async throws {
        var pending = proposal
        // Saving a preview can never record a decision.
        pending.status = .pending; pending.decidedAt = nil; pending.undoneAt = nil
        try await openWriter().write { [pending] db in
            guard try Self.proposal(db, pending.id) == nil else { throw ChangeError.alreadyDecided }
            try Self.save(db, pending)
        }
    }

    func replaceProposal(_ id: UUID, with proposal: ChangeProposal) async throws {
        var next = proposal
        next.id = id; next.status = .pending; next.decidedAt = nil; next.undoneAt = nil
        try await openWriter().write { [next] db in
            guard try Self.proposal(db, id)?.status == .pending else { throw ChangeError.alreadyDecided }
            try Self.save(db, next)
        }
    }

    /// Nil returns the history of decided changes, newest first.
    func fetchProposals(ids: Set<UUID>?) async throws -> [ChangeProposal] {
        try await openWriter().read { db in
            if let ids { return try ids.compactMap { try Self.proposal(db, $0) } }
            return try Row.fetchAll(db, sql: "SELECT * FROM change_proposals WHERE status IN ('applied', 'undone') ORDER BY decided_at DESC, rowid DESC LIMIT 200").map(Self.proposal)
        }
    }

    /// Applies exactly what was shown. Call this only from the user's Apply action.
    func applyProposal(_ shown: ChangeProposal, group: CategoryGroup?, remember: Bool) async throws -> ChangeProposal {
        try await openWriter().write { db in
            // A preview that was never saved can't be applied.
            guard var proposal = try Self.proposal(db, shown.id) else { throw ChangeError.stale }
            guard proposal.status == .pending else { throw ChangeError.alreadyDecided }
            guard proposal.isSameChange(as: shown) else { throw ChangeError.stale }
            let now = Date()
            try Self.apply(db, &proposal, group: proposal.needsGroup ? group : nil, now: now)
            if remember, case .category(let category?) = proposal.change, let merchant = proposal.selection?.merchant {
                try Self.approve(db, ApprovedMemory(kind: .merchantCategory, merchant: merchant, category: category, threadID: proposal.threadID, source: "A change you applied", createdAt: now),
                                 conflict: .replace, now: now)
            }
            return proposal
        }
    }

    /// Files everything ticked in the review list, or nothing. Call this only from its Apply button.
    func applyReview(_ shown: [ChangeProposal]) async throws {
        try await openWriter().write { db in
            let current = try Self.revision(db), now = Date()
            guard shown.allSatisfy({ $0.revision == current && $0.status == .pending }) else { throw ChangeError.stale }
            for var change in shown {
                guard case .category(.some) = change.change, try Self.proposal(db, change.id) == nil else { throw ChangeError.alreadyDecided }
                // Earlier changes in this same write moved the revision on. Each row is still checked.
                change.revision = try Self.revision(db)
                try Self.apply(db, &change, group: nil, now: now)
            }
        }
    }

    func declineProposal(_ id: UUID) async throws {
        try await openWriter().write { db in
            guard var proposal = try Self.proposal(db, id), proposal.status == .pending else { throw ChangeError.alreadyDecided }
            proposal.status = .declined; proposal.decidedAt = Date()
            try Self.save(db, proposal)
        }
    }

    /// Restores every row that is still in the ledger, or nothing if any of them changed again.
    func undoProposal(_ id: UUID) async throws -> ChangeProposal {
        try await openWriter().write { db in
            guard var proposal = try Self.proposal(db, id), proposal.status == .applied else { throw ChangeError.alreadyDecided }
            let present = try proposal.rows.compactMap { row in try Self.currentRow(db, row.id).map { (row, $0) } }
            guard !present.isEmpty else { throw ChangeError.noLongerThere }
            guard present.allSatisfy({ $0.matches($1, state: $0.before.applying(proposal.change)) }) else { throw ChangeError.changedSince }
            if case .transfer = proposal.change {
                let matched = Set(try Self.readTransferCandidates(db).filter { $0.status == .approved }.flatMap(\.legIDs))
                guard matched.isDisjoint(with: present.map(\.0.id)) else { throw ChangeError.inApprovedTransfer }
            }
            for (row, _) in present { try Self.write(db, row.before, to: row.id) }
            // Take back the category's meaning too, unless it was given another one since.
            if let group = proposal.appliedGroup, case .category(let name?) = proposal.change {
                if proposal.definedCategory {
                    try db.execute(sql: "DELETE FROM categories WHERE name = ? AND parent_group = ? AND NOT EXISTS (SELECT 1 FROM transactions WHERE category = ?)", arguments: [name, group.rawValue, name])
                } else if let previous = proposal.previousGroup {
                    try db.execute(sql: "UPDATE categories SET parent_group = ? WHERE name = ? AND parent_group = ?", arguments: [previous, name, group.rawValue])
                }
            }
            proposal.status = .undone; proposal.undoneAt = Date()
            try Self.save(db, proposal)
            return proposal
        }
    }

    func discardPending(proposal: UUID?, memory: UUID?) async throws {
        try await openWriter().write { db in
            if let proposal { try db.execute(sql: "DELETE FROM change_proposals WHERE id = ? AND status = 'pending'", arguments: [proposal.uuidString]) }
            if let memory { try db.execute(sql: "DELETE FROM memories WHERE id = ? AND status = 'suggested'", arguments: [memory.uuidString]) }
        }
    }

    func fetchMemories() async throws -> [ApprovedMemory] {
        try await openWriter().write { db in
            try Self.expireMemories(db, now: Date())
            return try Self.allMemories(db)
        }
    }

    func saveSuggestedMemory(_ memory: ApprovedMemory) async throws {
        var next = try memory.validated()
        next.status = .suggested; next.decidedAt = nil
        try await openWriter().write { [next] db in
            guard try !Self.allMemories(db).contains(where: { $0.id == next.id }) else { throw MemoryError.gone }
            try Self.save(db, next)
        }
    }

    /// Saves, edits or restores a memory. Call this only from the user's own action.
    func approveMemory(_ memory: ApprovedMemory, conflict: MemoryConflictChoice = .ask) async throws {
        try await openWriter().write { db in
            // A suggestion whose chat was deleted must not come back.
            if memory.threadID != nil, try !Self.allMemories(db).contains(where: { $0.id == memory.id }) { throw MemoryError.gone }
            try Self.approve(db, memory, conflict: conflict, now: Date())
        }
    }

    func removeMemory(_ id: UUID) async throws {
        try await openWriter().write { db in
            try db.execute(sql: "UPDATE memories SET status = 'removed' WHERE id = ?", arguments: [id.uuidString])
        }
    }

    func deleteMemory(_ id: UUID) async throws {
        try await openWriter().write { db in try db.execute(sql: "DELETE FROM memories WHERE id = ?", arguments: [id.uuidString]) }
    }

    func memoryContext() async throws -> MemoryContext {
        try await openWriter().write { db in
            try Self.expireMemories(db, now: Date())
            return MemoryContext(
                facts: try Self.allMemories(db).filter { $0.status == .approved && $0.kind == .fact }.map(\.text),
                revision: try Int64.fetchOne(db, sql: "SELECT revision FROM memory_state WHERE id = 1") ?? 1)
        }
    }
}
