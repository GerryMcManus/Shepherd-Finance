import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct TransactionsView: View {
    @EnvironmentObject private var state: AppState
    @Binding var query: String
    @FocusState private var searching: Bool
    @State private var bank = BankCSVParser()
    @State private var institution = "Bank"
    @State private var existingInstitution: String?
    @State private var accountName = ""
    @State private var kind: AccountKind = .checking
    @State private var syncSetup = false
    @State private var showingPending = false
    @State private var showingReconciliation = false
    @State private var showingImport = false
    @State private var inboxSelection: URL?
    @State private var selected = Set<UUID>()
    @State private var categorizing: CategoryEdit?

    private var filtered: [Transaction] {
        guard !query.isEmpty else { return state.transactions }
        return state.transactions.filter {
            $0.merchant.localizedCaseInsensitiveContains(query)
            || ($0.category ?? "Needs review").localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Transactions") {
                Button(state.syncingMail ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath") {
                    if (try? GmailKeychain.load()?.rules) == nil { syncSetup = true }
                    else { Task { state.notice = await state.syncTransactions() } }
                }.disabled(state.syncingMail)
                if !state.accounts.isEmpty {
                    let pendingTransfers = state.transferCandidates.filter(\.isOpen).count
                    Button(pendingTransfers > 0 ? "Reconcile (\(pendingTransfers))" : "Reconcile") {
                        showingReconciliation = true
                    }
                    Button("Pending (\(state.pending.count))") { showingPending = true }
                }
                if !state.transactions.isEmpty {
                    scanFolderButton
                    importButton
                }
            }
            if state.transactions.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.statements, title: "Import your first statement",
                                  detail: "Choose a bank or brokerage CSV, or scan a whole folder of statements at once.") {
                    HStack(spacing: 12) {
                        scanFolderButton
                        importButton
                    }
                }
            } else {
                let results = filtered
                HStack {
                    searchField
                    Spacer()
                    let visible = selected.intersection(results.map(\.id))
                    Button("Set category…") { categorizing = CategoryEdit(transactionIDs: visible) }
                        .disabled(visible.isEmpty)
                        .help("Select one or more transactions first")
                    Text(results.count == 1 ? "1 transaction" : "\(results.count) transactions")
                        .monospacedDigit()
                        .foregroundStyle(ShepherdPalette.secondary)
                }
                if results.isEmpty {
                    LedgerPlaceholder(artwork: ShepherdArtwork.statements, title: "No matching transactions",
                                      detail: "Try a different merchant or category.") {
                        Button("Clear search") { query = "" }
                    }
                } else {
                    transactionTable(results)
                }
            }
        }
        .padding(26)
        .sheet(item: $categorizing) { CategoryEditorView(edit: $0) }
        .sheet(isPresented: $syncSetup) { TransactionSyncView() }
        .sheet(isPresented: $showingPending) { PendingView() }
        .sheet(isPresented: $showingReconciliation) { ReconciliationView() }
        .sheet(isPresented: $showingImport) { importSheet }
        .sheet(item: $state.stagedImport) { staged in
            StagedImportReviewSheet(staged: staged)
        }
        .sheet(item: $state.batchFolderImport) { plan in
            BatchFolderReviewSheet(plan: plan)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button { searching = true } label: { Label("Search", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
            TextField("Search merchant or category", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: { Label("Clear search", systemImage: "xmark.circle.fill") }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .frame(maxWidth: 340)
        .background(ShepherdPalette.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(searching ? ShepherdPalette.accent : ShepherdPalette.rule))
    }

    private func transactionTable(_ results: [Transaction]) -> some View {
        Table(results, selection: $selected) {
            TableColumn("Date") { item in
                Text(item.postedAt, format: .dateTime.month(.abbreviated).day().year())
                    .environment(\.timeZone, .gmt)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            .width(min: 85, ideal: 93, max: 105)
            TableColumn("Merchant") { item in
                Text(item.merchant).fontWeight(.medium).lineLimit(2).help(item.merchant)
                    .padding(.vertical, 9)
            }
            TableColumn("Category") { item in
                Text(item.category ?? "Needs review")
                    .foregroundStyle(item.needsReview ? ShepherdPalette.accent : ShepherdPalette.secondary)
                    .lineLimit(1)
            }
            .width(min: 95, ideal: 105, max: 145)
            TableColumn("Account") { item in
                Text(state.accounts.first { $0.id == item.accountID }?.name ?? "Unknown account")
                    .lineLimit(1)
            }
            .width(min: 85, ideal: 115, max: 160)
            TableColumn("Amount") { item in
                Text(item.amount.currency)
                    .monospacedDigit().fontWeight(.medium)
                    .foregroundStyle(item.amount < 0 ? ShepherdPalette.accent : ShepherdPalette.inflow)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .width(min: 89, ideal: 105, max: 136)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Set category…") { categorizing = CategoryEdit(transactionIDs: ids) }.disabled(ids.isEmpty)
        }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .shepherdPanel(padding: 8)
    }

    private var scanFolderButton: some View {
        Button {
            chooseFolder()
        } label: {
            Label("Scan folder…", systemImage: "folder.badge.plus")
        }
        .buttonStyle(.bordered)
    }

    private var importButton: some View {
        Button {
            state.refreshInbox()
            showingImport = true
        } label: {
            let suffix = state.inboxFiles.isEmpty ? "" : " (\(state.inboxFiles.count) in Inbox)"
            Label("Import CSV\(suffix)", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ShepherdActionStyle())
    }

    private var importSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import transactions").font(.title2.weight(.semibold))
            Picker("CSV format", selection: $institution) {
                ForEach(ImportFormat.categories, id: \.self) { Text($0 == "Credit union" ? "Posted activity" : $0).tag($0) }
            }
            .onChange(of: institution) { _, _ in existingInstitution = nil }
            if institution == "Bank" {
                DisclosureGroup("Custom bank columns and formats") {
                    VStack(alignment: .leading) {
                        Text("Leave blank for automatic detection. Enter header names or column numbers like #2. Use either amount or debit and credit.").font(.caption).fixedSize(horizontal: false, vertical: true)
                        HStack { TextField("Date", text: $bank.date); TextField("Description", text: $bank.description) }
                        HStack { TextField("Amount", text: $bank.amount); TextField("Debit/credit indicator", text: $bank.direction) }
                        HStack { TextField("Debit", text: $bank.debit); TextField("Credit", text: $bank.credit) }
                        HStack {
                            Toggle("No header", isOn: $bank.headerless)
                            Stepper("Skip first \(bank.skip) rows", value: $bank.skip, in: 0...1000)
                        }
                        HStack {
                            Toggle("Day first", isOn: $bank.dayFirst)
                            Toggle("Decimal comma", isOn: $bank.decimalComma)
                            Toggle("Reverse amount sign", isOn: $bank.reverseSign)
                        }
                        Button("Reset to automatic") { bank = BankCSVParser() }
                    }.textFieldStyle(.roundedBorder)
                }
            }
            LegacyInstitutionPicker(selection: $existingInstitution, category: institution)
            TextField("Account name", text: $accountName)
            Picker("Account type", selection: $kind) {
                ForEach(AccountKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if state.inboxFiles.isEmpty {
                Text("No CSV files in Inbox.").foregroundStyle(.secondary)
            } else {
                Picker("Inbox file", selection: $inboxSelection) {
                    Text("Select a file").tag(Optional<URL>.none)
                    ForEach(state.inboxFiles, id: \.self) { url in
                        Text(url.lastPathComponent).tag(Optional(url))
                    }
                }
            }
            Button("Show Inbox in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.inbox.folder]) }
            Text("Review the imported transactions and verify amounts and dates against your statement. Account balances are not updated by imports.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { showingImport = false }.keyboardShortcut(.cancelAction)
                Button("Scan folder…") { showingImport = false; chooseFolder() }
                Spacer()
                let missingName = accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button("Choose CSV…") { chooseFile() }.disabled(missingName)
                Button("Import Inbox file") { importInbox() }
                    .disabled(inboxSelection == nil || missingName)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan Folder"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await state.scanFolderForImport(url) }
        }
    }
    private func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { showingImport = false; Task { await state.stageCSV(url: url, institution: existingInstitution ?? institution, format: institution, accountName: accountName, kind: kind, bank: bank) } }
    }
    private func importInbox() {
        guard let url = inboxSelection, state.inboxFiles.contains(url) else { state.errorMessage = "The selected Inbox file is no longer available."; return }
        showingImport = false; inboxSelection = nil; Task { await state.stageCSV(url: url, institution: existingInstitution ?? institution, format: institution, accountName: accountName, kind: kind, bank: bank) }
    }
}

private struct StagedImportReviewSheet: View {
    @EnvironmentObject private var state: AppState
    @State var staged: StagedTransactionImport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review staged import").font(.title2.weight(.semibold))
            Text("\(staged.sourceName) → \(staged.account.name) (\(staged.sourceType))")
                .font(.headline)
            if let range = staged.dateRange {
                Text("Date range: \(range.lowerBound, format: .dateTime.month(.abbreviated).day().year()) – \(range.upperBound, format: .dateTime.month(.abbreviated).day().year())")
                    .environment(\.timeZone, .gmt)
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Parsed: \(staged.parsedCount)")
                    Text("New: \(staged.newCount)")
                    Text("Duplicates: \(staged.duplicateCount)")
                    Text("Conflicts: \(staged.conflictCount)")
                    Text("Skipped: \(staged.skippedCount)")
                }
                .monospacedDigit()
                .font(.callout.weight(.medium))
            }
            .shepherdPanel(padding: 12)

            VStack(alignment: .leading, spacing: 4) {
                Text("Sign interpretation: \(staged.signInterpretation)")
                Text("Posted net movement: \(staged.netMovement.currency)")
                Text(staged.balanceEffect)
            }
            .font(.callout)
            .foregroundStyle(ShepherdPalette.secondary)

            if !staged.conflicts.isEmpty {
                Divider()
                Text("Resolve \(staged.conflicts.count) conflicting item(s)").font(.headline)
                List(staged.conflicts.indices, id: \.self) { index in
                    let conflict = staged.conflicts[index]
                    VStack(alignment: .leading, spacing: 6) {
                        Text(conflict.reason.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Existing: \(conflict.existing.merchant) · \(conflict.existing.amount.currency)")
                                Text(conflict.existing.postedAt, format: .dateTime.month(.abbreviated).day().year())
                                    .environment(\.timeZone, .gmt)
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("Incoming: \(conflict.incoming.merchant) · \(conflict.incoming.amount.currency)")
                                Text(conflict.incoming.postedAt, format: .dateTime.month(.abbreviated).day().year())
                                    .environment(\.timeZone, .gmt)
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                            }
                        }
                        .font(.callout)
                        Picker("Resolution", selection: $staged.conflicts[index].resolution) {
                            ForEach(ImportConflictResolution.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 200)
            }

            if staged.newCount == 0 && staged.replacedCount == 0 {
                Text("All parsed rows already match existing transactions or are set to skip. Nothing will be modified.")
                    .font(.callout)
                    .foregroundStyle(ShepherdPalette.secondary)
            }

            HStack {
                Button("Cancel") { state.stagedImport = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Commit import") {
                    Task { await state.commitStagedImport(staged) }
                }
                .buttonStyle(ShepherdActionStyle())
                .disabled(staged.newCount == 0 && staged.replacedCount == 0)
            }
        }
        .padding(24)
        .frame(width: 620)
    }
}

// The encrypted account records supply any older institution labels locally.
struct LegacyInstitutionPicker: View {
    @EnvironmentObject var state: AppState
    @Binding var selection: String?
    let category: String

    var body: some View {
        let labels = Set(state.accounts.map(\.institution)).subtracting(ImportFormat.categories)
        if !labels.isEmpty {
            Picker("Local institution", selection: $selection) {
                Text(category == "Credit union" ? "Posted activity" : category).tag(Optional<String>.none)
                ForEach(labels.sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
    }
}

struct BatchFolderReviewSheet: View {
    @EnvironmentObject private var state: AppState
    @State var plan: BatchFolderImportPlan
    @State private var creatingAccountForItemID: UUID?
    @State private var newAccountName = ""
    @State private var newAccountKind: AccountKind = .checking

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review scanned folder").font(.title2.weight(.semibold))
                    Text(plan.folderURL.path)
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            summaryPanel

            List {
                ForEach(plan.items.indices, id: \.self) { index in
                    itemRow(index: index)
                        .padding(.vertical, 4)
                }
            }
            .frame(minHeight: 300, maxHeight: 420)

            HStack(spacing: 12) {
                Button("Cancel") { state.clearBatchFolderImport() }
                    .keyboardShortcut(.cancelAction)
                Text("Unresolved files remain excluded until you assign an account. All selected files commit together.")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Commit \(plan.readyCount) file(s)") {
                    Task { await state.commitBatchFolderImport(plan) }
                }
                .buttonStyle(ShepherdActionStyle())
                .disabled(!plan.items.contains(where: \.canCommit))
            }
        }
        .padding(24)
        .frame(width: 760)
    }

    private var summaryPanel: some View {
        let readyItems = plan.items.filter(\.canCommit)
        let totalNewTx = readyItems.compactMap(\.stagedTransactions?.newCount).reduce(0, +)
        let totalConflicts = readyItems.compactMap(\.stagedTransactions?.conflictCount).reduce(0, +)
        let totalPositions = readyItems.compactMap { $0.positionsSnapshot?.positions.count }.reduce(0, +)
        let totalTrades = readyItems.compactMap { $0.investmentHistory?.trades.count }.reduce(0, +)

        return Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                Text("Files: \(plan.items.count)")
                Text("Ready: \(plan.readyCount)")
                Text("Needs review: \(plan.needsAttentionCount)")
                    .foregroundStyle(plan.needsAttentionCount > 0 ? Color.orange : Color.primary)
                Text("Unsupported: \(plan.unsupportedCount)")
                    .foregroundStyle(plan.unsupportedCount > 0 ? ShepherdPalette.secondary : Color.primary)
            }
            .monospacedDigit()
            .font(.callout.weight(.medium))

            GridRow {
                Text("New tx: \(totalNewTx)")
                Text("Conflicts: \(totalConflicts)")
                    .foregroundStyle(totalConflicts > 0 ? Color.orange : Color.primary)
                Text("Positions: \(totalPositions)")
                Text("Trades: \(totalTrades)")
            }
            .monospacedDigit()
            .font(.caption)
            .foregroundStyle(ShepherdPalette.secondary)
        }
        .shepherdPanel(padding: 12)
    }

    @ViewBuilder
    private func itemRow(index: Int) -> some View {
        let item = plan.items[index]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { plan.items[index].included },
                    set: { newValue in
                        plan.items[index].included = newValue
                        plan = BatchFolderScanner.restagePlan(plan)
                    }
                ))
                .labelsHidden()
                .disabled(item.format == .unsupported || item.selectedAccount == nil || item.errorMessage != nil)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.fileName).font(.headline)
                        Text(item.format.rawValue)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ShepherdPalette.surface, in: Capsule())
                        if item.isNewAccount && item.selectedAccount != nil {
                            Text("New account")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    let subtitle: String = {
                        if let error = item.errorMessage { return error }
                        if item.accountMatch.needsReview, let assigned = item.selectedAccount {
                            return "Assigned to “\(assigned.name)” (\(assigned.kind.rawValue))"
                        }
                        return item.accountMatch.reason
                    }()
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(item.errorMessage != nil || (item.accountMatch.needsReview && item.selectedAccount == nil) ? Color.orange : ShepherdPalette.secondary)
                }

                Spacer()

                itemMetricsBadge(for: item)
            }

            if item.format != .unsupported {
                HStack(spacing: 10) {
                    Picker("Account", selection: Binding(
                        get: { plan.items[index].selectedAccount?.id },
                        set: { newID in
                            if let newID, let chosen = plan.availableAccounts.first(where: { $0.id == newID }) {
                                plan.items[index].selectedAccount = chosen
                                plan.items[index].included = true
                            } else {
                                plan.items[index].selectedAccount = nil
                                plan.items[index].included = false
                            }
                            plan = BatchFolderScanner.restagePlan(plan)
                        }
                    )) {
                        Text("Choose account…").tag(Optional<UUID>.none)
                        ForEach(plan.availableAccounts) { account in
                            Text("\(account.name) (\(account.kind.rawValue))").tag(Optional(account.id))
                        }
                    }
                    .frame(maxWidth: 320)

                    Button("New account…") {
                        creatingAccountForItemID = item.id
                        newAccountName = ""
                        newAccountKind = suggestedKind(for: item.format)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if creatingAccountForItemID == item.id {
                    newAccountInlineForm(itemIndex: index, format: item.format)
                }

                if let staged = item.stagedTransactions, !staged.conflicts.isEmpty {
                    DisclosureGroup("Resolve \(staged.conflicts.count) conflicting item(s)") {
                        ForEach(staged.conflicts.indices, id: \.self) { cIndex in
                            let conflict = staged.conflicts[cIndex]
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(conflict.reason.label): \(conflict.existing.merchant) · \(conflict.existing.amount.currency) vs \(conflict.incoming.merchant) · \(conflict.incoming.amount.currency)")
                                    .font(.caption)
                                Picker("Resolution", selection: Binding(
                                    get: {
                                        plan.items[index].stagedTransactions?.conflicts[cIndex].resolution ?? .skip
                                    },
                                    set: { resolution in
                                        plan.items[index].stagedTransactions?.conflicts[cIndex].resolution = resolution
                                        plan = BatchFolderScanner.restagePlan(plan)
                                    }
                                )) {
                                    ForEach(ImportConflictResolution.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func itemMetricsBadge(for item: BatchFolderItem) -> some View {
        switch item.format {
        case .bank, .postedActivity, .brokerageTransactions:
            if let staged = item.stagedTransactions {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(staged.newCount) new · \(staged.duplicateCount) dup")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    if staged.conflictCount > 0 {
                        Text("\(staged.conflictCount) conflict(s)")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    } else if staged.newCount == 0 && staged.replacedCount == 0 {
                        Text("Already imported")
                            .font(.caption)
                            .foregroundStyle(ShepherdPalette.secondary)
                    }
                }
            } else {
                Text("Unstaged").font(.caption).foregroundStyle(ShepherdPalette.secondary)
            }
        case .brokeragePositions:
            if let snapshot = item.positionsSnapshot {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(snapshot.positions.count) positions")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    Text(snapshot.total.currency)
                        .font(.caption)
                        .foregroundStyle(ShepherdPalette.secondary)
                }
            }
        case .investmentHistory:
            if let history = item.investmentHistory {
                Text("\(history.trades.count) trades")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            } else {
                Text("Needs positions account")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
            }
        case .unsupported:
            Text("Skipped")
                .font(.caption)
                .foregroundStyle(ShepherdPalette.secondary)
        }
    }

    private func newAccountInlineForm(itemIndex: Int, format: BatchCSVFormat) -> some View {
        let allowedKinds: [AccountKind] = format == .brokeragePositions || format == .investmentHistory
            ? [.brokerage, .retirement]
            : AccountKind.allCases
        return HStack(spacing: 8) {
            TextField("New account name", text: $newAccountName)
                .textFieldStyle(.roundedBorder)
            Picker("Kind", selection: $newAccountKind) {
                ForEach(allowedKinds, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 140)
            Button("Create") {
                let trimmed = newAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let balance = plan.items[itemIndex].positionsSnapshot?.total ?? 0
                let fresh = Account(
                    name: trimmed,
                    institution: format == .postedActivity ? "Credit union" : format.rawValue,
                    kind: allowedKinds.contains(newAccountKind) ? newAccountKind : (allowedKinds.first ?? .checking),
                    balance: balance
                )
                plan.items[itemIndex].selectedAccount = fresh
                plan.items[itemIndex].included = true
                creatingAccountForItemID = nil
                plan = BatchFolderScanner.restagePlan(plan)
            }
            .disabled(newAccountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") { creatingAccountForItemID = nil }
        }
        .padding(8)
        .shepherdPanel(padding: 8)
    }

    private func suggestedKind(for format: BatchCSVFormat) -> AccountKind {
        switch format {
        case .brokeragePositions, .investmentHistory, .brokerageTransactions:
            return .brokerage
        case .postedActivity:
            return .savings
        case .bank, .unsupported:
            return .checking
        }
    }
}
