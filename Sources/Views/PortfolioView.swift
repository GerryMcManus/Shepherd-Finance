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
        NavigationStack {
            List(state.holdings) { item in
                HStack {
                    VStack(alignment: .leading) { Text(item.symbol).bold(); Text(item.name).foregroundStyle(.secondary); Text(state.accounts.first { $0.id == item.accountID }?.name ?? "Unknown account").font(.caption).foregroundStyle(.secondary) }
                    Spacer(); Text(item.quantity.map { "\($0.formatted()) shares" } ?? "Quantity unavailable").foregroundStyle(.secondary)
                    Text((item.currentValue ?? ((item.marketPrice ?? 0) * (item.quantity ?? 0))).currency).frame(width: 120, alignment: .trailing)
                }
            }
            .navigationTitle("Portfolio")
            .toolbar { Button("Import Brokerage Positions…") { chooseFile() } }
            .overlay { if state.holdings.isEmpty { ContentUnavailableView("No holdings", systemImage: "chart.pie", description: Text("Use Import Brokerage Positions to add a snapshot.")) } }
            .sheet(isPresented: $showingPreview) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Review Brokerage positions").font(.title2)
                    Picker("Brokerage account", selection: $selected) { ForEach(snapshots) { Text($0.label).tag($0.id) } }
                        .onChange(of: selected) { _, newValue in accountName = snapshots.first { $0.id == newValue }?.name ?? ""; confirmComplete = false }
                    LegacyInstitutionPicker(selection: $existingInstitution, category: "Brokerage")
                    TextField("Local account name", text: $accountName)
                    Picker("Account type", selection: $kind) { Text("Brokerage").tag(AccountKind.brokerage); Text("Retirement").tag(AccountKind.retirement) }
                    if let snapshot {
                        Text("\(snapshot.positions.count) positions · exported value \(snapshot.total.currency)").bold()
                        List(snapshot.positions.indices, id: \.self) { i in let position = snapshot.positions[i]; HStack { Text(position.symbol); Text(position.name).lineLimit(1); Spacer(); Text(position.value.currency) } }.frame(height: 170)
                    }
                    Text("This replaces the holdings for the selected local account and sets its balance to the sum shown above. A filtered or incomplete export produces an incomplete balance; it may differ from Brokerage's account balance. Only USD positions are supported.").foregroundStyle(.secondary)
                    Toggle("I have checked this is the complete positions export for this account", isOn: $confirmComplete)
                    HStack { Button("Cancel") { showingPreview = false }; Spacer(); Button("Import snapshot") { applySnapshot() }.disabled(!confirmComplete || accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || snapshot == nil) }
                }.padding().frame(width: 620)
            }
        }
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
