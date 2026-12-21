import SwiftUI

/// Shows exactly what would change. Apply is the only control that writes to the ledger.
struct ChangeProposalView: View {
    let proposal: ChangeProposal
    var replacedRule: ApprovedMemory?
    var error: String?
    var busy = false
    let apply: (CategoryGroup?, Bool) -> Void
    var decline: (() -> Void)?
    var update: (() -> Void)?
    var undo: (() -> Void)?
    @State private var group: CategoryGroup?
    @State private var remember = false
    @State private var showsAll = false

    private static let shortList = 6
    private var pending: Bool { proposal.status == .pending }
    private var chosenGroup: CategoryGroup? { proposal.needsGroup ? proposal.appliedGroup ?? group ?? proposal.suggestedGroup : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(proposal.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let label = statusLabel {
                    Label(label.0, systemImage: label.1).font(.callout.weight(.medium)).foregroundStyle(label.2)
                }
            }
            if let selection = proposal.selection {
                Text(selection.period == "All dates" ? "All dates in your ledger" : selection.period)
                    .font(.callout).foregroundStyle(ShepherdPalette.secondary)
            }
            rows
            if pending, proposal.needsGroup {
                Picker("Counts as", selection: Binding(get: { chosenGroup ?? .discretionary }, set: { group = $0 })) {
                    ForEach(CategoryGroup.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .fixedSize()
            }
            if proposal.status != .declined {
                ForEach(proposal.impact(for: chosenGroup) + proposal.notes, id: \.self) {
                    Text($0).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if pending, let merchant = proposal.selection?.merchant, case .category(let category?) = proposal.change {
                Toggle("Remember that \(merchant) is \(category)", isOn: $remember)
                if remember {
                    Text("Shepherd will suggest this for new transactions. You still approve each change."
                         + (replacedRule.map { " It replaces your saved memory: “\($0.summary)”." } ?? ""))
                        .font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            controls.disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }

    @ViewBuilder private var controls: some View {
        if pending {
            HStack(spacing: 10) {
                Button("Apply to \(proposal.rows.count)") { apply(chosenGroup, remember) }.buttonStyle(ShepherdActionStyle())
                if let update { Button("Update preview", action: update) }
                if let decline { Button("Don’t change", role: .cancel, action: decline) }
            }
        } else if proposal.status == .applied, let undo {
            Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
        }
    }

    private var statusLabel: (String, String, Color)? {
        switch proposal.status {
        case .pending: nil
        case .applied: ("Applied", "checkmark.circle.fill", ShepherdPalette.inflow)
        case .declined: ("Not changed", "xmark.circle", ShepherdPalette.secondary)
        case .undone: ("Undone", "arrow.uturn.backward.circle", ShepherdPalette.secondary)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            let visible = showsAll ? proposal.rows : Array(proposal.rows.prefix(Self.shortList))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { row in
                        rowView(row)
                        Divider()
                    }
                }
            }
            .frame(height: min(CGFloat(visible.count) * 45, 315))
            if proposal.rows.count > Self.shortList {
                Button(showsAll ? "Show fewer" : "Show all \(proposal.rows.count)") { showsAll.toggle() }
                    .buttonStyle(.borderless).font(.callout).padding(.top, 8)
            }
        }
    }

    private func rowView(_ row: ProposedRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.merchant).fontWeight(.medium).lineLimit(1).help(row.merchant)
                Text(verbatim: "\(row.day.formatted(Self.dayFormat)) · \(row.account)")
                    .font(.caption).foregroundStyle(ShepherdPalette.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.amount.currency).monospacedDigit()
                Text(verbatim: "\(proposal.describe(row.before)) → \(proposal.describe(row.before.applying(proposal.change)))")
                    .font(.caption).foregroundStyle(ShepherdPalette.secondary).lineLimit(1)
            }
        }
        .frame(height: 44)
        .accessibilityElement(children: .combine)
    }

    static let dayFormat: Date.FormatStyle = {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = .gmt
        return style
    }()
}

/// A suggested memory. It has no effect anywhere until the user saves it.
struct MemorySuggestionView: View {
    let memory: ApprovedMemory
    var error: String?
    var conflicts: [ApprovedMemory] = []
    var busy = false
    let save: (ApprovedMemory, MemoryConflictChoice) -> Void
    let decline: () -> Void
    @State private var draft: ApprovedMemory

    init(memory: ApprovedMemory, error: String? = nil, conflicts: [ApprovedMemory] = [], busy: Bool = false,
         save: @escaping (ApprovedMemory, MemoryConflictChoice) -> Void, decline: @escaping () -> Void) {
        self.memory = memory; self.error = error; self.conflicts = conflicts; self.busy = busy
        self.save = save; self.decline = decline
        _draft = State(initialValue: memory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if memory.status == .suggested {
                Text("Remember this?").font(.title3.weight(.semibold))
                MemoryFields(memory: $draft)
                Text(memory.kind == .fact ? "Shepherd will use this in all your chats until \(draft.expiresAt == nil ? "you remove it" : "the date above")."
                     : "Shepherd will suggest this for new transactions. You still approve each change.")
                    .font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    MemorySaveButtons(kind: draft.kind, hasConflict: !conflicts.isEmpty) { save(draft, $0) }
                    Button("Don’t save", role: .cancel, action: decline)
                }
                .disabled(busy)
            } else {
                Text(verbatim: memory.summary).textSelection(.enabled)
                Label(memory.status == .approved ? "Saved. Manage it in Security → Memory." : "No longer used.",
                      systemImage: memory.status == .approved ? "checkmark.circle.fill" : "minus.circle")
                    .font(.callout).foregroundStyle(memory.status == .approved ? ShepherdPalette.inflow : ShepherdPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }
}

struct MemorySaveButtons: View {
    let kind: ApprovedMemory.Kind
    let hasConflict: Bool
    let save: (MemoryConflictChoice) -> Void

    var body: some View {
        if hasConflict {
            Button("Replace the old one") { save(.replace) }.buttonStyle(ShepherdActionStyle())
            if kind == .fact { Button("Keep both") { save(.keepBoth) } }
        } else {
            Button("Save") { save(.ask) }.buttonStyle(ShepherdActionStyle())
        }
    }
}

struct MemoryFields: View {
    @Binding var memory: ApprovedMemory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if memory.kind == .fact {
                TextField("What to remember", text: $memory.text, axis: .vertical).lineLimit(1...4)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow { Text("Merchant"); TextField("Merchant", text: $memory.merchant) }
                    GridRow { Text("Category"); TextField("Category", text: $memory.category) }
                }
            }
            HStack {
                Toggle("Stop using it after a date", isOn: Binding(
                    get: { memory.expiresAt != nil },
                    set: { memory.expiresAt = $0 ? Calendar.current.date(byAdding: .month, value: 3, to: .now) : nil }))
                if let date = memory.expiresAt {
                    DatePicker("End date", selection: Binding(get: { date }, set: { memory.expiresAt = $0 }), in: Date.now..., displayedComponents: .date)
                        .labelsHidden()
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}

// MARK: - Security

struct MemoryManagerView: View {
    @EnvironmentObject private var state: AppState
    @State var memories: [ApprovedMemory] = []
    @State private var editing: ApprovedMemory?
    @State private var deleting: ApprovedMemory?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "brain").foregroundStyle(ShepherdPalette.accent).font(.title2)
                    .frame(width: 40, height: 40).background(ShepherdPalette.accent.opacity(0.1), in: Circle())
                Text("Memory").font(.title2.weight(.semibold))
                Spacer()
                Menu("Add") {
                    Button("Something to remember") { editing = ApprovedMemory() }
                    Button("Merchant category") { editing = ApprovedMemory(kind: .merchantCategory) }
                }
                .fixedSize()
            }
            Text("Only memories you save are used. They stay encrypted on this Mac and never change your ledger by themselves.")
                .foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(ShepherdPalette.accent) }
            if memories.isEmpty {
                Text("Nothing saved yet. In Ask Shepherd, try “Remember that I’m paid on the 15th”.").foregroundStyle(ShepherdPalette.secondary)
            }
            section("In use", .approved)
            section("Waiting for you", .suggested)
            section("Expired", .expired)
            section("No longer used", .removed)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .shepherdPanel(padding: 24)
        .task { await load() }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { MemoryEditorView(memory: $0) }
        .confirmationDialog("Delete this memory for good?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { memory in
            Button("Delete", role: .destructive) { run { try await state.database.deleteMemory(memory.id) } }
        } message: { memory in Text("“\(memory.summary)” can’t be brought back.") }
    }

    @ViewBuilder private func section(_ title: String, _ status: ApprovedMemory.Status) -> some View {
        let items = memories.filter { $0.status == status }
        if !items.isEmpty {
            Text(title).font(.headline).padding(.top, 4)
            ForEach(items) { memory in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: memory.summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Text(verbatim: detail(memory)).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button(status == .approved ? "Edit…" : status == .suggested ? "Review…" : "Use again…") {
                        var next = memory
                        if status == .expired { next.expiresAt = nil }
                        editing = next
                    }
                    if status == .approved {
                        Button("Stop using") { run { try await state.database.removeMemory(memory.id) } }
                    } else {
                        Button("Delete…", role: .destructive) { deleting = memory }
                    }
                }
                .buttonStyle(.borderless)
                Divider()
            }
        }
    }

    private func detail(_ memory: ApprovedMemory) -> String {
        var parts = [memory.source, "Added \(memory.createdAt.formatted(date: .abbreviated, time: .omitted))"]
        if memory.editedAt != nil { parts.append("Edited") }
        if let date = memory.expiresAt { parts.append("\(memory.status == .expired ? "Ended" : "Until") \(date.formatted(date: .abbreviated, time: .omitted))") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do { memories = try await state.database.fetchMemories(); error = nil } catch { self.error = error.localizedDescription }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action(); await load(); await state.refreshSuggestions() } catch { self.error = error.localizedDescription }
        }
    }
}

struct MemoryEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var memory: ApprovedMemory
    @State private var error: String?
    @State private var hasConflict = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(memory.kind == .fact ? "Memory" : "Merchant category").font(.title2.weight(.semibold))
            MemoryFields(memory: $memory)
            if let error {
                Text(error).font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                MemorySaveButtons(kind: memory.kind, hasConflict: hasConflict, save: save)
            }
        }
        .padding(24).frame(width: 460)
        .onChange(of: memory) { hasConflict = false; error = nil }
    }

    private func save(_ choice: MemoryConflictChoice) {
        Task {
            do {
                try await state.database.approveMemory(memory, conflict: choice)
                await state.refreshSuggestions()
                dismiss()
            } catch {
                if case MemoryError.conflict = error { hasConflict = true }
                self.error = error.localizedDescription
            }
        }
    }
}

struct ChangeHistoryView: View {
    @EnvironmentObject private var state: AppState
    @State var changes: [ChangeProposal] = []
    @State private var viewing: ChangeProposal?
    @State private var showsAll = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(ShepherdPalette.accent).font(.title2)
                    .frame(width: 40, height: 40).background(ShepherdPalette.accent.opacity(0.1), in: Circle())
                Text("Change history").font(.title2.weight(.semibold))
            }
            Text("Category and transfer changes you applied. Undo works until the same transactions change again.")
                .foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true) }
            if changes.isEmpty { Text("No changes yet.").foregroundStyle(ShepherdPalette.secondary) }
            ForEach(showsAll ? changes : Array(changes.prefix(5))) { change in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: change.title)
                        Text(verbatim: detail(change)).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("View") { viewing = change }
                    if change.status == .applied { Button("Undo") { undo(change) } }
                }
                .buttonStyle(.borderless)
                Divider()
            }
            if changes.count > 5 { Button(showsAll ? "Show fewer" : "Show all \(changes.count)") { showsAll.toggle() }.buttonStyle(.borderless) }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .shepherdPanel(padding: 24)
        .task { await load() }
        .sheet(item: $viewing) { change in
            VStack(alignment: .trailing, spacing: 14) {
                ChangeProposalView(proposal: change, apply: { _, _ in })
                Button("Done") { viewing = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(20).frame(width: 560)
        }
    }

    private func detail(_ change: ChangeProposal) -> String {
        let source = switch change.source { case .chat: "From chat"; case .memory: "From a memory"; case .manual: "Set by you" }
        let when = change.undoneAt.map { "Undone \($0.formatted(date: .abbreviated, time: .shortened))" }
            ?? change.decidedAt.map { "Applied \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "\(source) · \(when)"
    }

    private func load() async {
        do { changes = try await state.database.fetchProposals(ids: nil) } catch { self.error = error.localizedDescription }
    }

    private func undo(_ change: ChangeProposal) {
        Task {
            do { _ = try await state.database.undoProposal(change.id); error = nil } catch { self.error = error.localizedDescription }
            await state.refresh()
            await load()
        }
    }
}

// MARK: - Transactions

/// Rows that approved merchant memories cover. Each group still needs its own Apply.
struct MemorySuggestionsSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Suggested from your memories").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let error { Text(error).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true) }
            if state.suggestedChanges.isEmpty { Text("Nothing left to review.").foregroundStyle(ShepherdPalette.secondary) }
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(state.suggestedChanges, id: \.memoryID) { proposal in
                        ChangeProposalView(proposal: proposal, busy: busy,
                                           apply: { group, _ in apply(proposal, group) },
                                           decline: { state.hideSuggestion(proposal) })
                    }
                }
            }
        }
        .padding(24).frame(width: 600, height: 560)
        .background(ShepherdPalette.canvas)
    }

    private func apply(_ proposal: ChangeProposal, _ group: CategoryGroup?) {
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await state.database.applyProposal(proposal, group: group, remember: false); error = nil } catch { self.error = error.localizedDescription }
            await state.refresh()
        }
    }
}
