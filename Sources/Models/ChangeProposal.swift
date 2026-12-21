import Foundation

/// The only ledger edits a proposal can describe. Amounts, dates and balances are not among them.
enum LedgerChange: Codable, Equatable, Sendable {
    /// Nil clears the category and marks the rows for review again.
    case category(String?)
    case transfer(Bool)
}

struct LedgerRowState: Codable, Equatable, Sendable {
    var category: String?
    var needsReview: Bool
    var isTransfer: Bool

    init(category: String?, needsReview: Bool, isTransfer: Bool) {
        self.category = category; self.needsReview = needsReview; self.isTransfer = isTransfer
    }
    init(_ row: Transaction) { self.init(category: row.category, needsReview: row.needsReview, isTransfer: row.isTransfer) }

    func applying(_ change: LedgerChange) -> LedgerRowState {
        var next = self
        switch change {
        case .category(let name): next.category = name; next.needsReview = name == nil
        case .transfer(let value): next.isTransfer = value
        }
        return next
    }
}

struct ProposedRow: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var day: Date
    var merchant: String
    var amount: Decimal
    var account: String
    var before: LedgerRowState

    init(_ row: Transaction, account: String) {
        id = row.id; day = row.postedAt; merchant = row.merchant; amount = row.amount
        self.account = account; before = LedgerRowState(row)
    }

    /// True while the ledger row is still the one that was previewed.
    func matches(_ row: Transaction, state: LedgerRowState) -> Bool {
        row.id == id && row.merchant == merchant && row.amount == amount
            && abs(row.postedAt.timeIntervalSince(day)) < 1 && LedgerRowState(row) == state
    }
}

/// Which rows a request covers, kept so the preview can be rebuilt after the ledger changes.
struct ChangeSelection: Codable, Equatable, Sendable {
    var merchant: String?
    var category: String?
    var uncategorizedOnly = false
    var moneyIn: Bool?
    var accountIDs: Set<UUID>?
    var start: LedgerDay?
    var end: LedgerDay?
    var period = "All dates"
}

/// A previewed change. Holding one grants nothing: only `applyProposal`, called from the
/// Apply button, writes, and only if the ledger still matches this preview.
struct ChangeProposal: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable { case pending, applied, declined, undone }
    enum Source: String, Codable, Sendable { case chat, memory, manual }

    var id = UUID()
    var change: LedgerChange
    var selection: ChangeSelection?
    var rows: [ProposedRow]
    /// Rows the request named that this change leaves alone, and why.
    var notes: [String] = []
    /// The effect in plain words, by how a new category counts. Known meanings use the empty key.
    var impacts: [String: [String]] = [:]
    /// The category has no meaning yet, so the user must say how it counts.
    var needsGroup = false
    var suggestedGroup: CategoryGroup = .discretionary
    var revision: Int64
    var source: Source
    var threadID: UUID?
    var memoryID: UUID?
    var status: Status = .pending
    var createdAt = Date()
    var decidedAt: Date?
    var undoneAt: Date?
    /// Recorded when applied, so undo can take back what this change said about the category.
    var appliedGroup: CategoryGroup?
    var definedCategory = false
    var previousGroup: String?

    /// The parts the user approves. An approval for one version never applies another.
    func isSameChange(as other: ChangeProposal) -> Bool {
        id == other.id && change == other.change && rows == other.rows && revision == other.revision
    }

    func impact(for group: CategoryGroup?) -> [String] { impacts[needsGroup ? group?.rawValue ?? "" : ""] ?? [] }

    private var count: String { "\(rows.count) transaction\(rows.count == 1 ? "" : "s")" }

    var title: String {
        switch change {
        case .category(let name?): "File \(count) under \(name)"
        case .category(nil): "Clear the category of \(count)"
        case .transfer(true): "Mark \(count) as transfers"
        case .transfer(false): "Stop counting \(count) as transfers"
        }
    }

    func describe(_ state: LedgerRowState) -> String {
        switch change {
        case .category: state.category ?? "No category"
        case .transfer: state.isTransfer ? "Transfer" : "Not a transfer"
        }
    }
}

enum ChangeError: LocalizedError, Equatable {
    case alreadyDecided, stale, needsGroup, changedSince, inApprovedTransfer, noLongerThere

    var errorDescription: String? {
        switch self {
        case .alreadyDecided: "This change was already decided. Nothing more was changed."
        case .stale: "Your ledger changed after this preview, so nothing was changed. Update the preview and check it again."
        case .needsGroup: "Choose how this category counts first."
        case .changedSince: "Some of these transactions were changed again later, so nothing was undone. Undo the newer change first, or edit them in Transactions."
        case .inApprovedTransfer: "Some of these transactions now belong to a match approved in Reconcile. Undo that match first."
        case .noLongerThere: "These transactions are no longer in your ledger, so there is nothing to undo."
        }
    }
}

extension CategoryGroup: Codable {}

/// Records previews and decisions. Nothing here reads model output.
protocol ChangeStore: Sendable {
    func saveProposal(_ proposal: ChangeProposal) async throws
    func replaceProposal(_ id: UUID, with proposal: ChangeProposal) async throws
    func fetchProposals(ids: Set<UUID>?) async throws -> [ChangeProposal]
    func applyProposal(_ shown: ChangeProposal, group: CategoryGroup?, remember: Bool) async throws -> ChangeProposal
    func declineProposal(_ id: UUID) async throws
    func undoProposal(_ id: UUID) async throws -> ChangeProposal
    func discardPending(proposal: UUID?, memory: UUID?) async throws

    func fetchMemories() async throws -> [ApprovedMemory]
    func saveSuggestedMemory(_ memory: ApprovedMemory) async throws
    func approveMemory(_ memory: ApprovedMemory, conflict: MemoryConflictChoice) async throws
    func removeMemory(_ id: UUID) async throws
    func deleteMemory(_ id: UUID) async throws
    func memoryContext() async throws -> MemoryContext
}
