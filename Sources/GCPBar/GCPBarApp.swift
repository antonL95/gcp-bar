import AppKit
import GCPBarCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: MonitorStore?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let monitorStore = MonitorStore()
        store = monitorStore
        statusBarController = StatusBarController(store: monitorStore)
        monitorStore.startPolling()
        Task {
            await monitorStore.refreshNow()
        }
    }
}

@main
struct GCPBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
