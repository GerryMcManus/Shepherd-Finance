import SwiftUI

/// The request for one full review. Nothing broad is read until the user approves here.
struct ReviewRequestView: View {
    let request: ReviewRequest
    let disabled: Bool
    let needsModel: Bool
    let approve: () -> Void
    let overview: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Allow a full review?").font(.title3.weight(.semibold))
            Text(request.reason).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
                row("Reads", "Your " + request.scope.reads.formatted(.list(type: .and)))
                row("Accounts", request.scope.accountNames.isEmpty ? "None yet" : request.scope.accountNames.formatted(.list(type: .and)))
                if let start = request.scope.start, let end = request.scope.end {
                    row("Dates", "\(start.isoString) to \(end.isoString)")
                }
            }
            Text("Approval covers this question once and ends when the answer is ready. Your data stays on this Mac.")
                .font(.callout)
                .foregroundStyle(ShepherdPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            .disabled(disabled)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Conduct full review", action: approve).buttonStyle(ShepherdActionStyle()).disabled(needsModel)
        Button("Use current overview", action: overview).disabled(needsModel)
        Button("Cancel", role: .cancel, action: cancel)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(ShepherdPalette.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

struct ToolEvidenceView: View {
    let evidence: [ToolEvidence]

    var body: some View {
        if evidence.count == 1, let item = evidence.first {
            ToolEvidenceDetails(item: item)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(evidence.indices, id: \.self) { index in
                    DisclosureGroup(evidence[index].tool.title) {
                        ToolEvidenceDetails(item: evidence[index]).padding(.top, 8)
                    }
                }
            }
        }
    }

    /// One notice for the whole answer. A shared warning names every result it covers once.
    static func warning(_ evidence: [ToolEvidence]) -> String? {
        guard evidence.count > 1 else { return evidence.first.flatMap { warning($0) } }
        var messages: [String] = []
        var tools: [String: [String]] = [:]
        for item in evidence {
            guard let message = warning(item) else { continue }
            if tools[message] == nil { messages.append(message) }
            tools[message, default: []].append(item.tool.title)
        }
        guard !messages.isEmpty else { return nil }
        return messages.map { "\(tools[$0, default: []].formatted(.list(type: .and))): \($0)" }.joined(separator: "\n")
    }

    static func warning(_ item: ToolEvidence) -> String? {
        if item.hasStaleInputs { return "Some of these values may be out of date." }
        switch item.completeness {
        case .complete, .missing: return nil
        case .partial: return "Partial. Open the details to see what is missing."
        case .mixedCurrencies: return "These accounts use different currencies, so totals aren’t combined."
        }
    }

}

struct ToolEvidenceDetails: View {
    let item: ToolEvidence

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.calculation).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                fact("Period", item.period)
                fact("Accounts", item.accounts)
                fact("Read", item.retrievedAt.formatted(date: .abbreviated, time: .shortened))
            }
            if !item.figures.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(item.figures.indices, id: \.self) { index in
                        let figure = item.figures[index]
                        GridRow {
                            Text(figure.label).lineLimit(2)
                            Text(figure.display).monospacedDigit().gridColumnAlignment(.trailing)
                            Text(figure.basis.rawValue.capitalized).foregroundStyle(ShepherdPalette.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            ForEach(item.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(ShepherdPalette.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ToolRowsView: View {
    let rows: [[String: String]]
    private static let order = ["Date", "Merchant", "Account", "Holding", "Name", "Category", "Amount", "Balance", "Value", "Recorded"]

    var body: some View {
        let columns = Self.order.filter { rows.first?[$0] != nil }
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow {
                    ForEach(columns, id: \.self) { Text($0).foregroundStyle(ShepherdPalette.secondary) }
                }
                ForEach(rows.indices, id: \.self) { index in
                    GridRow {
                        ForEach(columns, id: \.self) { column in
                            Text(rows[index][column] ?? "").lineLimit(1).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout)
            .textSelection(.enabled)
            .padding(.bottom, 6)
        }
    }
}
