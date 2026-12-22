import Foundation
import GRDB

struct ReportSummary: Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var asOf: String
    var createdAt: Date
    var ledgerRevision: Int64
}

protocol ReportStore: Sendable {
    func fetchLedgerRevision() async throws -> Int64
    func fetchReports() async throws -> [ReportSummary]
    func fetchReport(_ id: UUID) async throws -> FinancialReport?
    func saveReport(_ report: FinancialReport) async throws
    func deleteReport(_ id: UUID) async throws
}

/// Saved reports live in the encrypted database, beside the ledger they came from.
extension DatabaseManager: ReportStore {
    func fetchReports() async throws -> [ReportSummary] {
        guard let writer else { throw DatabaseError.locked }
        return try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, title, as_of, created_at, ledger_revision FROM reports ORDER BY created_at DESC, rowid DESC").compactMap { row in
                UUID(uuidString: row["id"]).map {
                    ReportSummary(id: $0, title: row["title"], asOf: row["as_of"], createdAt: Date(timeIntervalSince1970: row["created_at"]), ledgerRevision: row["ledger_revision"])
                }
            }
        }
    }

    func fetchReport(_ id: UUID) async throws -> FinancialReport? {
        guard let writer else { throw DatabaseError.locked }
        let saved: (title: String, data: Data)? = try await writer.read { db in
            try Row.fetchOne(db, sql: "SELECT title, report_json FROM reports WHERE id = ?", arguments: [id.uuidString]).map { ($0["title"], $0["report_json"]) }
        }
        guard let saved else { return nil }
        guard var report = try? JSONDecoder().decode(FinancialReport.self, from: saved.data) else { throw ReportError.unreadable }
        report.title = saved.title
        return try report.validated()
    }

    func saveReport(_ report: FinancialReport) async throws {
        guard let writer else { throw DatabaseError.locked }
        let data = try JSONEncoder().encode(report.validated())
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO reports (id, title, as_of, created_at, ledger_revision, report_json) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, report_json = excluded.report_json
                """, arguments: [report.id.uuidString, report.title, report.asOf, report.createdAt.timeIntervalSince1970, report.ledgerRevision, data])
        }
    }

    func deleteReport(_ id: UUID) async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in try db.execute(sql: "DELETE FROM reports WHERE id = ?", arguments: [id.uuidString]) }
    }
}
