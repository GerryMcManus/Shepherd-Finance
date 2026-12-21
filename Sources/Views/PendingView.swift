import SwiftUI

struct PendingView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    @State private var resolution: Resolution?

    private struct Resolution: Identifiable {
        let id: UUID
        let posting: Transaction?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Pending transactions") {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Spending includes pending purchases. Balances and cash flow show posted activity only. A unique posting for the same account, amount and merchant within seven days clears the item. After 14 days, you decide whether to link or dismiss it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            if state.pending.isEmpty {
                LedgerPlaceholder(artwork: ShepherdArtwork.caughtUp, title: "No pending transactions",
                                  detail: "New pending purchases will appear here.") { EmptyView() }
            } else {
                List(state.pending) { review in row(review).padding(.vertical, 6) }
            }
        }
        .padding(24).frame(width: 680, height: 520)
        .disabled(busy).interactiveDismissDisabled(busy)
        .alert(item: $resolution) { choice in
            Alert(title: Text(choice.posting == nil ? "Dismiss pending item?" : "Link this posting?"),
                  message: Text("The pending item will leave this list. Posted amounts will stay unchanged."),
                  primaryButton: .default(Text(choice.posting == nil ? "Dismiss" : "Link")) { resolve(choice) },
                  secondaryButton: .cancel())
        }
    }

    private func row(_ review: ReconciliationEngine.Review) -> some View {
        let item = review.item
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.merchant).font(.headline)
                Spacer()
                Text(item.amount.currency).monospacedDigit()
                Button("Dismiss") { resolution = Resolution(id: item.id, posting: nil) }
            }
            HStack {
                Text(state.accounts.first { $0.id == item.accountID }?.name ?? "Unknown")
                Text(item.day, style: .date).environment(\.timeZone, .gmt)
                if review.isStale(on: PendingTransaction.ledgerDay(.now)) {
                    Text("Review · 14+ days").foregroundStyle(.orange)
                }
            }.foregroundStyle(.secondary)
            if !review.candidates.isEmpty {
                Text("Review possible matches").font(.subheadline.bold())
                ForEach(review.candidates) { posting in
                    HStack {
                        Text(posting.postedAt, style: .date).environment(\.timeZone, .gmt)
                        Text(posting.merchant)
                        Spacer()
                        Text(posting.amount.currency)
                        Button("Link") { resolution = Resolution(id: item.id, posting: posting) }
                    }
                }
            }
        }.buttonStyle(.bordered)
    }

    private func resolve(_ choice: Resolution) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await state.database.resolvePending(id: choice.id, postedID: choice.posting?.id)
                state.pending = try await state.database.pendingReviews()
            } catch { self.error = error.localizedDescription }
        }
    }
}
