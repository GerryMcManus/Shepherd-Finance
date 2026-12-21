import SwiftUI

struct TransactionSyncView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var rules = SyncRules()
    @State private var result = ""
    @State private var mailbox = ""
    @State private var inspect = false
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Transaction sync").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Only Sync Now checks the last 30 days. Recognized transactions enter Pending and reconcile with posted rows. Balances stay manual.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Checking and savings").font(.headline)
                    Spacer()
                    Button("Inspect email…") { inspect = true }
                }
                Picker("Single-account alerts", selection: $rules.creditUnion) {
                    Text("Off").tag(nil as UUID?)
                    ForEach(state.accounts.filter { $0.isActive && [.checking, .savings].contains($0.kind) }) { account in
                        Text(account.name + " · " + account.institution).tag(Optional(account.id))
                    }
                }
                if rules.creditUnion != nil {
                    TextField("Exact sender email address", text: $rules.sender)
                    TextField("Unique account label in the message, e.g. Checking **1234", text: $rules.marker)
                    Text("Use a label specific to one account. Keep combined summaries in the manual inspector. Only dated rows with clear directions import.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                Text("Card purchases").font(.headline)
                Picker("Credit card", selection: $rules.cardAccount) {
                    Text("Off").tag(nil as UUID?)
                    ForEach(state.accounts.filter { $0.isActive && $0.kind == .creditCard }) { account in
                        Text(account.name + " · " + account.institution).tag(Optional(account.id))
                    }
                }
                if rules.cardAccount != nil {
                    TextField("Sender domain including its subdomains (cards.example)", text: Binding(
                        get: { rules.cardDomain ?? "" }, set: { rules.cardDomain = $0 }))
                    TextField("Last four digits only", text: $rules.lastFour)
                }
                if !state.accounts.contains(where: { $0.kind == .creditCard && $0.isActive }) {
                    Text("To add a card, use Set balance… on the dashboard or import its CSV under Transactions.").font(.callout)
                }
            }.disabled(!loaded || state.syncingMail)
            .textFieldStyle(.roundedBorder).shepherdPanel()
            if !result.isEmpty { Text(result).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if state.syncingMail { ProgressView().controlSize(.small) }
                Spacer()
                Button("Save settings") { save(sync: false) }
                Button("Save & Sync Now") { save(sync: true) }.buttonStyle(.borderedProminent)
                    .disabled(rules.creditUnion == nil && rules.cardAccount == nil)
            }.disabled(!loaded || state.syncingMail)
        }
        .padding(24).frame(width: 570)
        .interactiveDismissDisabled(state.syncingMail)
        .sheet(isPresented: $inspect) {
            StatementInspector(mailbox: mailbox) { sender in rules.sender = sender }
        }
        .onAppear {
            guard !loaded else { return }
            do {
                guard let grant = try GmailKeychain.load() else {
                    throw GmailError("Connect Gmail under Security first.")
                }
                mailbox = grant.email
                rules = grant.rules ?? SyncRules()
                loaded = true
            } catch { result = error.localizedDescription }
        }
    }

    private func save(sync: Bool) {
        do {
            guard state.isUnlocked, var grant = try GmailKeychain.load(), grant.email == mailbox else {
                throw GmailError("Reconnect your Gmail account.")
            }
            rules.sender = rules.sender.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            rules.cardDomain = rules.cardDomain?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            rules.marker = rules.marker.trimmingCharacters(in: .whitespacesAndNewlines)
            if rules.creditUnion == nil { rules.sender = ""; rules.marker = "" }
            if rules.cardAccount == nil { rules.lastFour = ""; rules.cardDomain = nil }
            if rules.creditUnion == nil && rules.cardAccount == nil {
                grant.rules = nil
            } else {
                try rules.validate(accounts: state.accounts)
                grant.rules = rules
            }
            try GmailKeychain.save(grant)
            result = "Settings saved to Keychain."
            if sync {
                result = "Checking Gmail…"
                Task { result = await state.syncTransactions() }
            }
        } catch { result = error.localizedDescription }
    }
}
