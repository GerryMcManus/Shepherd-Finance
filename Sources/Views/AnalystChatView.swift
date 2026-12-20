import SwiftUI

@MainActor @Observable
final class AnalystSession {
    var question = ""
    private(set) var answer = ""
    private(set) var sql = ""
    private(set) var rows: [[String: String]] = []
    private(set) var working = false
    private(set) var failed = false

    var canSubmit: Bool {
        !working && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func ask(using service: SQLAnalystService = SQLAnalystService()) async {
        guard canSubmit else { return }
        working = true
        failed = false
        rows = []
        sql = ""
        answer = ""
        defer { working = false }
        do {
            let result = try await service.answer(question: question)
            sql = result.sql
            rows = result.rows
            answer = result.answer
        } catch {
            failed = true
            answer = "Unable to answer: \(error.localizedDescription)"
        }
    }
}

struct AnalystChatView: View {
    @Bindable var session: AnalystSession
    @FocusState private var typing: Bool

    private let examples = [
        "Which merchants did I spend the most with in the past 30 days?",
        "What is the balance of each account?",
        "Which holdings have the highest current value?"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Ask Shepherd")
                            .font(.system(size: 32, weight: .semibold, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        Text("Ask about your transactions, balances, or holdings. Ollama on this Mac uses your question and query results to write an answer.")
                            .foregroundStyle(ShepherdPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, 24)
                    Spacer(minLength: 0)
                    ShepherdArtwork.analyst.resizable().scaledToFit()
                        .frame(width: 210)
                        .padding(.trailing, 16)
                        .offset(y: 5)
                        .accessibilityHidden(true)
                }
                .zIndex(1)
                composer
                if !session.answer.isEmpty {
                    results.padding(.top, 20)
                } else if !session.working {
                    suggestions.padding(.top, 28)
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, 32)
            .padding(.vertical, 35)
            .frame(maxWidth: .infinity)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("What would you like to know?", text: $session.question, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(3...7)
                .focused($typing)
                .disabled(session.working)
            HStack(spacing: 8) {
                Label("Read-only query", systemImage: "lock")
                    .font(.subheadline)
                    .foregroundStyle(ShepherdPalette.secondary)
                Spacer()
                if session.working { ProgressView().controlSize(.small) }
                Button { Task { await session.ask() } } label: {
                    Label(session.working ? "Asking…" : "Ask", systemImage: "arrow.up")
                }
                .disabled(!session.canSubmit)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(ShepherdActionStyle())
            }
        }
        .shepherdPanel()
        .overlay {
            if typing {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(ShepherdPalette.accent, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Try a question").font(.headline)
            ForEach(examples, id: \.self) { example in
                Button {
                    session.question = example
                    typing = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.left").foregroundStyle(ShepherdPalette.accent)
                        Text(example).multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.failed ? "Query failed" : "Answer").font(.title2.weight(.semibold))
            Text(session.answer).textSelection(.enabled)
            if !session.rows.isEmpty {
                Divider()
                DisclosureGroup("View data (\(session.rows.count))") {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(session.rows.indices, id: \.self) { index in
                            let row = session.rows[index]
                            Text(row.keys.sorted().map { "\($0): \(row[$0] ?? "")" }.joined(separator: ", "))
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            if !session.sql.isEmpty {
                Divider()
                DisclosureGroup("View SQL") {
                    Text(session.sql).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }
}
