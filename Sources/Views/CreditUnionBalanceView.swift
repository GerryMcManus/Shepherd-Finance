import SwiftUI

struct CreditUnionBalanceView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var accountID: UUID?
    @State private var name = ""
    @State private var kind: AccountKind = .checking
    @State private var balance = ""
    private var accounts: [Account] { state.accounts.filter { $0.institution == "Credit union" || $0.kind == .checking || $0.kind == .savings } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Credit union balance").font(.title2)
            Picker("Account", selection: $accountID) {
                Text("New account").tag(Optional<UUID>.none)
                ForEach(accounts) { account in Text("\(account.name) (\(account.institution))").tag(Optional(account.id)) }
            }.onChange(of: accountID) { _, id in
                if let account = accounts.first(where: { $0.id == id }) { name = account.name; kind = account.kind; balance = "\(account.balance)" }
                else { name = ""; balance = "" }
            }
            if accountID == nil { TextField("Account name", text: $name); Picker("Type", selection: $kind) { Text("Checking").tag(AccountKind.checking); Text("Savings").tag(AccountKind.savings) } }
            TextField("Current balance (e.g. 1234.56)", text: $balance)
            Text("Enter the balance shown by your credit union. Transactions do not update this balance automatically.").foregroundStyle(.secondary)
            HStack { Button("Cancel") { dismiss() }; Spacer(); Button("Save balance") { Task { await save() } } }
        }.padding().frame(width: 480)
    }
    private func save() async {
        let cleaned = balance.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
        guard cleaned.range(of: "^[+-]?[0-9]+(\\.[0-9]{1,2})?$", options: .regularExpression) != nil, let amount = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { state.errorMessage = "Enter a valid balance with up to two decimal places."; return }
        do { try await state.saveCreditUnionBalance(name: name, kind: kind, balance: amount, existingID: accountID); dismiss() } catch { state.errorMessage = error.localizedDescription }
    }
}
