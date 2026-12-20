import SwiftUI
import UniformTypeIdentifiers

struct GmailConnectionView: View {
    @EnvironmentObject private var state: AppState
    @State private var address = ""
    @State private var saved: String?
    @State private var signIn: GmailSignIn?
    @State private var working = false
    @State private var status = ""
    @State private var configureSync = false
    @State private var inspecting = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Gmail · Read only", systemImage: "envelope.badge.shield.half.filled")
                .font(.title2.weight(.semibold))
            Text("Google grants read access to the entire selected mailbox. Use your dedicated alert account. Search and preview alerts on demand. Only Sync Now imports matching transactions. Balance changes require review.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let saved {
                Text(saved).font(.headline).textSelection(.enabled)
                Button("Set up transaction sync…", systemImage: "arrow.triangle.2.circlepath") { configureSync = true }
                    .disabled(working || state.syncingMail)
                    .sheet(isPresented: $configureSync) { TransactionSyncView() }
                Button("Inspect account email…", systemImage: "envelope.open") { inspecting = true }
                    .buttonStyle(ShepherdActionStyle()).disabled(working)
                    .sheet(isPresented: $inspecting) { StatementInspector(mailbox: saved) }
                HStack {
                    Button("Check connection") {
                        perform {
                            guard let grant = try GmailKeychain.load() else { throw GmailError("Reconnect Gmail.") }
                            try await EmailAlertService().check(grant)
                            status = "Verified \(grant.email) with Google."
                        }
                    }
                    Button("Reconnect…") { connect(saved) }
                    Button("Disconnect…", role: .destructive) { confirm = true }
                }.disabled(working)
            } else {
                TextField("Dedicated Gmail address", text: $address).textFieldStyle(.roundedBorder)
                    .disabled(working)
                Button("Choose Desktop app JSON and connect…", systemImage: "person.badge.key") {
                    connect(address.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .buttonStyle(ShepherdActionStyle())
                .disabled(working || !address.contains("@"))
                DisclosureGroup("Set up Google access") {
                    VStack(alignment: .leading, spacing: 8) {
                        Link("1. Create a Google Cloud project", destination: URL(string: "https://console.cloud.google.com/projectcreate")!)
                        Link("2. Enable Gmail API in that project", destination: URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!)
                        Link("3. Configure Branding and select External", destination: URL(string: "https://console.cloud.google.com/auth/branding")!)
                        Link("4. Add your dedicated Gmail as a test user", destination: URL(string: "https://console.cloud.google.com/auth/audience")!)
                        Link("5. Add only gmail.readonly under Data Access", destination: URL(string: "https://console.cloud.google.com/auth/scopes")!)
                        Link("6. Create a Desktop app client and download JSON", destination: URL(string: "https://console.cloud.google.com/auth/clients")!)
                        Text("In Google’s Testing mode you may need to reconnect every seven days.")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
            }
            if working {
                HStack {
                    ProgressView().controlSize(.small)
                    if let signIn { Button("Cancel sign-in") { signIn.cancel() } }
                }
            }
            if !status.isEmpty { Text(status).fixedSize(horizontal: false, vertical: true) }
            Link("Manage access at Google", destination: URL(string: "https://myaccount.google.com/connections")!)
        }
        .controlSize(.large)
        .frame(maxWidth: 560, alignment: .leading)
        .shepherdPanel(padding: 24)
        .onAppear {
            do {
                saved = try GmailKeychain.load()?.email
                if saved != nil { status = "Saved on this Mac. Check the connection to verify access." }
            } catch { status = error.localizedDescription }
        }
        .onDisappear { signIn?.cancel() }
        .alert("Disconnect Gmail?", isPresented: $confirm) {
            Button("Disconnect", role: .destructive) {
                perform {
                    let grant = try GmailKeychain.load()
                    try GmailKeychain.remove()
                    saved = nil
                    address = ""
                    if let grant {
                        do { try await EmailAlertService().revoke(grant) }
                        catch {
                            status = "Removed from this Mac. Revoke access separately using Manage access at Google."
                            return
                        }
                    }
                    status = "Disconnected."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove the local credentials and request revocation for this Google project. Your ledger will stay unchanged.")
        }
    }

    private func connect(_ email: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the Desktop app JSON you downloaded from Google."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        perform {
            let client = try GmailClient.parse(Data(contentsOf: file))
            let auth = try GmailAuthorization()
            let browser = GmailSignIn()
            signIn = browser
            status = "Finish sign-in in your browser using \(email)."
            let (code, redirect) = try await browser.run(auth, client: client, email: email)
            signIn = nil
            status = "Verifying the selected account…"
            var grant = try await EmailAlertService().exchange(client: client, code: code, redirect: redirect,
                                                                verifier: auth.verifier, expected: email)
            guard state.isUnlocked else { throw DatabaseError.locked }
            if let previous = try GmailKeychain.load(), previous.email == grant.email { grant.rules = previous.rules }
            try GmailKeychain.save(grant)
            saved = grant.email
            status = "Connected and verified."
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !working, state.isUnlocked else { return }
        working = true
        status = ""
        Task {
            defer { working = false; signIn = nil }
            do { try await operation() }
            catch is CancellationError { status = "Sign-in cancelled." }
            catch is URLError { status = "Could not contact Google. Check your connection and retry." }
            catch { status = error.localizedDescription }
        }
    }
}
