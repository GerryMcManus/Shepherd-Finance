import SwiftUI
import AppKit
import UniformTypeIdentifiers
struct TransactionsView: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""; @State private var institution = "Bank"; @State private var accountName = ""; @State private var kind: AccountKind = .checking; @State private var showingImport = false; @State private var inboxSelection: URL?
    @State private var existingInstitution: String?
    var filtered: [Transaction] { state.transactions.filter { query.isEmpty || $0.merchant.localizedCaseInsensitiveContains(query) || ($0.category?.localizedCaseInsensitiveContains(query) ?? false) } }
    var body: some View {
        NavigationStack {
            List(filtered) { item in HStack { VStack(alignment: .leading) { Text(item.merchant); Text(item.category ?? "Needs review").font(.caption).foregroundStyle(item.needsReview ? .orange : .secondary) }; Spacer(); Text(item.amount.currency).foregroundStyle(item.amount < 0 ? .red : .primary) } }
                .searchable(text: $query).navigationTitle("Transactions")
                .toolbar { Button("Import CSV\(state.inboxFiles.isEmpty ? "" : " (\(state.inboxFiles.count) in Inbox)")") { state.refreshInbox(); showingImport = true } }
                .sheet(isPresented: $showingImport) { VStack(alignment: .leading, spacing: 16) {
                    Text("Import transactions").font(.title2)
                    Picker("Institution", selection: $institution) { Text("Bank").tag("Bank"); Text("Credit union").tag("Credit union"); Text("Brokerage").tag("Brokerage") }
                    LegacyInstitutionPicker(selection: $existingInstitution, category: institution)
                    TextField("Account name", text: $accountName)
                    Picker("Account type", selection: $kind) { ForEach(AccountKind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    if state.inboxFiles.isEmpty { Text("No CSV files in Inbox.").foregroundStyle(.secondary) }
                    else { Picker("Inbox file", selection: $inboxSelection) { Text("Select a file").tag(Optional<URL>.none); ForEach(state.inboxFiles, id: \.self) { url in Text(url.lastPathComponent).tag(Optional(url)) } } }
                    Button("Show Inbox in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.inbox.folder]) }
                    Text("Review the imported transactions and verify amounts and dates against your statement. Account balances are not updated by imports.").foregroundStyle(.secondary)
                    HStack { Button("Cancel") { showingImport = false }; Spacer(); Button("Choose another CSV…") { chooseFile() }.disabled(accountName.trimmingCharacters(in: .whitespaces).isEmpty); Button("Import Inbox file") { importInbox() }.disabled(inboxSelection == nil || accountName.trimmingCharacters(in: .whitespaces).isEmpty) }
                }.padding().frame(width: 480) }
        }
    }
    private func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { showingImport = false; Task { await state.importCSV(url: url, institution: existingInstitution ?? institution, format: institution, accountName: accountName, kind: kind) } }
    }
    private func importInbox() {
        guard let url = inboxSelection, state.inboxFiles.contains(url) else { state.errorMessage = "The selected Inbox file is no longer available."; return }
        showingImport = false; inboxSelection = nil; Task { await state.importCSV(url: url, institution: existingInstitution ?? institution, format: institution, accountName: accountName, kind: kind) }
    }
}

struct LegacyInstitutionPicker: View {
    @EnvironmentObject var state: AppState
    @Binding var selection: String?
    let category: String

    var body: some View {
        let labels = Set(state.accounts.map(\.institution)).subtracting(ImportFormat.categories)
        if !labels.isEmpty {
            Picker("Local institution", selection: $selection) {
                Text(category).tag(Optional<String>.none)
                ForEach(labels.sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
    }
}
