import SwiftUI

@main
struct LocalFinanceApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Shepherd Finance") {
            Group {
                if state.isUnlocked { MainView().environmentObject(state) }
                else { LockScreenView().environmentObject(state) }
            }
            .task { await state.prepare() }
            .alert("Shepherd Finance", isPresented: Binding(get: { state.errorMessage != nil || state.notice != nil }, set: { if !$0 { state.errorMessage = nil; state.notice = nil } })) { Button("OK") { state.errorMessage = nil; state.notice = nil } } message: { Text(state.errorMessage ?? state.notice ?? "") }
        }
        .windowResizability(.contentSize)
    }
}

struct MainView: View {
    var body: some View {
        TabView {
            DashboardView().tabItem { Label("Dashboard", systemImage: "chart.line.uptrend.xyaxis") }
            TransactionsView().tabItem { Label("Transactions", systemImage: "list.bullet.rectangle") }
            PortfolioView().tabItem { Label("Portfolio", systemImage: "chart.pie") }
            AnalystChatView().tabItem { Label("Analyst", systemImage: "sparkles") }
            SecurityView().tabItem { Label("Security", systemImage: "key") }
        }.frame(minWidth: 900, minHeight: 620)
    }
}
