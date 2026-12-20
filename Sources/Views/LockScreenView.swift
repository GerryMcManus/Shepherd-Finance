import SwiftUI
import AppKit
struct LockScreenView: View {
    @EnvironmentObject var state: AppState
    @State private var showingRecovery = false
    @State private var password = ""
    @State private var unlocking = false

    var body: some View {
        VStack(spacing: 16) {
            ShepherdMark(size: 166)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
            VStack(spacing: 8) {
                Text("Shepherd Finance")
                    .font(.system(size: 34, weight: .semibold, design: .serif))
                Text("Use Touch ID or your Mac password to continue.")
                    .foregroundStyle(.secondary)
            }
            Button {
                unlocking = true
                Task {
                    defer { unlocking = false }
                    await state.unlock()
                }
            } label: {
                Label(unlocking ? "Unlocking…" : "Unlock", systemImage: "lock.open")
                    .frame(width: 184)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 10)
            Button("Recover database key…") { showingRecovery = true }
                .buttonStyle(.link)
        }
        .disabled(unlocking)
        .frame(width: 460, height: 450)
        .background {
            LinearGradient(colors: [.orange.opacity(0.12), .clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showingRecovery) {
            VStack(alignment: .leading, spacing: 15) {
                Text("Recover database key").font(.title2)
                Text("Restore the encrypted database to this Mac first. Recovery only adds a missing Keychain key; it never replaces an existing key.")
                SecureField("Backup password", text: $password)
                HStack { Button("Cancel") { showingRecovery = false; password = "" }; Spacer(); Button("Choose key backup…") { Task { await recover() } }.disabled(password.isEmpty) }
            }.padding().frame(width: 480)
        }
    }
    @MainActor private func recover() async {
        do {
            let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let data = try Data(contentsOf: url); let key = try KeyBackup.decrypt(data, password: password)
            try await KeychainManager.shared.authenticate()
            try await state.database.validateRecoveryKey(key)
            try KeychainManager.shared.storeNewKey(key)
            password = ""; showingRecovery = false; state.notice = "Key recovered. You can now unlock your database."
        } catch { state.errorMessage = error.localizedDescription }
    }
}
