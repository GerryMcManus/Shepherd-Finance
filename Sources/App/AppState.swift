import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published var isUnlocked = false
    @Published var syncingMail = false
    @Published var accounts: [Account] = []
    @Published var pending: [ReconciliationEngine.Review] = []
    @Published var transactions: [Transaction] = []
    @Published var holdings: [Holding] = []
    @Published var portfolio = PortfolioData()
    @Published var balanceObservations: [BalanceObservation] = []
    @Published var transferCandidates: [TransferCandidate] = []
    @Published var importBatches: [ImportBatchRecord] = []
    @Published var categories: [LedgerCategoryRecord] = []
    @Published var stagedImport: StagedTransactionImport?
    @Published var batchFolderImport: BatchFolderImportPlan?
    private var activeBatchFolderScope: URL?
    @Published var marketStatus: String?
    @Published private(set) var refreshingMarket = false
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
            pending = try await database.pendingReviews()
            holdings = try await database.fetchHoldings()
            balanceObservations = try await database.fetchBalanceObservations()
            transferCandidates = try await database.syncTransferCandidates()
            importBatches = try await database.fetchImportBatches()
            categories = try await database.fetchCategories()
            await loadPortfolio()
            isUnlocked = true
            do { try inbox.start { [weak self] in self?.refreshInbox() } } catch { errorMessage = "Unable to watch Inbox: \(error.localizedDescription)" }
        } catch { errorMessage = error.localizedDescription }
    }
    var spending: SpendingSummary {
        SpendingSummary(accounts: accounts, posted: transactions, pending: pending.map(\.item))
    }

    var financialSnapshot: FinancialLedgerSnapshot {
        FinancialLedgerSnapshot(
            accounts: accounts,
            transactions: transactions,
            pendingTransactions: pending.map(\.item),
            balanceObservations: balanceObservations,
            transferCandidates: transferCandidates,
            holdings: holdings,
            portfolio: portfolio,
            categories: categories
        )
    }

    /// Entry point for authenticated, parsed alerts. Never write alerts to the posted ledger.
    func ingestPending(_ items: [PendingTransaction]) async throws {
        guard isUnlocked else { throw DatabaseError.locked }
        try await database.addPending(items)
        pending = try await database.pendingReviews()
    }

    func refreshInbox() { do { inboxFiles = try inbox.files() } catch { errorMessage = "Unable to read Inbox: \(error.localizedDescription)" } }
    func refresh() async {
        do {
            accounts = try await database.fetchAccounts()
            transactions = try await database.fetchTransactions()
            pending = try await database.pendingReviews()
            holdings = try await database.fetchHoldings()
            balanceObservations = try await database.fetchBalanceObservations()
            transferCandidates = try await database.syncTransferCandidates()
            importBatches = try await database.fetchImportBatches()
            categories = try await database.fetchCategories()
        } catch { errorMessage = error.localizedDescription }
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
            account = Account(name: trimmed, institution: "Bank", kind: kind, balance: balance)
        }
        account.balance = balance
        try await database.save(accounts: [account])
        let observation = BalanceObservation(
            accountID: account.id,
            effectiveDate: Date(),
            cutoffBoundary: .endOfDay,
            rawAmount: balance,
            accountKind: account.kind,
            debtConvention: .signed,
            currency: "USD",
            sourceKind: .manual,
            provenance: "Manual balance entry"
        )
        try await database.saveBalanceObservation(observation)
        await refresh()
        notice = "Account balance saved. Update it when it changes; it is not synced automatically."
    }
    private func checkLegacyName(_ name: String, matched: Bool) throws {
        if !matched && accounts.contains(where: {
            !ImportFormat.categories.contains($0.institution) && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            throw CSVError.invalid("Choose the existing institution for this account or use a different account name.")
        }
    }
    func importCSV(url: URL, institution: String, format: String, accountName: String, kind: AccountKind, bank: BankCSVParser = BankCSVParser()) async {
        do {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CSVError.invalid("Enter an account name.") }
            let matches = accounts.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.institution == institution }
            guard matches.count <= 1 else { throw CSVError.invalid("More than one account has this name. Choose a unique name.") }
            try checkLegacyName(name, matched: !matches.isEmpty)
            let account = matches.first ?? Account(name: name, institution: institution, kind: kind, balance: 0)
            let parser: any TransactionParser
            switch format { case "Bank": parser = bank; case "Credit union": parser = CreditUnionParser(); case "Brokerage": parser = BrokerageCSVParser(); default: throw CSVError.invalid("Choose a CSV format.") }
            let parsed = try parser.parse(url, accountID: account.id)
            guard !parsed.isEmpty else { throw CSVError.invalid("The export contains no transactions.") }
            let outstanding = Set(pending.map(\.id))
            let added = try await database.importTransactions(account: account, transactions: parsed)
            await refresh()
            let matched = outstanding.subtracting(pending.map(\.id)).count
            let summary = matched > 0 ? " Matched \(matched) pending." : ""
            notice = "Imported \(added) of \(parsed.count) transactions.\(summary) Previously imported rows were skipped. The original file remains unchanged."
        } catch { errorMessage = error.localizedDescription }
    }

    func stageCSV(url: URL, institution: String, format: String, accountName: String, kind: AccountKind, bank: BankCSVParser = BankCSVParser()) async {
        do {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CSVError.invalid("Enter an account name.") }
            let matches = accounts.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.institution == institution }
            guard matches.count <= 1 else { throw CSVError.invalid("More than one account has this name. Choose a unique name.") }
            try checkLegacyName(name, matched: !matches.isEmpty)
            let isNew = matches.isEmpty
            let account = matches.first ?? Account(name: name, institution: institution, kind: kind, balance: 0)
            let parser: any TransactionParser
            switch format {
            case "Bank": parser = bank
            case "Credit union": parser = CreditUnionParser()
            case "Brokerage": parser = BrokerageCSVParser()
            default: throw CSVError.invalid("Choose a CSV format.")
            }
            let parsed = try parser.parse(url, accountID: account.id)
            guard !parsed.isEmpty else { throw CSVError.invalid("The export contains no transactions.") }
            let fingerprint = (try? ImportStagingEngine.fileFingerprint(for: url)) ?? ""
            let signDescription: String
            if format == "Bank" && bank.reverseSign {
                signDescription = "Reversed CSV sign: positive charges stored as outflows (-)."
            } else {
                signDescription = "Standard signed ledger: negative = outflow, positive = inflow."
            }
            stagedImport = try await database.stageTransactionImport(
                account: account,
                isNewAccount: isNew,
                parsed: parsed,
                sourceType: format,
                sourceName: url.lastPathComponent,
                fileFingerprint: fingerprint,
                signInterpretation: signDescription
            )
        } catch { errorMessage = error.localizedDescription }
    }

    func commitStagedImport(_ staged: StagedTransactionImport) async {
        do {
            let outstanding = Set(pending.map(\.id))
            let batch = try await database.commitStagedImport(staged)
            stagedImport = nil
            await refresh()
            let matched = outstanding.subtracting(pending.map(\.id)).count
            let summary = matched > 0 ? " Matched \(matched) pending." : ""
            notice = "Imported \(batch.newCount) new, replaced \(staged.replacedCount), skipped \(batch.skippedCount) (\(batch.duplicateCount) duplicates) from \(batch.sourceName).\(summary) Account balance remains unchanged."
        } catch { errorMessage = error.localizedDescription }
    }

    func scanFolderForImport(_ folderURL: URL) async {
        guard isUnlocked else {
            errorMessage = "Unlock Shepherd before scanning a folder."
            return
        }
        clearBatchFolderImport()
        if folderURL.startAccessingSecurityScopedResource() {
            activeBatchFolderScope = folderURL
        }
        do {
            let links = try await database.fetchBrokerageLinks()
            let plan = try BatchFolderScanner.scan(
                folderURL: folderURL,
                existingAccounts: accounts,
                existingTransactions: transactions,
                brokerageLinks: links
            )
            if plan.items.isEmpty {
                clearBatchFolderImport()
                notice = "No CSV or TSV files found in “\(folderURL.lastPathComponent)”."
                return
            }
            batchFolderImport = plan
        } catch {
            clearBatchFolderImport()
            errorMessage = error.localizedDescription
        }
    }

    func clearBatchFolderImport() {
        batchFolderImport = nil
        if let scope = activeBatchFolderScope {
            scope.stopAccessingSecurityScopedResource()
            activeBatchFolderScope = nil
        }
    }

    func commitBatchFolderImport(_ plan: BatchFolderImportPlan) async {
        do {
            let outstanding = Set(pending.map(\.id))
            let result = try await database.commitBatchFolderImport(plan)
            clearBatchFolderImport()
            await refresh()
            if result.positionsImported > 0 || result.investmentTradesAdded > 0 {
                await loadPortfolio()
            }
            let matched = outstanding.subtracting(pending.map(\.id)).count
            var parts: [String] = []
            if result.newTransactions > 0 || result.replacedTransactions > 0 {
                parts.append("\(result.newTransactions) new, \(result.replacedTransactions) replaced, \(result.skippedTransactions) skipped transactions")
            }
            if result.positionsImported > 0 {
                parts.append("\(result.positionsImported) positions")
            }
            if result.investmentTradesAdded > 0 {
                parts.append("\(result.investmentTradesAdded) investment trades")
            }
            if matched > 0 {
                parts.append("matched \(matched) pending")
            }
            let summary = parts.isEmpty ? "No changes applied" : parts.joined(separator: "; ")
            notice = "Imported \(result.committedFiles) file(s) from \(plan.folderURL.lastPathComponent): \(summary). Cash account balances remain unchanged."
        } catch { errorMessage = error.localizedDescription }
    }

    func rollbackImportBatch(_ batchID: UUID) async {
        do {
            try await database.rollbackImportBatch(id: batchID)
            await refresh()
            notice = "Import batch rolled back. Previously linked pending items were reopened."
        } catch { errorMessage = error.localizedDescription }
    }

    func recordBalanceObservation(
        account: Account,
        effectiveDate: Date,
        cutoffBoundary: CutoffBoundary,
        rawAmount: Decimal,
        debtConvention: DebtSignConvention,
        currency: String = "USD",
        provenance: String = "Manual statement observation"
    ) async throws {
        let observation = BalanceObservation(
            accountID: account.id,
            effectiveDate: effectiveDate,
            cutoffBoundary: cutoffBoundary,
            rawAmount: rawAmount,
            accountKind: account.kind,
            debtConvention: debtConvention,
            currency: currency,
            sourceKind: .manual,
            provenance: provenance
        )
        try await database.saveBalanceObservation(observation)
        await refresh()
    }

    @discardableResult
    func setCategory(_ name: String?, group: CategoryGroup?, transactionIDs: Set<UUID>) async -> Bool {
        do {
            try await database.setCategory(name, group: group, transactionIDs: transactionIDs)
            await refresh()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func resolveTransferCandidate(id: UUID, decision: TransferCandidateStatus) async {
        do {
            try await database.resolveTransferCandidate(id: id, decision: decision)
            await refresh()
        } catch { errorMessage = error.localizedDescription }
    }

    func resetLedgerData() async {
        do {
            try await database.resetLedgerData()
            accounts = []
            transactions = []
            pending = []
            holdings = []
            portfolio = PortfolioData()
            balanceObservations = []
            transferCandidates = []
            importBatches = []
            categories = []
            stagedImport = nil
            clearBatchFolderImport()
            marketStatus = nil
            notice = "All accounts, transactions, holdings, reconciliation records, and saved conversations have been cleared."
        } catch {
            errorMessage = error.localizedDescription
        }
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
        await refresh()
        await loadPortfolio()
        marketStatus = nil
        notice = "Imported \(positions.count) positions. Account value is the sum of the exported positions."
    }
    func addInvestmentHistory(_ batch: InvestmentHistoryImport, accountID: UUID) async throws -> Int {
        let added = try await database.addInvestmentHistory(batch, accountID: accountID)
        await loadPortfolio()
        return added
    }

    func removeInvestmentTrade(_ trade: InvestmentTrade) async throws {
        try await database.removeInvestmentTrade(trade)
        await loadPortfolio()
    }

    private func loadPortfolio() async {
        do {
            portfolio = try await database.portfolioData(symbols: Set(holdings.compactMap(\.ticker)))
        } catch { errorMessage = error.localizedDescription }
    }

    func refreshMarket(symbols: Set<String>, quotesOnly: Bool = false) async {
        guard !refreshingMarket else { return }
        refreshingMarket = true
        marketStatus = nil
        defer { refreshingMarket = false }
        do {
            let result = try await MarketDataClient().refresh(symbols: symbols, quotesOnly: quotesOnly)
            try Task.checkCancellation()
            try await database.saveMarketData(Array(result.securities.values))
            await loadPortfolio()
            var warnings: [String] = []
            if !result.failed.isEmpty {
                warnings.append("Unable to update " + result.failed.joined(separator: ", ") + ". Using saved values where available.")
            }
            let missing = result.securities.values.filter { $0.history.count < 2 }.map(\.symbol).sorted()
            if !quotesOnly && !missing.isEmpty { warnings.append("No new history for " + missing.joined(separator: ", ") + ".") }
            if !result.missingProfiles.isEmpty {
                warnings.append("No new classification data for " + result.missingProfiles.joined(separator: ", ") + ".")
            }
            marketStatus = warnings.isEmpty ? nil : warnings.joined(separator: " ")
        } catch is CancellationError {
            return
        } catch { errorMessage = error.localizedDescription }
    }

    func saveAllocation(_ preferences: AllocationPreferences) async throws {
        try await database.saveAllocation(preferences)
        portfolio.preferences = preferences
    }
}

enum ImportFormat {
    static let categories = ["Bank", "Credit union", "Brokerage"]
}

extension AppState {
    func syncTransactions() async -> String {
        guard isUnlocked, !syncingMail else { return "Unlock Shepherd or wait for the current sync." }
        syncingMail = true
        defer { syncingMail = false }
        do {
            guard let grant = try GmailKeychain.load(), let rules = grant.rules else {
                throw GmailError("Set up transaction sync in Security → Gmail first.")
            }
            try rules.validate(accounts: accounts)
            let batch = try await EmailAlertService().transactions(grant, rules: rules)
            try Task.checkCancellation()
            guard isUnlocked, let current = try GmailKeychain.load(), current.email == grant.email,
                  current.rules == rules, current.refresh == grant.refresh else {
                throw GmailError("Gmail settings changed. Sync again.")
            }
            let count = try await database.addPending(batch.items)
            pending = try await database.pendingReviews()
            var status = "Checked \(batch.scanned) messages. Added \(count) transactions. Skipped \(batch.items.count - count) duplicates."
            if batch.skipped > 0 || batch.ambiguous > 0 {
                status += " Left out \(batch.skipped) unmatched messages and \(batch.ambiguous) unclear rows. Check the original alerts."
            }
            if batch.deliveryDates > 0 { status += " Used the email date for \(batch.deliveryDates) purchases." }
            return status
        } catch is URLError { return "Unable to contact Gmail. Check your connection and try again." }
        catch { return error.localizedDescription }
    }
}
