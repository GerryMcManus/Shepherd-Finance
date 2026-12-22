import SwiftUI
import AppKit

struct SecurityView: View {
    @EnvironmentObject private var state: AppState
    @State private var password = ""
    @State private var confirmation = ""
    @State private var confirmingReset = false
    @State private var resetting = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Security") { EmptyView() }
                MemoryManagerView()
                ChangeHistoryView()
                GmailConnectionView()
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(ShepherdPalette.accent)
                            .font(.title2)
                            .frame(width: 40, height: 40)
                            .background(ShepherdPalette.accent.opacity(0.1), in: Circle())
                        Text("Encrypted key backup").font(.title2.weight(.semibold))
                    }
                    Text("Save this file separately from your Mac and keep its password safe. Recovery requires both the database and its key backup.")
                        .foregroundStyle(ShepherdPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Backup password").font(.headline)
                        SecureField("At least 16 characters", text: $password)
                            .accessibilityLabel("Backup password, at least 16 characters")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Confirm password").font(.headline)
                        SecureField("Repeat your password", text: $confirmation)
                            .accessibilityLabel("Confirm password")
                        if !confirmation.isEmpty && password != confirmation {
                            Text("Passwords don’t match.").foregroundStyle(ShepherdPalette.accent)
                        }
                    }
                    Button { Task { await exportBackup() } } label: {
                        Label("Export encrypted key backup…", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ShepherdActionStyle())
                    .disabled(password != confirmation || password.count < 16)
                }
                .controlSize(.large)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 560, alignment: .leading)
                .shepherdPanel(padding: 24)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                            .font(.title2)
                            .frame(width: 40, height: 40)
                            .background(Color.red.opacity(0.1), in: Circle())
                        Text("Reset ledger data").font(.title2.weight(.semibold))
                    }
                    Text("Clear all accounts, transactions, pending items, holdings, reconciliation records, saved Analyst conversations, reports, goals, memories and change history so you can start over with fresh test imports. Your database encryption key and Gmail connection stay intact.")
                        .foregroundStyle(ShepherdPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        confirmingReset = true
                    } label: {
                        Label(resetting ? "Clearing…" : "Clear accounts & reset database…", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(resetting || (state.accounts.isEmpty && state.transactions.isEmpty && state.holdings.isEmpty && state.pending.isEmpty && state.importBatches.isEmpty))
                }
                .frame(maxWidth: 560, alignment: .leading)
                .shepherdPanel(padding: 24)
            }
            .padding(26)
        }
        .alert("Clear all accounts and reset database?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Clear accounts & reset", role: .destructive) {
                resetting = true
                Task {
                    defer { resetting = false }
                    await state.resetLedgerData()
                }
            }
        } message: {
            Text("This removes all accounts, transactions, holdings, balance observations, transfer reviews, import history, saved Analyst threads, saved reports, goals, memories and change history from your encrypted database. This cannot be undone.")
        }
    }
    @MainActor private func exportBackup() async {
        do {
            try await KeychainManager.shared.authenticate()
            let key = try KeychainManager.shared.databasePassphrase(createIfMissing: false)
            let data = try KeyBackup.encrypt(key, password: password)
            let panel = NSSavePanel(); panel.nameFieldStringValue = "Shepherd-Finance-key-backup.json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: [.atomic, .withoutOverwriting]); password = ""; confirmation = ""; state.notice = "Encrypted key backup saved."
        } catch { state.errorMessage = error.localizedDescription }
    }
}
