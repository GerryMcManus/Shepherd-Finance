import SwiftUI

enum FinanceSection: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case transactions = "Transactions"
    case portfolio = "Portfolio"
    case analyst = "Analyst"
    case goals = "Goals"
    case security = "Security"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .transactions: "arrow.left.arrow.right"
        case .portfolio: "chart.pie"
        case .analyst: "waveform"
        case .goals: "flag"
        case .security: "lock.shield"
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var state: AppState
    @State var selection = FinanceSection.dashboard
    // Keep work in progress when moving between sections.
    @State private var search = ""
    @State private var analyst = AnalystSession(toolbox: .live, changes: DatabaseManager.shared, goals: DatabaseManager.shared)
    @State private var reports = ReportSession()
    @State private var goals = GoalsSession()
    @State private var growth = GrowthSession()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                switch selection {
                case .dashboard: DashboardView(selection: $selection, transactionQuery: $search)
                case .transactions: TransactionsView(query: $search)
                case .portfolio: PortfolioView(growth: growth)
                case .analyst: AnalystChatView(session: analyst, ledgerChanged: { await state.refresh() }, reports: reports)
                case .goals: GoalsView(session: goals)
                case .security: SecurityView()
                }
            }
            .frame(maxWidth: 1240, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity)
            .foregroundStyle(ShepherdPalette.ink)
        }
        .background(ShepherdPalette.canvas)
        .frame(minWidth: 900, idealWidth: 1090, minHeight: 620, idealHeight: 725)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ShepherdMark(size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shepherd")
                        .font(.system(size: 22, weight: .semibold, design: .serif))
                        .foregroundStyle(ShepherdPalette.cream)
                    Text("FINANCE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(2.7)
                        .foregroundStyle(ShepherdPalette.sunset)
                }
                .accessibilityElement(children: .combine)
            }
            .padding(.leading, 4)
            .padding(.bottom, 24)

            ForEach(Array(FinanceSection.allCases.enumerated()), id: \.element) { index, section in
                if section == .security {
                    Spacer()
                    Divider().overlay(.white.opacity(0.12)).padding(.bottom, 8)
                }
                let selected = section == selection
                Button { selection = section } label: {
                    HStack(spacing: 12) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(selected ? ShepherdPalette.sunset : .white.opacity(0.72))
                            .frame(width: 20)
                        Text(section.rawValue)
                            .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarButtonStyle(selected: selected))
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
        .frame(width: 206)
        .background(ShepherdPalette.midnight)
    }
}

private struct SidebarButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(configuration.isPressed ? 0.18 : selected ? 0.115 : hovering ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(ShepherdPalette.sunset).frame(width: 3, height: 20)
                }
            }
            .onHover { hovering = $0 }
    }
}
