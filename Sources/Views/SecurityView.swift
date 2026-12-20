import SwiftUI
import AppKit

struct SecurityView: View {
    @EnvironmentObject private var state: AppState
    @State private var password = ""
    @State private var confirmation = ""
    var body: some View {
        Form {
            Text("Encrypted key backup").font(.title2)
            Text("Save this backup separately from your Mac and remember its password. Both the database and the key backup are needed for recovery.")
            SecureField("Backup password (at least 16 characters)", text: $password)
            SecureField("Confirm password", text: $confirmation)
            Button("Export encrypted key backup…") { Task { await exportBackup() } }.disabled(password != confirmation || password.count < 16)
        }.padding().frame(maxWidth: 600)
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
