import SwiftUI

/// Records today's balance for a bank account, card or loan.
struct AccountBalanceView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State var accountID: UUID?
    @State private var name = ""
    @State var kind: AccountKind = .checking
    @State private var balance = ""
    @State private var problem: String?
    @State private var saving = false

    private var accounts: [Account] { state.accounts.filter { !$0.kind.isInvestment } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set a balance").font(.title2)
            Picker("Account", selection: $accountID) {
                Text("New account").tag(Optional<UUID>.none)
                ForEach(accounts) { Text("\($0.name) (\($0.kind.label))").tag(Optional($0.id)) }
            }
            if accountID == nil {
                TextField("Account name", text: $name)
                Picker("Type", selection: $kind) {
                    ForEach([AccountKind.checking, .savings, .creditCard, .loan], id: \.self) { Text($0.label).tag($0) }
                }
            }
            HStack {
                Text(kind.balancePrompt)
                TextField("1234.56", text: $balance).accessibilityLabel(kind.balancePrompt)
            }
            Text(kind.isDebt
                 ? "Enter what you owe as a positive number. If you overpaid and the lender owes you, put a minus sign in front."
                 : "Enter the balance your bank shows. If the account is overdrawn, put a minus sign in front.")
                .foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Importing transactions doesn’t change this balance.")
                .foregroundStyle(ShepherdPalette.secondary)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save balance") { save() }.keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding()
        .frame(width: 480)
        .onAppear(perform: fill)
        .onChange(of: accountID) { fill() }
    }

    /// Shows the recorded balance. An account that has none stays blank instead of showing zero.
    private func fill() {
        problem = nil
        balance = ""
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        kind = account.kind
        let latest = state.balanceObservations.filter { $0.accountID == account.id && $0.effectiveDate <= PendingTransaction.ledgerDay(Date()).addingTimeInterval(86_399) }
            .max { ($0.effectiveDate, $0.recordedAt) < ($1.effectiveDate, $1.recordedAt) }
        guard let signed = latest?.signedBalance ?? (account.balance == 0 ? nil : account.balance) else { return }
        balance = "\(account.kind.isDebt && signed != 0 ? -signed : signed)"
    }

    private func save() {
        guard let amount = BalanceObservation.parseAmount(balance) else {
            problem = "Enter an amount with up to two decimal places."
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.saveBalance(name: name, kind: kind, amount: amount, existingID: accountID)
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
