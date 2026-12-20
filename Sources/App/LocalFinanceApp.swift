import AppKit
import SwiftUI

@main
struct LocalFinanceApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Shepherd Finance", id: "main") {
            Group {
                if state.isUnlocked { MainView().environmentObject(state) }
                else { LockScreenView().environmentObject(state) }
            }
            .tint(ShepherdPalette.accent)
            .task { await state.prepare() }
            .alert("Shepherd Finance", isPresented: Binding(get: { state.errorMessage != nil || state.notice != nil }, set: { if !$0 { state.errorMessage = nil; state.notice = nil } })) { Button("OK") { state.errorMessage = nil; state.notice = nil } } message: { Text(state.errorMessage ?? state.notice ?? "") }
        }
        .windowResizability(.contentSize)

        MenuBarExtra(state.isUnlocked ? "Shepherd Finance" : "Shepherd Finance — Locked", systemImage: state.isUnlocked ? "chart.line.uptrend.xyaxis" : "lock.fill") {
            MenuBarMenu()
                .environmentObject(state)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuBarMenu: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Shepherd Finance") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }

        Divider()

        if state.isUnlocked {
            Text("Unlocked")
            Button("Sync Gmail Transactions") {
                Task { state.notice = await state.syncTransactions() }
            }
            .disabled(state.syncingMail)
        } else {
            Text("Locked")
        }

        Divider()

        Button("Quit Shepherd Finance") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
