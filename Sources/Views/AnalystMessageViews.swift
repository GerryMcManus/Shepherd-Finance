import SwiftUI

struct QuestionBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .textSelection(.enabled)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(ShepherdPalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .padding(.leading, 70)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("You asked: \(text)")
    }
}

struct ReplyRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ShepherdArtwork.head.resizable().scaledToFit()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            content
                .padding(.top, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One saved reply, worded by the model once its numbers were checked, or by the app. The detail follows.
struct AnswerView<Review: View>: View {
    let turn: ConversationTurn
    let isStale: Bool
    let canRetry: Bool
    let retry: () -> Void
    var memoryChanged = false
    /// Offered when an investigation ended early and can pick up where it stopped.
    var continueReading: (() -> Void)?
    var investigationError: String?
    /// Opens the full report. Nil when the answer has nothing calculated to report.
    var openReport: (() -> Void)?
    @ViewBuilder var review: Review
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isStale {
                Label("\(memoryChanged ? "A memory this answer used" : "Your ledger") changed after this answer. Retry to refresh it.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            switch turn.status {
            case .reviewRequired, .proposal:
                review
            case .failed:
                HStack(alignment: .center, spacing: 16) {
                    ShepherdArtwork.puzzled.resizable().scaledToFit()
                        .frame(width: 84, height: 84)
                        .accessibilityHidden(true)
                    Text(turn.answer)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .completed, .clarification, .cancelled:
                AnswerText(text: turn.answer, result: turn.evidence.count == 1 || turn.investigation != nil ? turn.evidence.first?.headline : nil)
            }
            if let notice = turn.wording?.notice {
                Label(notice, systemImage: "text.badge.checkmark")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if turn.status == .completed {
                chart
                caveats
                if let investigation = turn.investigation { progressNotice(investigation) }
                review
            }
            VStack(alignment: .leading, spacing: 10) {
                footer
                if hasDetails, showsDetails { details }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A line is drawn here when the question asked for one. Every other chart is in the report.
    @ViewBuilder private var chart: some View {
        if let line = AnswerChart.line(for: turn) {
            ReportChartView(data: line).shepherdPanel(padding: 16)
        } else if let chart = AnswerChart(turn: turn) {
            AnswerChartView(chart: chart)
            if ChartPhrase.parse(turn.question)?.kind == .line {
                Text("A line chart needs at least two months, so this shows bars.").font(.caption).foregroundStyle(ShepherdPalette.secondary)
            }
        }
    }

    private var hasDetails: Bool {
        turn.status == .completed && !(turn.evidence.isEmpty && turn.rows.isEmpty && turn.sql.isEmpty)
    }

    /// These change how far to trust the answer, so they stay visible while the details are closed.
    @ViewBuilder private var caveats: some View {
        if let warning = ToolEvidenceView.warning(turn.evidence) {
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if turn.evidence.isEmpty, !turn.sql.isEmpty {
            Label("Custom read. This total may differ from your dashboard.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(ShepherdPalette.secondary)
        }
    }

    @ViewBuilder private func progressNotice(_ investigation: Investigation) -> some View {
        if investigation.stopNotice != nil || continueReading != nil || investigationError != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let notice = investigation.stopNotice {
                    Label(notice, systemImage: investigation.canContinue ? "pause.circle" : "info.circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let investigationError {
                    Label(investigationError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let continueReading {
                    Button("Continue", systemImage: "play.fill", action: continueReading)
                        .help("Check more with a fresh limit. Finished steps are kept and not read again.")
                }
            }
            .font(.callout)
            .foregroundStyle(ShepherdPalette.secondary)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let investigation = turn.investigation {
                InvestigationEvidenceView(investigation: investigation, evidence: turn.evidence, elapsed: turn.elapsedMilliseconds)
            } else if !turn.evidence.isEmpty { ToolEvidenceView(evidence: turn.evidence) }
            if !turn.rows.isEmpty {
                DisclosureGroup(turn.truncated ? "Data (\(turn.rows.count) · partial)" : "Data (\(turn.rows.count))") {
                    Group {
                        if turn.evidence.isEmpty { customRows } else { ToolRowsView(rows: turn.rows) }
                    }
                    .padding(.top, 8)
                }
            }
            if !turn.sql.isEmpty {
                DisclosureGroup("SQL") {
                    Text(turn.sql).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel(padding: 14)
    }

    private var customRows: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(turn.rows.indices, id: \.self) { index in
                let row = turn.rows[index]
                Text(row.keys.sorted().map { "\($0): \(row[$0] ?? "")" }.joined(separator: ", "))
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if turn.status == .completed || turn.status == .clarification {
                CopyButton(text: turn.answer)
            }
            Button("Retry", systemImage: "arrow.clockwise", action: retry)
                .labelStyle(.iconOnly)
                .disabled(!canRetry)
                .help("Retry")
            if hasDetails {
                Button { showsDetails.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(turn.evidence.isEmpty ? "Details" : "Calculated by Shepherd").fontWeight(.medium)
                        Image(systemName: showsDetails ? "chevron.up" : "chevron.down").imageScale(.small)
                    }
                    .contentShape(Rectangle())
                }
                .help(showsDetails ? "Hide details" : "Show how this was calculated and the data behind it")
                .accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
            }
            if turn.status == .completed, let openReport {
                Button("Report", systemImage: "chart.bar.doc.horizontal", action: openReport)
                    .fontWeight(.medium)
                    .disabled(isStale)
                    .help(isStale ? "Retry this answer first, because it’s out of date" : "Open charts and tables you can explore, save or export")
            }
            Text(caption).lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(ShepherdPalette.secondary)
    }

    private var caption: String {
        var parts = [turn.model, turn.mode.rawValue]
        if let elapsed = turn.elapsedMilliseconds {
            parts.append("\((Double(elapsed) / 1000).formatted(.number.precision(.fractionLength(1)))) s")
        }
        parts.append(turn.updatedAt.formatted(date: .omitted, time: .shortened))
        return parts.joined(separator: " · ")
    }
}

/// Shows text exactly as saved. Merchant names can contain characters Markdown would swallow.
struct AnswerText: View {
    let text: String
    var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let result, text.hasPrefix(result) {
                Text(verbatim: result).font(.title3.weight(.semibold))
                let rest = text.dropFirst(result.count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { Text(verbatim: rest) }
            } else {
                Text(verbatim: text)
            }
        }
        .font(.system(size: 14))
        .lineSpacing(3)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy answer", systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .labelStyle(.iconOnly)
        .help(copied ? "Copied" : "Copy answer")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// Work in progress. Only app-written steps and results appear here, never unchecked model text.
struct LiveAnswerView: View {
    let steps: [AnalystProgress]
    let result: String?
    let start: ContinuousClock.Instant?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let result {
                AnswerText(text: result, result: result).transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 7) {
                if steps.isEmpty { step("Getting started", done: false) }
                ForEach(steps.indices, id: \.self) { index in
                    step(steps[index].label, done: index < steps.count - 1)
                }
            }
            if let start, !reduceMotion {
                ShepherdFetch(start: start)
                    .frame(width: 190, height: 44)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: result)
    }

    private func step(_ label: String, done: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark" : "circle.dotted")
                .foregroundStyle(done ? ShepherdPalette.inflow : ShepherdPalette.accent)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(done ? ShepherdPalette.secondary : ShepherdPalette.ink)
            if !done, let start {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(start.duration(to: .now).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
                        .monospacedDigit()
                        .foregroundStyle(ShepherdPalette.secondary)
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "In progress")
    }
}

struct SuggestionButton: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .shepherdPanel(padding: 12)
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(ShepherdPalette.accent.opacity(hovering ? 0.6 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct ComposerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Color(red: 0.75, green: 0.235, blue: 0.075), in: Circle())
            .contentShape(Circle())
            .brightness(configuration.isPressed ? -0.09 : 0)
            .opacity(enabled ? 1 : 0.4)
    }
}

struct AnalystSettingsView: View {
    @Bindable var session: AnalystSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Model settings").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Context tokens")
                    TextField("Context tokens", value: setting(\.contextTokens), format: .number)
                }
                GridRow {
                    Text("Timeout (seconds)")
                    TextField("Timeout (seconds)", value: seconds(\.timeoutSeconds), format: .number)
                }
                GridRow {
                    Text("Unload after (seconds)")
                    TextField("Unload after (seconds)", value: seconds(\.idleUnloadSeconds), format: .number)
                }
                GridRow {
                    Text("Reads per answer")
                    TextField("Reads per answer", value: Binding(
                        get: { session.settings.readLimit ?? session.mode.defaultToolBudget },
                        set: { value in var settings = session.settings; settings.readLimit = value; session.settings = settings }
                    ), format: .number)
                    .help("How many ledger reads one answer may use before it stops and offers Continue.")
                }
                GridRow {
                    Text("Answer voice")
                    TextField("Precise and concise", text: setting(\.voicePreference))
                        .accessibilityLabel("Answer voice")
                }
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .disabled(session.working)
            VStack(alignment: .leading, spacing: 3) {
                Toggle("Brief answers", isOn: $session.briefAnswers)
                Text("Shows Shepherd’s standard sentences instead of a written reply. The figures are the same.")
                    .font(.caption)
                    .foregroundStyle(ShepherdPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(session.working)
            Button("Use \(session.mode.rawValue) defaults") { session.resetSettingsForMode() }
                .disabled(session.working)
            Divider()
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                fact("Status", session.runtimeStatus.label)
                fact("Usage", session.usageNotice)
                if let elapsed = session.elapsed {
                    fact("Last request", elapsed.formatted(.units(allowed: [.seconds, .milliseconds])))
                }
            }
            Text(session.settingsNotice)
                .foregroundStyle(ShepherdPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(18)
        .frame(width: 360)
    }

    private func setting<Value>(_ path: WritableKeyPath<ModelRuntimeSettings, Value>) -> Binding<Value> {
        Binding(get: { session.settings[keyPath: path] }, set: { value in
            var settings = session.settings
            settings[keyPath: path] = value
            session.settings = settings
        })
    }

    private func seconds(_ path: WritableKeyPath<ModelRuntimeSettings, TimeInterval>) -> Binding<Int> {
        let value = setting(path)
        return Binding(get: { Int(value.wrappedValue) }, set: { value.wrappedValue = TimeInterval($0) })
    }

    private func fact(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
            Text(value).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
