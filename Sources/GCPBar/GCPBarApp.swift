import AppKit
import GCPBarCore
import SwiftUI

@main
struct GCPBarApp: App {
    @StateObject private var store: MonitorStore

    init() {
        let monitorStore = MonitorStore()
        _store = StateObject(wrappedValue: monitorStore)
        monitorStore.startPolling()
        Task { @MainActor in
            await monitorStore.refreshNow()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
                .frame(width: 372, height: 490)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: store.menuBarNeedsAttention ? "exclamationmark.triangle.fill" : "cloud.fill")
                Text(store.menuBarTitle)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)

        Window("GCP Bar Settings", id: "settings") {
            SettingsView(store: store)
                .frame(width: 480, height: 480)
        }
        .windowResizability(.contentSize)
    }
}
