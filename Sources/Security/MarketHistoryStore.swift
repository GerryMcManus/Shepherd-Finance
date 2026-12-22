import Foundation
import GRDB

/// Keeps the one stock history file the user imported. It is public data, so erasing the ledger leaves it.
protocol MarketHistoryStore: Sendable {
    func saveStockHistory(_ history: StockHistory) async throws
    func removeStockHistory() async throws
}

extension DatabaseManager: MarketHistoryStore {
    static func createMarketHistoryTable(_ db: Database) throws {
        try db.execute(sql: "CREATE TABLE market_history (id INTEGER PRIMARY KEY CHECK(id = 1), payload_json BLOB NOT NULL)")
    }

    static func stockHistory(_ db: Database) throws -> StockHistory? {
        try Data.fetchOne(db, sql: "SELECT payload_json FROM market_history WHERE id = 1").map { try JSONDecoder().decode(StockHistory.self, from: $0) }
    }

    func saveStockHistory(_ history: StockHistory) async throws {
        guard let writer else { throw DatabaseError.locked }
        let data = try JSONEncoder().encode(history)
        try await writer.write { db in
            try db.execute(sql: "INSERT INTO market_history (id, payload_json) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET payload_json = excluded.payload_json", arguments: [data])
        }
    }

    func removeStockHistory() async throws {
        guard let writer else { throw DatabaseError.locked }
        try await writer.write { db in try db.execute(sql: "DELETE FROM market_history") }
    }
}
