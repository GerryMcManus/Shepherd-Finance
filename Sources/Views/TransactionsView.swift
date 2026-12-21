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
                    let pendingTransfers = state.transferCandidates.filter { $0.status == .pendingReview }.count
                    Button(pendingTransfers > 0 ? "Reconcile (\(pendingTransfers))" : "Reconcile") {
                        showingReconciliation = true
                    }
                    Button("Pending (\(state.pending.count))") { showingPending = true }
                }
                if !state.transactions.isEmpty { importButton }
            }
            if state.transactions.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.statements, title: "Import your first statement",
                                  detail: "Choose a bank or brokerage CSV from your Mac or your Inbox.") {
                    importButton
                }
            } else {
                let results = filtered
                HStack {
                    searchField
                    Spacer()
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
        .sheet(isPresented: $syncSetup) { TransactionSyncView() }
        .sheet(isPresented: $showingPending) { PendingView() }
        .sheet(isPresented: $showingReconciliation) { ReconciliationView() }
        .sheet(isPresented: $showingImport) { importSheet }
        .sheet(item: $state.stagedImport) { staged in
            StagedImportReviewSheet(staged: staged)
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
        Table(results) {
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
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .shepherdPanel(padding: 8)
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
