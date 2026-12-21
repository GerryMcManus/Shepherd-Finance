import SwiftUI

struct ReconciliationView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var tab: ReconciliationTab = .transfers
    @State private var selectedAccountID: UUID?
    @State private var effectiveDate = PendingTransaction.ledgerDay(.now)
    @State private var cutoffBoundary: CutoffBoundary = .endOfDay
    @State private var rawBalanceText = ""
    @State private var debtConvention: DebtSignConvention = .signed
    @State private var provenance = "Manual statement observation"
    @State private var rollbackCandidate: ImportBatchRecord?
    @State private var busy = false

    private enum ReconciliationTab: String, CaseIterable {
        case transfers = "Transfers & Cards"
        case balances = "Balance Intervals"
        case imports = "Import History"
    }

    private var selectedAccount: Account? {
        state.accounts.first { $0.id == selectedAccountID } ?? state.accounts.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Audit & reconciliation") {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Section", selection: $tab) {
                ForEach(ReconciliationTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .transfers:
                transfersSection
            case .balances:
                balancesSection
            case .imports:
                importsSection
            }
        }
        .padding(24)
        .frame(width: 780, height: 600)
        .disabled(busy)
        .onAppear {
            if selectedAccountID == nil { selectedAccountID = state.accounts.first?.id }
            useDefaultSign(for: selectedAccount)
        }
        .alert(item: $rollbackCandidate) { batch in
            Alert(
                title: Text("Roll back \(batch.sourceName)?"),
                message: Text("This removes \(batch.newCount) imported transaction(s), restores any replaced rows, and reopens linked pending items."),
                primaryButton: .destructive(Text("Roll back")) {
                    Task {
                        busy = true
                        defer { busy = false }
                        await state.rollbackImportBatch(batch.id)
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var transfersSection: some View {
        let report = TransferCandidateDetector.summarizeUnresolved(
            candidates: state.transferCandidates,
            transactions: state.transactions
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("Review paired transfers and card payments across owned accounts. Approved pairs preserve their legs on each account balance and mark both legs as transfers. No flags change until you approve.")
                .font(.callout)
                .foregroundStyle(ShepherdPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if report.pendingReviewCount > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text("\(report.pendingReviewCount) item(s) to review · Unresolved impact: Out \(report.unresolvedOutflowImpact.currency), In \(report.unresolvedInflowImpact.currency)")
                        .font(.callout)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ShepherdPalette.surface, in: RoundedRectangle(cornerRadius: 10))
            }

            if report.candidates.isEmpty {
                ContentUnavailableView(
                    "No transfer or card-payment candidates",
                    systemImage: "checkmark.circle",
                    description: Text("Import statements from two owned accounts to review matching legs.")
                )
            } else {
                List(report.candidates) { candidate in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(candidate.kind.label).font(.headline)
                            if candidate.crossesMonth {
                                Text("Cross-month")
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ShepherdPalette.accent.opacity(0.12), in: Capsule())
                            }
                            Spacer()
                            Text(candidate.amount.currency).monospacedDigit().fontWeight(.semibold)
                        }
                        Text(candidate.evidence)
                            .font(.callout)
                            .foregroundStyle(ShepherdPalette.secondary)
                        if let uncertainty = candidate.uncertaintyReason {
                            Label(uncertainty.label, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        HStack {
                            switch candidate.status {
                            case .pendingReview:
                                Button("Approve") {
                                    Task { await state.resolveTransferCandidate(id: candidate.id, decision: .approved) }
                                }
                                .buttonStyle(.borderedProminent)
                                Button("Reject") {
                                    Task { await state.resolveTransferCandidate(id: candidate.id, decision: .rejected) }
                                }
                            case .approved:
                                Label("Approved", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(ShepherdPalette.inflow)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Button("Undo") {
                                    Task { await state.resolveTransferCandidate(id: candidate.id, decision: .pendingReview) }
                                }
                            case .rejected:
                                Label("Rejected", systemImage: "xmark.circle")
                                    .foregroundStyle(ShepherdPalette.secondary)
                                    .font(.caption)
                                Spacer()
                                Button("Undo") {
                                    Task { await state.resolveTransferCandidate(id: candidate.id, decision: .pendingReview) }
                                }
                            }
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var balancesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let account = selectedAccount {
                HStack {
                    Picker("Account", selection: $selectedAccountID) {
                        ForEach(state.accounts) { acc in
                            Text("\(acc.name) (\(acc.kind.rawValue))").tag(Optional(acc.id))
                        }
                    }
                    .onChange(of: selectedAccountID) { _, newValue in
                        useDefaultSign(for: state.accounts.first { $0.id == newValue })
                    }
                    Spacer()
                    Text("Current: \(account.balance.currency)")
                        .font(.headline)
                        .monospacedDigit()
                }

                DisclosureGroup("Record dated balance observation") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            DatePicker("Effective date", selection: $effectiveDate, displayedComponents: .date)
                            Picker("Cutoff", selection: $cutoffBoundary) {
                                Text("End of day").tag(CutoffBoundary.endOfDay)
                                Text("Start of day").tag(CutoffBoundary.startOfDay)
                            }
                        }
                        HStack {
                            TextField("Observed amount (e.g. 1250.00)", text: $rawBalanceText)
                                .textFieldStyle(.roundedBorder)
                            Picker("Sign convention", selection: $debtConvention) {
                                ForEach(DebtSignConvention.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                        }
                        HStack {
                            TextField("Source note", text: $provenance)
                                .textFieldStyle(.roundedBorder)
                            Button("Save observation") {
                                saveObservation(for: account)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(rawBalanceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(.top, 6)
                }

                let report = BalanceReconciliationEngine.reconcile(
                    account: account,
                    observations: state.balanceObservations,
                    postedTransactions: state.transactions,
                    pendingTransactions: state.pending.map(\.item)
                )

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if report.excludedPendingCount > 0 {
                            Label(
                                "Excluded \(report.excludedPendingCount) pending item(s) (\(report.excludedPendingSum.currency)) from posted balance reconciliation.",
                                systemImage: "clock"
                            )
                            .font(.caption)
                            .foregroundStyle(ShepherdPalette.secondary)
                        }
                        ForEach(report.statusNotes, id: \.self) { note in
                            Text(note)
                                .font(.callout)
                                .foregroundStyle(ShepherdPalette.secondary)
                        }
                        ForEach(report.intervals) { interval in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(interval.opening.effectiveDate, format: .dateTime.month(.abbreviated).day().year()) → \(interval.closing.effectiveDate, format: .dateTime.month(.abbreviated).day().year())")
                                        .environment(\.timeZone, .gmt)
                                        .font(.headline)
                                    Spacer()
                                    if interval.isExact {
                                        Label("Reconciled", systemImage: "checkmark.circle.fill")
                                            .foregroundStyle(ShepherdPalette.inflow)
                                            .font(.callout.weight(.semibold))
                                    } else {
                                        Label("Discrepancy \(interval.discrepancy.currency)", systemImage: "exclamationmark.triangle.fill")
                                            .foregroundStyle(ShepherdPalette.accent)
                                            .font(.callout.weight(.semibold))
                                            .monospacedDigit()
                                    }
                                }
                                HStack(spacing: 16) {
                                    Text("Opening: \(interval.opening.signedBalance.currency)")
                                    Text("Posted (\(interval.postedTransactionCount)): \(interval.postedMovementsSum.currency)")
                                    Text("Expected: \(interval.expectedClosingBalance.currency)")
                                    Text("Closing: \(interval.closing.signedBalance.currency)")
                                }
                                .font(.callout)
                                .monospacedDigit()
                                if let valuation = interval.valuationChange, valuation != 0 {
                                    Text("Market valuation change (separate from cash): \(valuation.currency)")
                                        .font(.caption)
                                        .foregroundStyle(ShepherdPalette.secondary)
                                }
                                Text("Provenance: \(interval.opening.provenance) → \(interval.closing.provenance)")
                                    .font(.caption)
                                    .foregroundStyle(ShepherdPalette.secondary)
                                ForEach(interval.warnings, id: \.self) { warning in
                                    Label(warning, systemImage: "exclamationmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                ForEach(interval.candidateCauses, id: \.self) { cause in
                                    Text("• \(cause)")
                                        .font(.caption)
                                        .foregroundStyle(ShepherdPalette.secondary)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .shepherdPanel(padding: 12)
                        }
                    }
                }
            } else {
                ContentUnavailableView("No accounts yet", systemImage: "building.columns")
            }
        }
    }

    private var importsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Committed CSV imports can be audited and rolled back atomically without leaving orphaned matches.")
                .font(.callout)
                .foregroundStyle(ShepherdPalette.secondary)
            if state.importBatches.isEmpty {
                ContentUnavailableView(
                    "No staged imports recorded",
                    systemImage: "tray",
                    description: Text("New CSV imports show staged counts and conflict review before committing.")
                )
            } else {
                List(state.importBatches) { batch in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(batch.sourceName).font(.headline)
                            Text("· \(batch.sourceType)").foregroundStyle(ShepherdPalette.secondary)
                            Spacer()
                            Text(batch.status == "committed" ? "Committed" : "Rolled back")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(batch.status == "committed" ? ShepherdPalette.inflow : ShepherdPalette.secondary)
                        }
                        Text("Parsed \(batch.parsedCount) · New \(batch.newCount) · Duplicates \(batch.duplicateCount) · Conflicts \(batch.conflictCount) · Skipped \(batch.skippedCount)")
                            .font(.callout)
                            .monospacedDigit()
                        Text(batch.balanceEffect)
                            .font(.caption)
                            .foregroundStyle(ShepherdPalette.secondary)
                        if batch.status == "committed" {
                            Button("Roll back import") {
                                rollbackCandidate = batch
                            }
                            .font(.caption)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func useDefaultSign(for account: Account?) {
        guard let account else { return }
        debtConvention = (account.kind == .creditCard || account.kind == .loan) ? .positiveMeansDebt : .signed
    }

    private func saveObservation(for account: Account) {
        let cleaned = rawBalanceText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
        guard cleaned.range(of: "^[+-]?[0-9]+(\\.[0-9]{1,2})?$", options: .regularExpression) != nil,
              let amount = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else {
            state.errorMessage = "Enter a valid balance with up to two decimal places."
            return
        }
        let ledgerDay = PendingTransaction.ledgerDay(effectiveDate)
        let targetDate = cutoffBoundary == .endOfDay ? ledgerDay.addingTimeInterval(86_399) : ledgerDay
        Task {
            busy = true
            defer { busy = false }
            do {
                try await state.recordBalanceObservation(
                    account: account,
                    effectiveDate: targetDate,
                    cutoffBoundary: cutoffBoundary,
                    rawAmount: amount,
                    debtConvention: debtConvention,
                    provenance: provenance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Manual statement observation" : provenance
                )
                rawBalanceText = ""
            } catch {
                state.errorMessage = error.localizedDescription
            }
        }
    }
}
