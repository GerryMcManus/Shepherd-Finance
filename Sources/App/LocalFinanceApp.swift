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
            .tint(ShepherdPalette.accent)
            .task { await state.prepare() }
            .alert("Shepherd Finance", isPresented: Binding(get: { state.errorMessage != nil || state.notice != nil }, set: { if !$0 { state.errorMessage = nil; state.notice = nil } })) { Button("OK") { state.errorMessage = nil; state.notice = nil } } message: { Text(state.errorMessage ?? state.notice ?? "") }
        }
        .windowResizability(.contentSize)
    }
}
