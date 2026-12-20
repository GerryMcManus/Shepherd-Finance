import SwiftUI
import AppKit

struct SecurityView: View {
    @EnvironmentObject private var state: AppState
    @State private var password = ""
    @State private var confirmation = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Security") { EmptyView() }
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
            }
            .padding(26)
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
