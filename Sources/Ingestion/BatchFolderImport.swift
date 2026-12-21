import Foundation

enum BatchCSVFormat: String, Equatable, Sendable {
    case bank = "Bank"
    case postedActivity = "Posted activity"
    case brokerageTransactions = "Brokerage"
    case brokeragePositions = "Brokerage positions"
    case investmentHistory = "Investment trades"
    case unsupported = "Unsupported"
}

enum BatchAccountMatch: Equatable, Sendable {
    case existing(Account, reason: String)
    case newAccount(Account, reason: String)
    case ambiguous(candidates: [Account], reason: String)
    case unresolved(reason: String)

    var account: Account? {
        switch self {
        case .existing(let account, _), .newAccount(let account, _):
            return account
        case .ambiguous, .unresolved:
            return nil
        }
    }

    var isNewAccount: Bool {
        if case .newAccount = self { return true }
        return false
    }

    var needsReview: Bool {
        switch self {
        case .ambiguous, .unresolved: true
        case .existing, .newAccount: false
        }
    }

    var reason: String {
        switch self {
        case .existing(_, let reason),
             .newAccount(_, let reason),
             .ambiguous(_, let reason),
             .unresolved(let reason):
            return reason
        }
    }
}

struct BatchFolderItem: Identifiable, Equatable, Sendable {
    var id: UUID
    var url: URL
    var fileName: String
    var fileFingerprint: String
    var format: BatchCSVFormat
    var accountMatch: BatchAccountMatch
    var selectedAccount: Account?
    var isNewAccount: Bool
    var included: Bool
    var brokerageNumber: String?
    var stagedTransactions: StagedTransactionImport?
    var positionsSnapshot: BrokeragePositionsSnapshot?
    var investmentHistory: InvestmentHistoryImport?
    var errorMessage: String?
    /// Column and sign choices the user made for this file. Nil means automatic detection.
    var bankSettings: BankCSVParser?

    /// Every transaction row read from the file, whether or not it is new.
    var parsedRows: [Transaction] {
        guard let staged = stagedTransactions else { return [] }
        return staged.newTransactions + staged.duplicateTransactions + staged.conflicts.map(\.incoming)
    }

    /// Some card exports list charges as positive amounts, which would import as money in.
    var chargesLookReversed: Bool {
        guard format == .bank, selectedAccount?.kind == .creditCard, bankSettings?.reverseSign != true else { return false }
        let rows = parsedRows
        return rows.filter { $0.amount > 0 }.count > rows.filter { $0.amount < 0 }.count
    }

    var canCommit: Bool {
        guard included, selectedAccount != nil, errorMessage == nil else { return false }
        switch format {
        case .bank, .postedActivity, .brokerageTransactions:
            guard let staged = stagedTransactions else { return false }
            return staged.newCount > 0 || staged.replacedCount > 0
        case .brokeragePositions:
            return positionsSnapshot != nil
        case .investmentHistory:
            return !(investmentHistory?.trades.isEmpty ?? true)
        case .unsupported:
            return false
        }
    }

    static func == (lhs: BatchFolderItem, rhs: BatchFolderItem) -> Bool {
        lhs.id == rhs.id
            && lhs.url == rhs.url
            && lhs.fileName == rhs.fileName
            && lhs.fileFingerprint == rhs.fileFingerprint
            && lhs.format == rhs.format
            && lhs.accountMatch == rhs.accountMatch
            && lhs.selectedAccount == rhs.selectedAccount
            && lhs.isNewAccount == rhs.isNewAccount
            && lhs.included == rhs.included
            && lhs.brokerageNumber == rhs.brokerageNumber
            && lhs.stagedTransactions == rhs.stagedTransactions
            && lhs.positionsSnapshot?.number == rhs.positionsSnapshot?.number
            && lhs.positionsSnapshot?.positions.count == rhs.positionsSnapshot?.positions.count
            && lhs.investmentHistory?.trades == rhs.investmentHistory?.trades
            && lhs.errorMessage == rhs.errorMessage
            && lhs.bankSettings == rhs.bankSettings
    }
}

struct BatchFolderImportPlan: Identifiable, Equatable, Sendable {
    var id = UUID()
    var items: [BatchFolderItem]
    var existingAccounts: [Account]
    var existingTransactions: [Transaction]
    var existingBrokerageLinks: [UUID: String] = [:]
    var importHistory: [ImportBatchRecord] = []
    /// What the user typed as today's balance for accounts this import creates.
    var balanceEntries: [UUID: String] = [:]

    /// Whether to ask for a balance beside this file. Each new account is asked about once.
    func asksForBalance(_ item: BatchFolderItem) -> Bool {
        guard item.included, item.isNewAccount, item.stagedTransactions != nil,
              let account = item.selectedAccount, !account.kind.isInvestment else { return false }
        return items.first { $0.included && $0.stagedTransactions != nil && $0.selectedAccount?.id == account.id }?.id == item.id
    }

    func openingBalances(now: Date) throws -> [BalanceObservation] {
        var seen: Set<UUID> = []
        return try items.compactMap { item in
            guard item.canCommit, item.isNewAccount, item.stagedTransactions != nil,
                  let account = item.selectedAccount, !account.kind.isInvestment, seen.insert(account.id).inserted,
                  let text = balanceEntries[account.id], !text.allSatisfy(\.isWhitespace) else { return nil }
            guard let amount = BalanceObservation.parseAmount(text) else {
                throw CSVError.invalid("Enter a valid balance for \(account.name), such as 1234.56, or leave it blank.")
            }
            return .entered(amount, for: account, now: now)
        }
    }

    var availableAccounts: [Account] {
        var seen = Set(existingAccounts.map(\.id))
        var all = existingAccounts
        for item in items {
            if let acc = item.selectedAccount, seen.insert(acc.id).inserted {
                all.append(acc)
            }
            if case .newAccount(let acc, _) = item.accountMatch, seen.insert(acc.id).inserted {
                all.append(acc)
            }
        }
        return all
    }

    var readyCount: Int {
        items.filter(\.canCommit).count
    }

    /// Rows in the files being imported that match transactions already in the ledger or in another file.
    var conflictCount: Int {
        items.filter(\.included).reduce(0) { $0 + ($1.stagedTransactions?.conflictCount ?? 0) }
    }

    /// The choice shared by every matching row, or nil when they differ.
    var sharedResolution: ImportConflictResolution? {
        let choices = Set(items.filter(\.included).flatMap { $0.stagedTransactions?.conflicts.map(\.resolution) ?? [] })
        return choices.count == 1 ? choices.first : nil
    }

    mutating func resolveAllConflicts(_ resolution: ImportConflictResolution) {
        for index in items.indices where items[index].included {
            for conflict in items[index].stagedTransactions?.conflicts.indices ?? 0..<0 {
                items[index].stagedTransactions?.conflicts[conflict].resolution = resolution
            }
        }
        self = BatchFolderScanner.restagePlan(self)
    }

    /// Renames a proposed account everywhere it is used. Accounts already in the ledger never change here.
    mutating func updateNewAccount(id: UUID, name: String, kind: AccountKind) {
        guard !existingAccounts.contains(where: { $0.id == id }) else { return }
        for index in items.indices {
            if items[index].selectedAccount?.id == id {
                items[index].selectedAccount?.name = name
                items[index].selectedAccount?.kind = kind
            }
            if case .newAccount(var account, let reason) = items[index].accountMatch, account.id == id {
                account.name = name
                account.kind = kind
                items[index].accountMatch = .newAccount(account, reason: reason)
            }
        }
        self = BatchFolderScanner.restagePlan(self)
    }

    var needsAttentionCount: Int {
        items.filter { $0.format != .unsupported && $0.selectedAccount == nil }.count
    }

    var unsupportedCount: Int {
        items.filter { $0.format == .unsupported }.count
    }
}

enum BatchFolderScanner {
    static let fileExtensions = ["csv", "tsv", "txt"]

    /// Adds files, or every CSV and TSV file directly inside a folder, to an import in progress.
    /// Choices already made are kept. Files still missing an account are matched again, because
    /// a new file can supply it.
    static func add(_ urls: [URL], to plan: BatchFolderImportPlan) throws -> BatchFolderImportPlan {
        var files: [URL] = []
        for url in urls {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            files += isFolder ? try csvFiles(in: url) : [url]
        }
        var updated = plan
        let retry = plan.items.filter { $0.selectedAccount == nil && $0.format != .unsupported && $0.bankSettings == nil }
        updated.items.removeAll { item in retry.contains { $0.id == item.id } }
        var seen = Set(updated.items.map(\.url.standardizedFileURL))
        let pending = (retry.map(\.url) + files).filter { seen.insert($0.standardizedFileURL).inserted }

        var links = plan.existingBrokerageLinks
        for item in updated.items where item.included && item.format == .brokeragePositions {
            if let account = item.selectedAccount, let number = item.brokerageNumber { links[account.id] = number }
        }
        updated.items += scan(
            files: pending,
            existingAccounts: updated.availableAccounts,
            existingTransactions: plan.existingTransactions,
            brokerageLinks: links,
            importHistory: plan.importHistory
        ).items
        return restagePlan(updated)
    }

    /// Reads one file again with the format and columns the user chose.
    static func applySettings(
        _ settings: BankCSVParser,
        format: BatchCSVFormat,
        toItem id: UUID,
        in plan: BatchFolderImportPlan
    ) throws -> BatchFolderImportPlan {
        guard let index = plan.items.firstIndex(where: { $0.id == id }) else { return plan }
        var updated = plan
        var item = plan.items[index]
        let custom = format == .bank && settings != BankCSVParser() ? settings : nil
        guard try !parseTransactions(url: item.url, format: format, accountID: UUID(), bank: custom).isEmpty else {
            throw CSVError.invalid("The file contains no transactions.")
        }
        item.format = format
        item.bankSettings = custom
        item.errorMessage = nil
        item.investmentHistory = nil
        if item.selectedAccount == nil {
            item.accountMatch = matchTransactionAccount(
                url: item.url, format: format, accounts: plan.availableAccounts, history: plan.importHistory
            )
            item.selectedAccount = item.accountMatch.account
        }
        item.included = item.selectedAccount != nil
        updated.items[index] = item
        return restagePlan(updated)
    }

    static func scan(
        folderURL: URL,
        existingAccounts: [Account],
        existingTransactions: [Transaction],
        brokerageLinks: [UUID: String]
    ) throws -> BatchFolderImportPlan {
        scan(files: try csvFiles(in: folderURL), existingAccounts: existingAccounts,
             existingTransactions: existingTransactions, brokerageLinks: brokerageLinks)
    }

    private static func csvFiles(in folderURL: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ).filter { url in
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true
                && values.isSymbolicLink != true
                && ["csv", "tsv"].contains(url.pathExtension.lowercased())
        }.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    static func scan(
        files urls: [URL],
        existingAccounts: [Account],
        existingTransactions: [Transaction],
        brokerageLinks: [UUID: String],
        importHistory: [ImportBatchRecord] = []
    ) -> BatchFolderImportPlan {
        // First pass: detect formats and collect any brokerage positions numbers so
        // trade-history files in the same folder can link to a new brokerage account.
        struct ParsedEntry {
            let url: URL
            let fingerprint: String
            let format: BatchCSVFormat
            let positions: [BrokeragePositionsSnapshot]
            let activity: ActivityFile?
            let error: String?
        }

        var entries: [ParsedEntry] = []
        var plannedAccounts = existingAccounts
        var plannedLinks = brokerageLinks

        for url in urls {
            guard fileExtensions.contains(url.pathExtension.lowercased()) else {
                entries.append(ParsedEntry(url: url, fingerprint: "", format: .unsupported, positions: [], activity: nil,
                                           error: "Only CSV, TSV and TXT files can be imported."))
                continue
            }
            let fingerprint = (try? ImportStagingEngine.fileFingerprint(for: url)) ?? ""
            if let snapshots = try? BrokeragePositionsParser.parse(url), !snapshots.isEmpty {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .brokeragePositions, positions: snapshots, activity: nil, error: nil))
                continue
            }
            if let activity = try? ActivityFile(url) {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .investmentHistory, positions: [], activity: activity, error: nil))
                continue
            }
            if looksLikePostedActivity(url), (try? CreditUnionParser().parse(url, accountID: UUID())) != nil {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .postedActivity, positions: [], activity: nil, error: nil))
                continue
            }
            if (try? BankCSVParser().parse(url, accountID: UUID())) != nil {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .bank, positions: [], activity: nil, error: nil))
                continue
            }
            if (try? CreditUnionParser().parse(url, accountID: UUID())) != nil {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .postedActivity, positions: [], activity: nil, error: nil))
                continue
            }
            if (try? BrokerageCSVParser().parse(url, accountID: UUID())) != nil {
                entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .brokerageTransactions, positions: [], activity: nil, error: nil))
                continue
            }
            let message = diagnoseUnsupportedFile(url)
            entries.append(ParsedEntry(url: url, fingerprint: fingerprint, format: .unsupported, positions: [], activity: nil, error: message))
        }

        var items: [BatchFolderItem] = []

        // Materialize brokerage positions first so downstream activity files can link to them.
        for entry in entries where entry.format == .brokeragePositions {
            for snapshot in entry.positions {
                let match = matchBrokerageAccount(
                    number: snapshot.number,
                    suggestedName: snapshot.name,
                    suggestedBalance: snapshot.total,
                    accounts: plannedAccounts,
                    links: plannedLinks
                )
                if case .newAccount(let created, _) = match {
                    plannedAccounts.append(created)
                    plannedLinks[created.id] = snapshot.number
                } else if case .existing(let existingAcc, _) = match, plannedLinks[existingAcc.id] == nil {
                    plannedLinks[existingAcc.id] = snapshot.number
                }
                items.append(BatchFolderItem(
                    id: UUID(),
                    url: entry.url,
                    fileName: entry.url.lastPathComponent,
                    fileFingerprint: entry.fingerprint,
                    format: .brokeragePositions,
                    accountMatch: match,
                    selectedAccount: match.account,
                    isNewAccount: match.isNewAccount,
                    included: !match.needsReview,
                    brokerageNumber: snapshot.number,
                    stagedTransactions: nil,
                    positionsSnapshot: snapshot,
                    investmentHistory: nil,
                    errorMessage: nil
                ))
            }
        }

        var virtualTransactions = existingTransactions

        // Process investment history and transaction CSVs in order.
        for entry in entries where entry.format != .brokeragePositions {
            switch entry.format {
            case .investmentHistory:
                guard let activity = entry.activity else { continue }
                let number = activity.numbers.count == 1 ? activity.numbers.first : nil
                let match = matchBrokerageAccount(
                    number: number,
                    suggestedName: nil,
                    suggestedBalance: 0,
                    accounts: plannedAccounts,
                    links: plannedLinks
                )
                let targetAccount = match.account
                var parsedHistory: InvestmentHistoryImport?
                var itemError: String?
                var finalFormat: BatchCSVFormat = .investmentHistory
                var stagedTx: StagedTransactionImport?

                if let targetAccount {
                    let linkedNumber = plannedLinks[targetAccount.id]
                    if let parsed = try? InvestmentHistoryParser.parse(activity, accountID: targetAccount.id, linkedNumber: linkedNumber) {
                        parsedHistory = parsed
                    } else if let cashRows = try? BrokerageCSVParser().parse(entry.url, accountID: targetAccount.id), !cashRows.isEmpty {
                        finalFormat = .brokerageTransactions
                        stagedTx = ImportStagingEngine.stage(
                            account: targetAccount,
                            isNewAccount: match.isNewAccount,
                            parsed: cashRows,
                            existing: virtualTransactions,
                            sourceType: "Brokerage",
                            sourceName: entry.url.lastPathComponent,
                            fileFingerprint: entry.fingerprint,
                            signInterpretation: "Standard signed ledger: negative = outflow, positive = inflow."
                        )
                        virtualTransactions.append(contentsOf: stagedTx?.newTransactions ?? [])
                    } else {
                        itemError = "Could not parse investment trades for \(targetAccount.name)."
                    }
                } else {
                    // Validate structure even before user chooses an account.
                    do {
                        _ = try InvestmentHistoryParser.parse(activity, accountID: UUID(), linkedNumber: nil)
                    } catch {
                        itemError = error.localizedDescription
                    }
                }

                items.append(BatchFolderItem(
                    id: UUID(),
                    url: entry.url,
                    fileName: entry.url.lastPathComponent,
                    fileFingerprint: entry.fingerprint,
                    format: finalFormat,
                    accountMatch: match,
                    selectedAccount: targetAccount,
                    isNewAccount: match.isNewAccount,
                    included: targetAccount != nil && itemError == nil,
                    brokerageNumber: number,
                    stagedTransactions: stagedTx,
                    positionsSnapshot: nil,
                    investmentHistory: parsedHistory,
                    errorMessage: itemError
                ))

            case .bank, .postedActivity, .brokerageTransactions:
                let match = matchTransactionAccount(
                    url: entry.url,
                    format: entry.format,
                    accounts: plannedAccounts,
                    history: importHistory
                )
                if case .newAccount(let created, _) = match {
                    plannedAccounts.append(created)
                }

                var staged: StagedTransactionImport?
                var itemError: String?
                if let account = match.account {
                    do {
                        let parsed = try parseTransactions(url: entry.url, format: entry.format, accountID: account.id)
                        staged = ImportStagingEngine.stage(
                            account: account,
                            isNewAccount: match.isNewAccount,
                            parsed: parsed,
                            existing: virtualTransactions,
                            sourceType: entry.format.rawValue,
                            sourceName: entry.url.lastPathComponent,
                            fileFingerprint: entry.fingerprint,
                            signInterpretation: "Standard signed ledger: negative = outflow, positive = inflow."
                        )
                        if let staged {
                            virtualTransactions.append(contentsOf: staged.newTransactions)
                        }
                    } catch {
                        itemError = error.localizedDescription
                    }
                }

                items.append(BatchFolderItem(
                    id: UUID(),
                    url: entry.url,
                    fileName: entry.url.lastPathComponent,
                    fileFingerprint: entry.fingerprint,
                    format: entry.format,
                    accountMatch: match,
                    selectedAccount: match.account,
                    isNewAccount: match.isNewAccount,
                    included: match.account != nil && itemError == nil,
                    brokerageNumber: nil,
                    stagedTransactions: staged,
                    positionsSnapshot: nil,
                    investmentHistory: nil,
                    errorMessage: itemError
                ))

            case .unsupported:
                items.append(BatchFolderItem(
                    id: UUID(),
                    url: entry.url,
                    fileName: entry.url.lastPathComponent,
                    fileFingerprint: entry.fingerprint,
                    format: .unsupported,
                    accountMatch: .unresolved(reason: entry.error ?? "Unsupported CSV format."),
                    selectedAccount: nil,
                    isNewAccount: false,
                    included: false,
                    brokerageNumber: nil,
                    stagedTransactions: nil,
                    positionsSnapshot: nil,
                    investmentHistory: nil,
                    errorMessage: entry.error ?? "Unsupported CSV format."
                ))

            case .brokeragePositions:
                break
            }
        }

        return BatchFolderImportPlan(
            items: items,
            existingAccounts: existingAccounts,
            existingTransactions: existingTransactions,
            existingBrokerageLinks: brokerageLinks,
            importHistory: importHistory
        )
    }

    static func restagePlan(_ plan: BatchFolderImportPlan) -> BatchFolderImportPlan {
        var updated = plan
        var virtualTransactions = plan.existingTransactions
        let knownIDs = Set(plan.existingAccounts.map(\.id))
        var plannedLinks = plan.existingBrokerageLinks

        // Collect brokerage links established by included brokerage positions items first.
        for index in updated.items.indices {
            var item = updated.items[index]
            item.isNewAccount = item.selectedAccount.map { !knownIDs.contains($0.id) } ?? false
            if item.format == .brokeragePositions,
               item.included,
               let account = item.selectedAccount,
               let number = item.positionsSnapshot?.number,
               !number.isEmpty {
                plannedLinks[account.id] = number
            }
            updated.items[index] = item
        }

        for index in updated.items.indices {
            var item = updated.items[index]
            item.isNewAccount = item.selectedAccount.map { !knownIDs.contains($0.id) } ?? false
            guard let account = item.selectedAccount else {
                item.stagedTransactions = nil
                item.investmentHistory = nil
                item.included = false
                updated.items[index] = item
                continue
            }

            switch item.format {
            case .bank, .postedActivity, .brokerageTransactions:
                let previousResolutions = Dictionary(
                    (item.stagedTransactions?.conflicts ?? []).map {
                        (conflictKey($0), $0.resolution)
                    },
                    uniquingKeysWith: { _, latest in latest }
                )
                do {
                    let parsed = try parseTransactions(url: item.url, format: item.format, accountID: account.id, bank: item.bankSettings)
                    var staged = ImportStagingEngine.stage(
                        account: account,
                        isNewAccount: item.isNewAccount,
                        parsed: parsed,
                        existing: virtualTransactions,
                        sourceType: item.format.rawValue,
                        sourceName: item.fileName,
                        fileFingerprint: item.fileFingerprint,
                        signInterpretation: item.bankSettings?.reverseSign == true
                            ? "Reversed CSV sign: positive charges stored as outflows (-)."
                            : "Standard signed ledger: negative = outflow, positive = inflow."
                    )
                    for idx in staged.conflicts.indices {
                        if let saved = previousResolutions[conflictKey(staged.conflicts[idx])] {
                            staged.conflicts[idx].resolution = saved
                        }
                    }
                    item.stagedTransactions = staged
                    item.errorMessage = nil
                    if item.included {
                        virtualTransactions.append(contentsOf: staged.newTransactions)
                        for conflict in staged.conflicts where conflict.resolution == .importAsNew {
                            virtualTransactions.append(conflict.incoming)
                        }
                    }
                } catch {
                    item.stagedTransactions = nil
                    item.errorMessage = error.localizedDescription
                    item.included = false
                }

            case .investmentHistory:
                if let activity = try? ActivityFile(item.url) {
                    let linkedNumber = plannedLinks[account.id]
                    do {
                        item.investmentHistory = try InvestmentHistoryParser.parse(activity, accountID: account.id, linkedNumber: linkedNumber)
                        item.stagedTransactions = nil
                        item.errorMessage = nil
                    } catch {
                        if let cashRows = try? BrokerageCSVParser().parse(item.url, accountID: account.id), !cashRows.isEmpty {
                            let staged = ImportStagingEngine.stage(
                                account: account,
                                isNewAccount: item.isNewAccount,
                                parsed: cashRows,
                                existing: virtualTransactions,
                                sourceType: "Brokerage",
                                sourceName: item.fileName,
                                fileFingerprint: item.fileFingerprint,
                                signInterpretation: "Standard signed ledger: negative = outflow, positive = inflow."
                            )
                            item.format = .brokerageTransactions
                            item.investmentHistory = nil
                            item.stagedTransactions = staged
                            item.errorMessage = nil
                            if item.included {
                                virtualTransactions.append(contentsOf: staged.newTransactions)
                            }
                        } else {
                            item.investmentHistory = nil
                            item.errorMessage = error.localizedDescription
                            item.included = false
                        }
                    }
                }

            case .brokeragePositions, .unsupported:
                break
            }

            updated.items[index] = item
        }
        return updated
    }

    private static func conflictKey(_ conflict: StagedImportConflict) -> String {
        // Rows from another file in this import get a new ID on every pass, so prefer the source ID.
        let existing = conflict.existing.sourceID ?? conflict.existing.id.uuidString
        if let incoming = conflict.incoming.sourceID { return "\(existing)|\(incoming)" }
        return "\(existing)|\(conflict.incoming.postedAt.timeIntervalSince1970)|\(conflict.incoming.amount)|\(conflict.incoming.merchant)"
    }

    private static func parseTransactions(url: URL, format: BatchCSVFormat, accountID: UUID, bank: BankCSVParser? = nil) throws -> [Transaction] {
        switch format {
        case .bank:
            return try (bank ?? BankCSVParser()).parse(url, accountID: accountID)
        case .postedActivity:
            return try CreditUnionParser().parse(url, accountID: accountID)
        case .brokerageTransactions:
            return try BrokerageCSVParser().parse(url, accountID: accountID)
        case .brokeragePositions, .investmentHistory, .unsupported:
            throw CSVError.invalid("This file does not contain transaction rows.")
        }
    }

    private static func looksLikePostedActivity(_ url: URL) -> Bool {
        guard let rows = try? CSVParser.rows(url), let header = rows.first else { return false }
        let lower = Set(header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return lower.contains("posting status") || lower.contains("transaction id") || lower.contains("posting date")
    }

    private static func diagnoseUnsupportedFile(_ url: URL) -> String {
        do {
            _ = try BankCSVParser().parse(url, accountID: UUID())
            return "Unsupported CSV structure."
        } catch {
            return error.localizedDescription
        }
    }

    private static func matchBrokerageAccount(
        number: String?,
        suggestedName: String?,
        suggestedBalance: Decimal,
        accounts: [Account],
        links: [UUID: String]
    ) -> BatchAccountMatch {
        if let number, !number.isEmpty {
            if let linkedID = links.first(where: { $0.value == number })?.key,
               let account = accounts.first(where: { $0.id == linkedID }) {
                return .existing(account, reason: "Matched brokerage account link …\(number.suffix(4))")
            }
        }
        let investmentAccounts = accounts.filter { $0.kind == .brokerage || $0.kind == .retirement }
        if let suggestedName, !suggestedName.isEmpty {
            let exact = investmentAccounts.filter { $0.name.caseInsensitiveCompare(suggestedName) == .orderedSame }
            if exact.count == 1 {
                return .existing(exact[0], reason: "Matched existing brokerage account “\(exact[0].name)”")
            }
            if exact.isEmpty {
                let fresh = Account(name: suggestedName, institution: "Brokerage", kind: .brokerage, balance: suggestedBalance)
                return .newAccount(fresh, reason: "New brokerage account from positions export")
            }
            return .ambiguous(candidates: exact, reason: "Multiple brokerage accounts share this name.")
        }
        if investmentAccounts.count == 1 {
            return .existing(investmentAccounts[0], reason: "Matched sole brokerage account “\(investmentAccounts[0].name)”")
        }
        if investmentAccounts.isEmpty {
            return .unresolved(reason: "Import a brokerage positions CSV first or choose a brokerage account.")
        }
        return .ambiguous(candidates: investmentAccounts, reason: "Choose which brokerage account owns this activity.")
    }

    private static func matchTransactionAccount(
        url: URL,
        format: BatchCSVFormat,
        accounts: [Account],
        history: [ImportBatchRecord]
    ) -> BatchAccountMatch {
        let stem = url.deletingPathExtension().lastPathComponent
        let stemWords = normalizedWords(stem)
        let stemJoined = stemWords.joined(separator: " ")

        // 1. Exact account name match inside filename.
        let nameMatches = accounts.filter { account in
            let accountPhrase = normalizedWords(account.name).joined(separator: " ")
            return !accountPhrase.isEmpty && stemJoined.contains(accountPhrase)
        }
        if nameMatches.count == 1 {
            return .existing(nameMatches[0], reason: "Filename matches “\(nameMatches[0].name)”")
        }
        if nameMatches.count > 1 {
            return .ambiguous(candidates: nameMatches, reason: "Filename matches multiple existing accounts.")
        }

        // 2. The account an earlier download with the same naming pattern went to.
        if let pattern = namePattern(url.lastPathComponent) {
            let previous = Set(history.filter { $0.rolledBackAt == nil && namePattern($0.sourceName) == pattern }.map(\.accountID))
            if previous.count == 1, let account = accounts.first(where: { previous.contains($0.id) }) {
                return .existing(account, reason: "Earlier files named like this went to “\(account.name)”")
            }
        }

        // 3. Infer account kind from filename keywords.
        let inferred = inferAccountKind(from: stemWords, format: format)
        if let inferred {
            let sameKind = accounts.filter { $0.kind == inferred.kind }
            if sameKind.count == 1 {
                return .existing(sameKind[0], reason: "Filename indicates \(inferred.label); matched “\(sameKind[0].name)”")
            }
            if sameKind.isEmpty {
                let fresh = Account(
                    name: inferred.defaultName,
                    institution: format == .postedActivity ? "Credit union" : format.rawValue,
                    kind: inferred.kind,
                    balance: 0
                )
                return .newAccount(fresh, reason: "New \(inferred.label) account inferred from filename")
            }
            return .ambiguous(candidates: sameKind, reason: "Multiple \(inferred.label) accounts exist; choose one.")
        }

        return .unresolved(reason: "Could not tell which account owns “\(url.lastPathComponent)”. Choose an account to include it.")
    }

    /// A file name without dates and generic words, or nil when nothing distinctive is left.
    /// Other digits stay, because banks often put the last four of an account number there.
    private static func namePattern(_ fileName: String) -> String? {
        let generic: Set<String> = [
            "export", "exported", "transaction", "transactions", "statement", "statements", "activity",
            "history", "download", "report", "account", "accounts", "data", "file", "copy", "posted", "from", "to",
            "jan", "january", "feb", "february", "mar", "march", "apr", "april", "may", "jun", "june", "jul", "july",
            "aug", "august", "sep", "sept", "september", "oct", "october", "nov", "november", "dec", "december"
        ]
        let words = normalizedWords((fileName as NSString).deletingPathExtension)
            .map { $0.replacingOccurrences(of: #"\d{6,}|20\d\d|(?<!\d)\d{1,2}(?!\d)"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty && !generic.contains($0) }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    private static func inferAccountKind(from words: [String], format: BatchCSVFormat) -> (kind: AccountKind, label: String, defaultName: String)? {
        let wordSet = Set(words)
        let joined = words.joined(separator: " ")
        if joined.contains("credit card") || wordSet.contains("creditcard") || wordSet.contains("card") {
            return (.creditCard, "credit card", "Credit Card")
        }
        if wordSet.contains("checking") {
            return (.checking, "checking", "Checking")
        }
        if wordSet.contains("savings") {
            return (.savings, "savings", "Savings")
        }
        if wordSet.contains("brokerage") || format == .brokerageTransactions {
            return (.brokerage, "brokerage", "Brokerage")
        }
        if wordSet.contains("ira") || wordSet.contains("roth") || wordSet.contains("401k") || wordSet.contains("retirement") {
            return (.retirement, "retirement", "Retirement")
        }
        if wordSet.contains("loan") || wordSet.contains("mortgage") {
            return (.loan, "loan", "Loan")
        }
        return nil
    }

    private static func normalizedWords(_ raw: String) -> [String] {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
