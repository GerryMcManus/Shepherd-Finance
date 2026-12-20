import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PortfolioView: View {
    @EnvironmentObject var state: AppState
    @State private var snapshots: [BrokeragePositionsSnapshot] = []
    @State private var existingInstitution: String?
    @State private var selected = ""
    @State private var accountName = ""
    @State private var kind: AccountKind = .brokerage
    @State private var showingPreview = false
    @State private var confirmComplete = false
    private var snapshot: BrokeragePositionsSnapshot? { snapshots.first { $0.id == selected } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Portfolio") {
                if !state.holdings.isEmpty { importButton }
            }
            if state.holdings.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.outlook, title: "Add your holdings",
                                  detail: "Choose a complete positions CSV from your brokerage. You’ll review the snapshot before importing it.") {
                    importButton
                }
            } else {
                holdingsTable
            }
        }
        .padding(26)
        .sheet(isPresented: $showingPreview) { reviewSheet }
    }

    private var importButton: some View {
        Button(action: chooseFile) {
            Label("Import Brokerage Positions…", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ShepherdActionStyle())
    }

    private var holdingsTable: some View {
        Table(state.holdings) {
            TableColumn("Holding") { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.symbol).fontWeight(.semibold)
                    Text(item.name).font(.subheadline).foregroundStyle(ShepherdPalette.secondary)
                        .lineLimit(1).help(item.name)
                }
                .padding(.vertical, 7)
            }
            TableColumn("Account") { item in
                Text(state.accounts.first { $0.id == item.accountID }?.name ?? "Unknown account")
                    .lineLimit(1)
            }
            TableColumn("Quantity") { item in
                Text(item.quantity.map { "\($0.formatted()) shares" } ?? "Quantity unavailable")
                    .foregroundStyle(ShepherdPalette.secondary)
                    .monospacedDigit()
            }
            .width(min: 120, ideal: 155)
            TableColumn("Value") { item in
                Text((item.currentValue ?? ((item.marketPrice ?? 0) * (item.quantity ?? 0))).currency)
                    .monospacedDigit().fontWeight(.medium)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .width(min: 110, ideal: 140)
        }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .shepherdPanel(padding: 8)
    }

    private var reviewSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review brokerage positions").font(.title2.weight(.semibold))
            Picker("Brokerage account", selection: $selected) {
                ForEach(snapshots) { Text($0.label).tag($0.id) }
            }
            .onChange(of: selected) { _, newValue in
                accountName = snapshots.first { $0.id == newValue }?.name ?? ""
                confirmComplete = false
            }
            LegacyInstitutionPicker(selection: $existingInstitution, category: "Brokerage")
            TextField("Local account name", text: $accountName)
            Picker("Account type", selection: $kind) {
                Text("Brokerage").tag(AccountKind.brokerage)
                Text("Retirement").tag(AccountKind.retirement)
            }
            if let snapshot {
                Text("\(snapshot.positions.count) positions · exported value \(snapshot.total.currency)")
                    .font(.headline).monospacedDigit()
                List(snapshot.positions.indices, id: \.self) { i in
                    let position = snapshot.positions[i]
                    HStack {
                        Text(position.symbol).fontWeight(.medium)
                        Text(position.name).lineLimit(1)
                        Spacer()
                        Text(position.value.currency).monospacedDigit()
                    }
                }
                .frame(height: 170)
            }
            Text("This replaces the holdings for the selected local account and sets its balance to the sum shown above. A filtered or incomplete export can produce a balance that differs from your brokerage balance. Only USD positions are supported.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("I have checked this is the complete positions export for this account", isOn: $confirmComplete)
            HStack {
                Button("Cancel") { showingPreview = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Import snapshot") { applySnapshot() }
                    .disabled(!confirmComplete || accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || snapshot == nil)
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    private func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.allowsMultipleSelection = false; panel.directoryURL = state.inbox.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            snapshots = try BrokeragePositionsParser.parse(url); selected = snapshots.first?.id ?? ""; accountName = snapshots.first?.name ?? ""; confirmComplete = false; showingPreview = true
        } catch { state.errorMessage = error.localizedDescription }
    }
    private func applySnapshot() {
        guard let snapshot else { return }
        Task { do { try await state.importPositions(snapshot, institution: existingInstitution ?? "Brokerage", accountName: accountName, kind: kind); showingPreview = false } catch { state.errorMessage = error.localizedDescription } }
    }
}
