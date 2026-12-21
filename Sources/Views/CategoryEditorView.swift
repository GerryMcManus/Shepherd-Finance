import SwiftUI

struct CategoryEdit: Identifiable {
    let id = UUID()
    let transactionIDs: Set<UUID>
}

struct CategoryEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let edit: CategoryEdit
    @State private var choice = ""
    @State private var creating = false
    @State private var newName = ""
    @State private var group: CategoryGroup = .discretionary
    @State private var includeSameMerchant = false
    @State private var saving = false

    private static let common = [
        "Income", "Refund", "Rent", "Mortgage", "Groceries", "Utilities", "Insurance", "Healthcare",
        "Transport", "Gas", "Phone", "Internet", "Childcare", "Taxes", "Dining", "Shopping",
        "Entertainment", "Subscriptions", "Travel", "Gifts", "Fees", "Transfer",
        "Credit Card Payment", "Loan Principal", "Investments"
    ]

    private var options: [String] {
        var seen = Set<String>()
        return (Self.common + state.categories.map(\.name) + state.transactions.compactMap(\.category))
            .filter { !$0.isEmpty && seen.insert(TransactionClassifier.normalizedKey($0)).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Other unreviewed rows from the same merchants, moving money in the same direction.
    private var similar: Set<UUID> {
        func key(_ row: Transaction) -> String { "\(row.merchant.lowercased())|\(row.amount < 0)" }
        let keys = Set(state.transactions.filter { edit.transactionIDs.contains($0.id) }.map(key))
        return Set(state.transactions.filter { $0.needsReview && keys.contains(key($0)) }.map(\.id))
            .subtracting(edit.transactionIDs)
    }

    private var ids: Set<UUID> { includeSameMerchant ? edit.transactionIDs.union(similar) : edit.transactionIDs }
    /// A new or merely imported label has no meaning until the user says how it counts.
    private var needsGroup: Bool {
        if creating { return true }
        guard !choice.isEmpty else { return false }
        return TransactionClassifier.mergedCategoryRoles(
            policy: FinancialCalculationPolicy(), records: state.categories
        )[TransactionClassifier.normalizedKey(choice)] == nil
    }
    private var name: String { (creating ? newName : choice).trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set category").font(.title2.weight(.semibold))
            Picker("Category", selection: $choice) {
                Text("Choose…").tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .disabled(creating)
            Toggle("Create a new category", isOn: $creating)
            if creating {
                TextField("Category name", text: $newName).textFieldStyle(.roundedBorder)
            }
            if needsGroup {
                Picker("Counts as", selection: $group) {
                    ForEach(CategoryGroup.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            if !similar.isEmpty {
                Toggle("Also apply to \(similar.count) unreviewed transaction(s) from the same merchant", isOn: $includeSameMerchant)
            }
            Text("Changes \(ids.count) transaction(s) and marks them reviewed. Amounts and balances stay the same.")
                .font(.callout)
                .foregroundStyle(ShepherdPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Clear category") { save(nil) }
                Spacer()
                Button("Apply to \(ids.count)") { save(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty)
            }
        }
        .disabled(saving)
        .padding(24)
        .frame(width: 460)
    }

    private func save(_ category: String?) {
        saving = true
        Task {
            defer { saving = false }
            if await state.setCategory(category, group: needsGroup && category != nil ? group : nil, transactionIDs: ids) { dismiss() }
        }
    }
}
