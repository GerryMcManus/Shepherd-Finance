import SwiftUI

/// Suggested categories by merchant. Nothing is saved until Apply.
struct CategoryReviewView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Bindable var review: CategoryReview
    /// Pictures and tests show a list that is already loaded.
    var startsAutomatically = true
    @State private var expanded = Set<String>()
    @State private var editing: CategoryEdit?
    @State private var run = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review categories").font(.title2.weight(.semibold))
            Text("Ticked rows change when you choose Apply. Untick or pick another category for any you disagree with.")
                .foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
            if let progress = review.progress {
                HStack(spacing: 10) {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).frame(width: 160)
                    Text("Asking your local AI model… \(progress.done) of \(progress.total) merchants").font(.callout).monospacedDigit()
                }
            }
            if let message = review.message {
                HStack(alignment: .firstTextBaseline) {
                    Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(ShepherdPalette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    if review.items.contains(where: { $0.suggestion == nil }) { Button("Try again") { run += 1 } }
                }
            }
            if review.items.isEmpty {
                Text(review.bankLabelled > 0 ? "Everything has a category." : "Nothing left to review.")
                    .foregroundStyle(ShepherdPalette.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
            if review.bankLabelled > 0 {
                Toggle("Also check \(review.bankLabelled) that your bank categorized", isOn: $review.includesBank)
            }
            ForEach(review.effect, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply to \(review.includedRows) transaction\(review.includedRows == 1 ? "" : "s")") { apply() }
                    .buttonStyle(ShepherdActionStyle()).disabled(review.includedRows == 0)
            }
        }
        .disabled(review.applying)
        .padding(24)
        .frame(width: 720, height: 640)
        .background(ShepherdPalette.canvas)
        .task(id: "\(run)-\(review.includesBank)") { if startsAutomatically { await review.start() } }
        .sheet(item: $editing, onDismiss: { run += 1 }) { CategoryEditorView(edit: $0) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                let selectable = review.items.filter { $0.category != nil }
                Toggle("Select all", isOn: Binding(get: { !selectable.isEmpty && selectable.allSatisfy(\.included) },
                                                   set: { review.includeAll($0); updateEffect() }))
                    .disabled(selectable.isEmpty)
                Spacer()
                Text("\(review.items.count) merchant\(review.items.count == 1 ? "" : "s")").foregroundStyle(ShepherdPalette.secondary)
            }
            .font(.callout).padding(.bottom, 8)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.items) { item in
                        row(item)
                        Divider()
                    }
                }
            }
        }
        .shepherdPanel(padding: 14)
    }

    private func row(_ item: CategoryReview.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle("Apply to \(item.group.merchant)", isOn: Binding(get: { item.included }, set: { review.include($0, item.id); updateEffect() }))
                    .labelsHidden().disabled(item.category == nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.group.merchant).fontWeight(.medium).lineLimit(1).help(item.group.merchant)
                    Button {
                        if expanded.remove(item.id) == nil { expanded.insert(item.id) }
                    } label: {
                        let count = item.group.rows.count
                        Text("\(count) transaction\(count == 1 ? "" : "s") · \(item.group.total.currency)").monospacedDigit()
                        Image(systemName: expanded.contains(item.id) ? "chevron.down" : "chevron.right").imageScale(.small)
                    }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(ShepherdPalette.secondary)
                    .accessibilityHint("Shows the transactions")
                }
                Spacer(minLength: 8)
                Text(source(item)).font(.caption)
                    .foregroundStyle(item.suggestion?.sure == false ? ShepherdPalette.accent : ShepherdPalette.secondary)
                Picker("Category", selection: Binding(get: { item.category ?? "" }, set: { choose($0, item) })) {
                    Text("Choose…").tag("")
                    ForEach(review.options, id: \.self) { Text($0).tag($0) }
                    Divider()
                    Text("New category…").tag("\u{0}new")
                }
                .labelsHidden().frame(width: 180)
            }
            if expanded.contains(item.id) {
                ForEach(item.group.rows) { row in
                    HStack {
                        Text(row.postedAt.formatted(ChangeProposalView.dayFormat))
                        Text(verbatim: row.merchant).lineLimit(1)
                        Spacer()
                        Text(state.accounts.first { $0.id == row.accountID }?.name ?? "")
                        Text(row.amount.currency).monospacedDigit()
                    }
                    .font(.caption).foregroundStyle(ShepherdPalette.secondary).padding(.leading, 28)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func source(_ item: CategoryReview.Item) -> String {
        guard let suggestion = item.suggestion else {
            if item.category != nil { return "Your choice" }
            return review.progress == nil ? "No suggestion" : "Waiting…"
        }
        guard item.category == suggestion.category else { return "Your choice" }
        return switch suggestion.origin {
        case .yourChoice: "As you filed it before"
        case .memory: "From your memory"
        case .model: suggestion.sure ? "AI suggestion" : "AI isn’t sure"
        }
    }

    private func choose(_ value: String, _ item: CategoryReview.Item) {
        if value == "\u{0}new" { editing = CategoryEdit(transactionIDs: Set(item.group.rows.map(\.id))); return }
        review.choose(value.isEmpty ? nil : value, for: item.id)
        updateEffect()
    }

    private func updateEffect() { Task { await review.updateEffect() } }

    private func apply() {
        Task {
            let count = review.includedRows
            guard await review.apply() else { return }
            await state.refresh()
            state.notice = "Filed \(count) transaction\(count == 1 ? "" : "s"). To undo, open Security → Change history."
            if state.needsCategory.isEmpty { dismiss() } else { run += 1 }
        }
    }
}
