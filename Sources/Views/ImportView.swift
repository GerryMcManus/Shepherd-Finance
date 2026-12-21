import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Files to load as the import screen opens. Empty when the user has yet to choose any.
struct ImportRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The one way to import: add files or folders, check them together, then save once.
struct ImportView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let request: ImportRequest
    @State var plan: BatchFolderImportPlan?
    @State private var working = false
    @State private var dropping = false
    @State private var problem: String?
    @State private var editing: AccountEdit?

    private struct AccountEdit {
        let itemID: UUID
        var renaming: UUID?
        var name = ""
        var kind = AccountKind.checking
    }

    private enum AccountChoice: Hashable { case none, new, account(UUID) }

    private var items: [BatchFolderItem] { plan?.items ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(items.isEmpty ? "Import statements" : "Check your import").font(.title2.weight(.semibold))
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if !items.isEmpty { Button("Add more…") { choose() } }
            }
            if items.isEmpty { emptyState } else { review }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(ShepherdPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .disabled(working)
        .padding(24)
        .frame(width: 740)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !working else { return false }
            add(urls)
            return true
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).stroke(ShepherdPalette.accent, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .onAppear { if !request.urls.isEmpty, plan == nil { add(request.urls) } }
        .onDisappear { state.endImport() }
    }

    // MARK: Adding files

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 34)).foregroundStyle(ShepherdPalette.secondary)
            Text("Drop CSV files or a folder here").font(.headline)
            Text("Shepherd works out each file’s format and account. Nothing is saved until you check it.")
                .foregroundStyle(ShepherdPalette.secondary)
            Button("Choose files or folder…") { choose() }.buttonStyle(ShepherdActionStyle())
            HStack {
                if !state.inboxFiles.isEmpty {
                    Button("Add \(state.inboxFiles.count) from Inbox") { add(state.inboxFiles) }
                }
                Button("Show Inbox in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.inbox.folder]) }
            }
            .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, minHeight: 250)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ShepherdPalette.rule, style: StrokeStyle(lineWidth: 1.5, dash: [6])))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText, .folder]
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                let updated = try await state.planImport(adding: urls, to: plan)
                if updated.items.isEmpty { problem = "No CSV or TSV files found there." } else { plan = updated }
            } catch { problem = error.localizedDescription }
        }
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    row(item).shepherdPanel(padding: 14)
                }
            }
        }
        .frame(height: 400)
        if let plan, plan.conflictCount > 0 {
            HStack {
                Text("\(plan.conflictCount) row(s) look like transactions you already have.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Picker("For all of them", selection: Binding(
                    get: { plan.sharedResolution },
                    set: { if let choice = $0 { self.plan?.resolveAllConflicts(choice) } }
                )) {
                    if plan.sharedResolution == nil { Text("Mixed").tag(Optional<ImportConflictResolution>.none) }
                    ForEach(ImportConflictResolution.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                .fixedSize()
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if let plan, !plan.items.isEmpty {
                let ready = plan.readyCount
                if plan.needsAttentionCount > 0 {
                    Text("\(plan.needsAttentionCount) file(s) need an account and won’t be imported")
                        .font(.callout).foregroundStyle(ShepherdPalette.accent)
                }
                Button(ready == 1 ? "Import 1 file" : "Import \(ready) files") { commit(plan) }
                    .buttonStyle(ShepherdActionStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(ready == 0 || editing != nil)
            }
        }
    }

    private func commit(_ plan: BatchFolderImportPlan) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                try await state.commitImport(plan)
                dismiss()
            } catch { problem = "Nothing was imported. \(error.localizedDescription)" }
        }
    }

    private func update(_ id: UUID, _ change: (inout BatchFolderItem) -> Void) {
        guard var updated = plan, let index = updated.items.firstIndex(where: { $0.id == id }) else { return }
        change(&updated.items[index])
        plan = BatchFolderScanner.restagePlan(updated)
    }

    // MARK: One file

    @ViewBuilder private func row(_ item: BatchFolderItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Toggle("Import \(item.fileName)", isOn: Binding(
                    get: { item.included },
                    set: { included in update(item.id) { $0.included = included } }
                ))
                .labelsHidden()
                .disabled(item.selectedAccount == nil || item.errorMessage != nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName).font(.headline).lineLimit(1).truncationMode(.middle).help(item.fileName)
                    Text(summary(item)).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                }
                Spacer()
                Text(result(item)).font(.callout.weight(.medium)).monospacedDigit()
                    .foregroundStyle(item.canCommit ? Color.primary : ShepherdPalette.secondary)
            }
            if let error = item.errorMessage {
                Text(error).font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            if item.format != .unsupported { accountRow(item) }
            if let editing, editing.itemID == item.id { accountForm(item) }
            else if let account = item.selectedAccount, plan?.asksForBalance(item) == true { balanceRow(account) }
            if item.chargesLookReversed {
                HStack {
                    Text("Most rows here look like money in. If they are purchases, reverse the amounts.")
                        .font(.callout).foregroundStyle(ShepherdPalette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reverse amounts") { reverse(item) }.controlSize(.small)
                }
            }
            if item.format != .brokeragePositions && item.format != .investmentHistory {
                ImportFileDetails(item: item) { conflict, resolution in
                    update(item.id) { $0.stagedTransactions?.conflicts[conflict].resolution = resolution }
                } apply: { settings, format in
                    guard let plan else { return }
                    self.plan = try BatchFolderScanner.applySettings(settings, format: format, toItem: item.id, in: plan)
                }
            }
        }
    }

    private func reverse(_ item: BatchFolderItem) {
        guard let plan else { return }
        var settings = item.bankSettings ?? BankCSVParser()
        settings.reverseSign = true
        do { self.plan = try BatchFolderScanner.applySettings(settings, format: .bank, toItem: item.id, in: plan) }
        catch { problem = error.localizedDescription }
    }

    private func summary(_ item: BatchFolderItem) -> String {
        guard let range = item.stagedTransactions?.dateRange else { return item.format.rawValue }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        style.timeZone = .gmt
        return "\(item.format.rawValue) · \(range.lowerBound.formatted(style)) – \(range.upperBound.formatted(style))"
    }

    private func result(_ item: BatchFolderItem) -> String {
        if item.format == .unsupported { return "Can’t read" }
        if let snapshot = item.positionsSnapshot { return "\(snapshot.positions.count) positions · \(snapshot.total.currency)" }
        if let history = item.investmentHistory { return "\(history.trades.count) trades" }
        guard let staged = item.stagedTransactions else { return item.selectedAccount == nil ? "Needs an account" : "" }
        if staged.parsedCount == 0 { return "No transactions" }
        if staged.newCount == 0 && staged.replacedCount == 0 { return "Already imported" }
        var parts = ["\(staged.newCount) new"]
        if staged.replacedCount > 0 { parts.append("\(staged.replacedCount) replaced") }
        if staged.skippedCount > 0 { parts.append("\(staged.skippedCount) skipped") }
        return parts.joined(separator: " · ")
    }

    // MARK: Accounts

    private func kindName(_ kind: AccountKind) -> String {
        kind == .creditCard ? "credit card" : kind.rawValue
    }

    private func isInvestment(_ item: BatchFolderItem) -> Bool {
        item.format == .brokeragePositions || item.format == .investmentHistory
    }

    private func accountRow(_ item: BatchFolderItem) -> some View {
        HStack(spacing: 10) {
            Picker("Account", selection: Binding(
                get: { item.selectedAccount.map { AccountChoice.account($0.id) } ?? .none },
                set: { choice in
                    switch choice {
                    case .none:
                        editing = nil
                        update(item.id) { $0.selectedAccount = nil }
                    case .new:
                        editing = AccountEdit(itemID: item.id, kind: isInvestment(item) ? .brokerage : .checking)
                    case .account(let id):
                        editing = nil
                        let chosen = plan?.availableAccounts.first { $0.id == id }
                        update(item.id) { $0.selectedAccount = chosen; $0.included = chosen != nil && $0.errorMessage == nil }
                    }
                }
            )) {
                Text("Choose account…").tag(AccountChoice.none)
                ForEach((plan?.availableAccounts ?? []).filter { !isInvestment(item) || [.brokerage, .retirement].contains($0.kind) }) {
                    Text($0.name).tag(AccountChoice.account($0.id))
                }
                Divider()
                Text("New account…").tag(AccountChoice.new)
            }
            .frame(maxWidth: 300)
            if let account = item.selectedAccount, item.isNewAccount {
                Text("New \(kindName(account.kind)) account").font(.caption).foregroundStyle(ShepherdPalette.secondary)
                Button("Edit…") {
                    editing = AccountEdit(itemID: item.id, renaming: account.id, name: account.name, kind: account.kind)
                }
                .controlSize(.small)
            } else if item.selectedAccount == nil || item.selectedAccount?.id == item.accountMatch.account?.id {
                Text(item.accountMatch.reason).font(.caption)
                    .foregroundStyle(item.selectedAccount == nil ? ShepherdPalette.accent : ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func balanceRow(_ account: Account) -> some View {
        let prompt = account.kind.isDebt ? "Amount owed today" : "Balance today"
        return HStack(spacing: 10) {
            Text(prompt)
            TextField("Optional", text: Binding(
                get: { plan?.balanceEntries[account.id] ?? "" }, set: { plan?.balanceEntries[account.id] = $0 }
            ))
            .textFieldStyle(.roundedBorder).frame(width: 130)
            .accessibilityLabel("\(prompt) for \(account.name)")
            Text(account.kind.isDebt ? "Without it, net worth leaves out this debt." : "Without it, net worth counts this account as $0.")
                .font(.caption).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func accountForm(_ item: BatchFolderItem) -> some View {
        let name = (editing?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = (plan?.availableAccounts ?? []).contains {
            $0.id != editing?.renaming && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        // An account that also holds positions or trades in this import must stay an investment account.
        let investment = isInvestment(item) || items.contains {
            isInvestment($0) && editing?.renaming != nil && $0.selectedAccount?.id == editing?.renaming
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Account name", text: Binding(get: { editing?.name ?? "" }, set: { editing?.name = $0 }))
                    .textFieldStyle(.roundedBorder)
                Picker("Type", selection: Binding(get: { editing?.kind ?? .checking }, set: { editing?.kind = $0 })) {
                    ForEach(investment ? [.brokerage, .retirement] : AccountKind.allCases, id: \.self) { Text(kindName($0).capitalized).tag($0) }
                }
                .fixedSize()
                Button("Cancel") { editing = nil }
                Button("Save") { saveAccount(item, name: name) }.disabled(name.isEmpty || taken)
            }
            if taken { Text("An account with that name already exists. Choose it from the list instead.").font(.caption) }
        }
    }

    private func saveAccount(_ item: BatchFolderItem, name: String) {
        guard let edit = editing else { return }
        editing = nil
        if let id = edit.renaming {
            plan?.updateNewAccount(id: id, name: name, kind: edit.kind)
        } else {
            let account = Account(
                name: name,
                institution: item.format == .postedActivity ? "Credit union" : item.format == .bank ? "Bank" : "Brokerage",
                kind: edit.kind,
                balance: item.positionsSnapshot?.total ?? 0
            )
            update(item.id) { $0.selectedAccount = account; $0.included = $0.errorMessage == nil }
        }
    }
}

/// What was read from one file, plus the settings for reading it differently.
private struct ImportFileDetails: View {
    let item: BatchFolderItem
    let resolve: (Int, ImportConflictResolution) -> Void
    let apply: (BankCSVParser, BatchCSVFormat) throws -> Void
    @State private var settings: BankCSVParser
    @State private var format: BatchCSVFormat
    @State private var problem: String?
    @State private var expanded = false

    init(item: BatchFolderItem, resolve: @escaping (Int, ImportConflictResolution) -> Void,
         apply: @escaping (BankCSVParser, BatchCSVFormat) throws -> Void) {
        self.item = item
        self.resolve = resolve
        self.apply = apply
        _settings = State(initialValue: item.bankSettings ?? BankCSVParser())
        _format = State(initialValue: item.format == .unsupported ? .bank : item.format)
    }

    var body: some View {
        DisclosureGroup(item.format == .unsupported ? "Set columns by hand" : "Details", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let staged = item.stagedTransactions { rows(staged) }
                Divider()
                settingsForm
            }
            .padding(.top, 8)
        }
        .font(.callout)
        .onChange(of: item.bankSettings) { _, new in settings = new ?? BankCSVParser() }
    }

    @ViewBuilder private func rows(_ staged: StagedTransactionImport) -> some View {
        let all = item.parsedRows
        let moneyIn = all.filter { $0.amount > 0 }.reduce(Decimal.zero) { $0 + $1.amount }
        let moneyOut = all.filter { $0.amount < 0 }.reduce(Decimal.zero) { $0 - $1.amount }
        Text("\(staged.parsedCount) rows read · \(staged.duplicateCount) exact duplicates · Money in \(moneyIn.currency) · Money out \(moneyOut.currency)")
        Text("\(staged.signInterpretation) \(staged.balanceEffect)")
            .font(.caption).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(staged.newTransactions.prefix(5)) { line($0) }
        if staged.newTransactions.count > 5 {
            Text("and \(staged.newTransactions.count - 5) more").foregroundStyle(ShepherdPalette.secondary)
        }
        if !staged.conflicts.isEmpty {
            Text("Rows you may already have").fontWeight(.semibold)
            ForEach(staged.conflicts.indices, id: \.self) { index in
                let conflict = staged.conflicts[index]
                line(conflict.incoming)
                if conflict.reason == .sameSourceDifferentContent {
                    HStack {
                        Text("Now saved as").foregroundStyle(ShepherdPalette.secondary)
                        line(conflict.existing)
                    }
                }
                Picker(conflict.reason.label, selection: Binding(get: { conflict.resolution }, set: { resolve(index, $0) })) {
                    ForEach(ImportConflictResolution.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .font(.caption)
            }
        }
    }

    private func line(_ row: Transaction) -> some View {
        HStack {
            Text(row.postedAt, format: .dateTime.month(.abbreviated).day().year())
                .environment(\.timeZone, .gmt)
                .foregroundStyle(ShepherdPalette.secondary)
                .frame(width: 95, alignment: .leading)
            Text(row.merchant).lineLimit(1)
            Spacer()
            Text(row.amount.currency).monospacedDigit()
        }
    }

    private var settingsForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Read this file as", selection: $format) {
                ForEach([BatchCSVFormat.bank, .postedActivity, .brokerageTransactions], id: \.self) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            if format == .bank {
                Text("Leave columns blank to detect them. Otherwise enter a header name, or a column number like #2. Use either Amount, or Money out and Money in.")
                    .font(.caption).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { TextField("Date", text: $settings.date); TextField("Description", text: $settings.description) }
                HStack { TextField("Amount", text: $settings.amount); TextField("Debit/credit indicator", text: $settings.direction) }
                HStack { TextField("Money out", text: $settings.debit); TextField("Money in", text: $settings.credit) }
                HStack {
                    Toggle("Day first", isOn: $settings.dayFirst)
                    Toggle("Decimal comma", isOn: $settings.decimalComma)
                    Toggle("Reverse amounts", isOn: $settings.reverseSign)
                    Toggle("No header", isOn: $settings.headerless)
                }
                Stepper("Skip first \(settings.skip) rows", value: $settings.skip, in: 0...1000)
            }
            if let problem { Text(problem).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true) }
            Button("Read file again") {
                do { try apply(settings, format); problem = nil } catch { problem = error.localizedDescription }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}
