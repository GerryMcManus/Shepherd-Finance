import SwiftUI

struct StatementInspector: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let mailbox: String
    var useSender: ((String) -> Void)? = nil
    @State private var query = "newer_than:30d subject:balance"
    @State private var messages: [GmailSummary] = []
    @State private var preview: StatementPreview?
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if preview != nil {
                    Button("Results", systemImage: "chevron.left") { preview = nil; status = "" }
                }
                Text("Account email").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !status.isEmpty {
                Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let preview {
                if let useSender {
                    Button("Use this sender for sync") {
                        let raw = preview.summary.sender
                        useSender(raw.split(separator: "<").last.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: "> ")) ?? raw)
                        dismiss()
                    }
                }
                StatementReview(preview: preview, mailbox: mailbox, busy: $busy, status: $status)
            } else {
                Text("Show up to 10 matching messages in \(mailbox). Open a result to read its text locally.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Gmail search", text: $query).textFieldStyle(.roundedBorder)
                        .onSubmit { search() }
                    Button("Search", action: search).buttonStyle(.borderedProminent)
                    Button("Recent mail") { query = "newer_than:30d"; search() }
                }
                List(messages) { message in
                    Button {
                        load { grant in
                            preview = try await EmailAlertService().inspect(grant, summary: message)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: message.subject).font(.headline)
                                Text(verbatim: message.sender).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(message.date, style: .date)
                            Image(systemName: "chevron.right")
                        }.padding(.vertical, 7).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(22).frame(width: 820, height: 580)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { search() }
    }

    private func search() {
        guard !busy else { return }
        messages = []
        load { grant in
            messages = try await EmailAlertService().summaries(grant, search: query)
            if messages.isEmpty { status = "No results. Try Recent mail or change the search." }
        }
    }

    private func load(_ operation: @escaping @MainActor (GmailGrant) async throws -> Void) {
        busy = true
        status = ""
        Task {
            defer { busy = false }
            do {
                guard state.isUnlocked, let grant = try GmailKeychain.load(), grant.email == mailbox else {
                    throw GmailError("Reconnect the dedicated Gmail account.")
                }
                try await operation(grant)
            } catch is URLError { status = "Cannot reach Google. Check your connection and try again." }
            catch { status = error.localizedDescription }
        }
    }
}

private struct StatementReview: View {
    @EnvironmentObject private var state: AppState
    let preview: StatementPreview
    let mailbox: String
    @Binding var busy: Bool
    @Binding var status: String
    @State private var accountID: UUID?
    @State private var balanceID: Int?
    @State private var directions: [Int: Bool] = [:]
    @State private var verified = false
    @State private var confirm = false

    private var accounts: [Account] {
        state.accounts.filter { $0.isActive && ($0.kind == .checking || $0.kind == .savings) }
    }
    private var account: Account? { accounts.first { $0.id == accountID } }
    private var balance: Decimal? { preview.entries.first { $0.id == balanceID }?.amount }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: preview.summary.subject).font(.headline).lineLimit(2)
            Text(verbatim: preview.summary.sender + " · " + preview.summary.date.formatted()).textSelection(.enabled)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    Text(verbatim: preview.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(width: 345).background(ShepherdPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Apply to", selection: $accountID) {
                        Text("Choose one account").tag(nil as UUID?)
                        ForEach(accounts) { a in Text("\(a.name) · \(a.institution)").tag(Optional(a.id)) }
                    }
                    .onChange(of: accountID) { clearSelection() }
                    if accounts.isEmpty {
                        Text("Add a checking or savings account on the Dashboard first.")
                    } else if let account {
                        Text("Balance   \(account.balance.currency) → \(balance?.currency ?? "unchanged")").font(.headline)
                    }
                    Text("Choose the current balance and dated transactions for one account. Check signs and skip repeated history.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if preview.entries.isEmpty {
                        Text("No amounts recognized in this format. Nothing will be saved.")
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(preview.entries) { entry in
                                    entryView(entry)
                                    Divider()
                                }
                            }
                        }.disabled(account == nil)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Toggle("I checked the sender, account, dates and amounts. Sender authenticity is unverified.", isOn: $verified)
            HStack {
                Text("\(directions.count) pending · \(balance == nil ? "No balance change" : "Update balance")")
                Spacer()
                Button("Review changes…") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!verified || account == nil || (balance == nil && directions.isEmpty))
            }
        }
        .alert("Apply to \(account?.name ?? "account")?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Apply changes", action: apply)
        } message: {
            Text("Balance: \(account?.balance.currency ?? "") → \(balance?.currency ?? "unchanged"). Import \(directions.count) selected transactions as pending and reconcile with existing postings.")
        }
    }

    @ViewBuilder private func entryView(_ entry: StatementPreview.Entry) -> some View {
        Text(verbatim: entry.context).font(.callout).textSelection(.enabled)
        HStack {
            Text(entry.amount.currency).monospacedDigit().bold()
            Spacer()
            if let date = entry.day, !entry.balance, !entry.merchant.isEmpty, entry.amount != 0 {
                Text(date, style: .date).environment(\.timeZone, .gmt).font(.caption)
                Picker("Action", selection: Binding(get: { directions[entry.id] }, set: {
                    directions[entry.id] = $0
                    verified = false
                })) {
                    Text("Skip").tag(nil as Bool?)
                    Text("Money out").tag(Optional(false))
                    Text("Money in").tag(Optional(true))
                }.labelsHidden().frame(width: 120)
            } else {
                Toggle(entry.balance ? "Use balance" : "Use as balance", isOn: Binding(
                    get: { balanceID == entry.id },
                    set: { balanceID = $0 ? entry.id : nil; verified = false }
                ))
            }
        }
    }

    private func clearSelection() {
        balanceID = nil
        directions = [:]
        verified = false
    }

    private func apply() {
        guard let account, verified, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard state.isUnlocked, try GmailKeychain.load()?.email == mailbox else { throw GmailError("Reconnect Gmail.") }
                let items = try preview.entries.compactMap { entry -> PendingTransaction? in
                    guard let incoming = directions[entry.id] else { return nil }
                    return try preview.pending(entry, account: account.id, incoming: incoming)
                }
                let count = try await state.database.applySummary(account: account, balance: balance, summary: preview.summary, items: items)
                await state.refresh()
                status = "Saved to \(account.name). \(count) new transactions, \(items.count - count) duplicates skipped."
                clearSelection()
            } catch { status = error.localizedDescription }
        }
    }
}
