import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published var isUnlocked = false
    @Published var accounts: [Account] = []
    @Published var transactions: [Transaction] = []
    @Published var holdings: [Holding] = []
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published var inboxFiles: [URL] = []
    let database = DatabaseManager.shared
    let inbox = InboxFolderWatcher()

    func prepare() async { do { try await database.prepare() } catch { errorMessage = error.localizedDescription } }
    func unlock() async {
        do {
            try await KeychainManager.shared.authenticate()
            try await database.open()
            accounts = try await database.fetchAccounts()
            transactions = try await database.fetchTransactions()
            holdings = try await database.fetchHoldings()
            isUnlocked = true
            do { try inbox.start { [weak self] in self?.refreshInbox() } } catch { errorMessage = "Unable to watch Inbox: \(error.localizedDescription)" }
        } catch { errorMessage = error.localizedDescription }
    }
    func refreshInbox() { do { inboxFiles = try inbox.files() } catch { errorMessage = "Unable to read Inbox: \(error.localizedDescription)" } }
    func refresh() async {
        do { accounts = try await database.fetchAccounts(); transactions = try await database.fetchTransactions(); holdings = try await database.fetchHoldings() } catch { errorMessage = error.localizedDescription }
    }
    func saveCreditUnionBalance(name: String, kind: AccountKind, balance: Decimal, existingID: UUID?) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CSVError.invalid("Enter an account name.") }
        var account: Account
        if let existingID {
            guard let found = accounts.first(where: { $0.id == existingID && ($0.kind == .checking || $0.kind == .savings || $0.institution == "Credit union") }) else { throw CSVError.invalid("The account is no longer available.") }
            account = found
        } else {
            guard !accounts.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else { throw CSVError.invalid("An account with that name already exists. Select it to update its balance.") }
            account = Account(name: trimmed, institution: "Credit union", kind: kind, balance: balance)
        }
        account.balance = balance
        try await database.save(accounts: [account]); await refresh(); notice = "Credit union balance saved. Update it when it changes; it is not synced automatically."
    }
    private func checkLegacyName(_ name: String, matched: Bool) throws {
        if !matched && accounts.contains(where: {
            !ImportFormat.categories.contains($0.institution) && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            throw CSVError.invalid("Choose the existing institution for this account or use a different account name.")
        }
    }
    func importCSV(url: URL, institution: String, format: String, accountName: String, kind: AccountKind) async {
        do {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CSVError.invalid("Enter an account name.") }
            let matches = accounts.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.institution == institution }
            guard matches.count <= 1 else { throw CSVError.invalid("More than one account has this name. Choose a unique name.") }
            try checkLegacyName(name, matched: !matches.isEmpty)
            let account = matches.first ?? Account(name: name, institution: institution, kind: kind, balance: 0)
            let parser: any TransactionParser
            switch format { case "Bank": parser = BankCSVParser(); case "Credit union": parser = CreditUnionParser(); case "Brokerage": parser = BrokerageCSVParser(); default: throw CSVError.invalid("Choose a CSV format.") }
            let parsed = try parser.parse(url, accountID: account.id)
            guard !parsed.isEmpty else { throw CSVError.invalid("The export contains no transactions.") }
            let added = try await database.importTransactions(account: account, transactions: parsed)
            await refresh(); notice = "Imported \(added) of \(parsed.count) transactions. Previously imported rows were skipped. The original file remains unchanged."
        } catch { errorMessage = error.localizedDescription }
    }
    func importPositions(_ snapshot: BrokeragePositionsSnapshot, institution: String, accountName: String, kind: AccountKind) async throws {
        let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CSVError.invalid("Enter an account name.") }
        let accountMatches = accounts.filter { $0.institution == institution && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard accountMatches.count <= 1 else { throw CSVError.invalid("Multiple accounts have that name; choose a unique account name.") }
        try checkLegacyName(name, matched: !accountMatches.isEmpty)
        var account = accountMatches.first ?? Account(name: name, institution: institution, kind: kind, balance: 0)
        guard account.kind == .brokerage || account.kind == .retirement else { throw CSVError.invalid("The selected account is not a brokerage or retirement account.") }
        account.balance = snapshot.total
        let positions = snapshot.positions.map { Holding(accountID: account.id, symbol: $0.symbol, name: $0.name, quantity: $0.quantity, costBasis: $0.costBasis, marketPrice: $0.price, currentValue: $0.value) }
        try await database.importBrokeragePositions(account: account, brokerageNumber: snapshot.number, holdings: positions)
        await refresh(); notice = "Imported \(positions.count) positions. Account value is the sum of the exported positions."
    }
}

enum ImportFormat {
    static let categories = ["Bank", "Credit union", "Brokerage"]
}
