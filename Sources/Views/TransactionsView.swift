import SwiftUI

struct TransactionsView: View {
    @EnvironmentObject private var state: AppState
    @Binding var query: String
    @FocusState private var searching: Bool
    @State private var syncSetup = false
    @State private var showingPending = false
    @State private var showingReconciliation = false
    @State private var showingReview = false
    @State private var importing: ImportRequest?
    @State private var selected = Set<UUID>()
    @State private var categorizing: CategoryEdit?

    private var filtered: [Transaction] {
        guard !query.isEmpty else { return state.transactions }
        return state.transactions.filter {
            $0.merchant.localizedCaseInsensitiveContains(query)
            || state.categoryLabel($0).localizedCaseInsensitiveContains(query)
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
                    importButton
                }
            }
            if state.transactions.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.statements, title: "Import your first statement",
                                  detail: "Drop CSV files or a whole folder here, or choose them. You check everything before it is saved.") {
                    importButton
                }
            } else {
                if !state.needsCategory.isEmpty {
                    let count = state.needsCategory.count
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(count) transaction\(count == 1 ? " needs" : "s need") a category").fontWeight(.semibold)
                            Text("Shepherd suggests categories with the AI model on this Mac. You check them before anything changes.")
                                .font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Review categories…") { showingReview = true }.buttonStyle(ShepherdActionStyle())
                    }
                    .shepherdPanel(padding: 14)
                }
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
        .sheet(isPresented: $showingReview) { CategoryReviewView(review: state.categoryReview) }
        .sheet(isPresented: $syncSetup) { TransactionSyncView() }
        .sheet(isPresented: $showingPending) { PendingView() }
        .sheet(isPresented: $showingReconciliation) { ReconciliationView() }
        .sheet(item: $importing) { ImportView(request: $0) }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            importing = ImportRequest(urls: urls)
            return true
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
                if item.category == nil, state.needsCategory.contains(item.id) {
                    Button("Needs review") { categorizing = CategoryEdit(transactionIDs: [item.id]) }
                        .buttonStyle(.plain).foregroundStyle(ShepherdPalette.accent)
                        .help("Choose a category")
                } else {
                    Text(state.categoryLabel(item))
                        .foregroundStyle(state.needsCategory.contains(item.id) ? ShepherdPalette.accent : ShepherdPalette.secondary)
                        .lineLimit(1)
                }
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
            Button("Review categories…") { showingReview = true }
        }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .shepherdPanel(padding: 8)
    }

    private var importButton: some View {
        Button {
            state.refreshInbox()
            importing = ImportRequest(urls: [])
        } label: {
            let suffix = state.inboxFiles.isEmpty ? "" : " (\(state.inboxFiles.count) in Inbox)"
            Label("Import…\(suffix)", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ShepherdActionStyle())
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
