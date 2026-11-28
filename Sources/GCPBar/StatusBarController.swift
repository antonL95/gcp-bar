import AppKit
import Combine
import GCPBarCore
import SwiftUI

enum PopoverPage: Equatable {
    case dashboard
    case settings
}

enum SettingsTab: String, CaseIterable {
    case profile = "Profile"
    case general = "General"
}

@MainActor
final class PopoverNavigationState: ObservableObject {
    @Published var page: PopoverPage = .dashboard
    @Published var settingsTab: SettingsTab = .profile

    func showDashboard() {
        page = .dashboard
    }

    func showSettings(tab: SettingsTab = .profile) {
        settingsTab = tab
        page = .settings
    }
}

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let store: MonitorStore
    private let navigation = PopoverNavigationState()
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    init(store: MonitorStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusButton()
        observeStore()
    }

    private func configurePopover() {
        popover.contentSize = NSSize(width: 372, height: 490)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: PopoverView(
                store: store,
                navigation: navigation,
                onModalPresentationChanged: { [weak self] isPresenting in
                    self?.setPopoverModalPresentation(isPresenting)
                }
            )
            .frame(width: 372, height: 490)
        )
    }

    private func setPopoverModalPresentation(_ isPresenting: Bool) {
        popover.behavior = isPresenting ? .applicationDefined : .transient
        if !isPresenting && popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusButton()
    }

    private func observeStore() {
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateStatusButton()
                }
            }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let symbolName = store.menuBarNeedsAttention ? "exclamationmark.triangle.fill" : "cloud.fill"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "GCP Bar")
        image?.isTemplate = true
        button.image = image

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.attributedTitle = NSAttributedString(
            string: " \(store.menuBarTitle)",
            attributes: [.font: font]
        )
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(relativeTo: sender)
            return
        }

        let isRightClick = event.type == .rightMouseUp ||
            (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            if popover.isShown {
                popover.performClose(sender)
            }
            showContextMenu(from: sender)
        } else {
            togglePopover(relativeTo: sender)
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(button)
        } else {
            navigation.showDashboard()
            showPopover(relativeTo: button)
        }
    }

    private func showPopover(relativeTo button: NSStatusBarButton) {
        NSApp.activate(ignoringOtherApps: true)
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.delegate = self

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "Check for Updates...", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let consoleItem = NSMenuItem(title: "Open Billing Console", action: #selector(openBillingConsole), keyEquivalent: "")
        consoleItem.target = self
        menu.addItem(consoleItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit GCP Bar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    @objc private func refreshNow() {
        Task { await store.refreshNow() }
    }

    @objc private func checkForUpdates() {
        Task {
            await store.checkForUpdates(manual: true)
            if case .available = store.updateState {
                navigation.showDashboard()
                if let button = statusItem.button {
                    showPopover(relativeTo: button)
                }
            } else {
                showSettingsInPopover(tab: .general)
            }
        }
    }

    @objc func openSettings() {
        showSettingsInPopover(tab: .profile)
    }

    private func showSettingsInPopover(tab: SettingsTab) {
        navigation.showSettings(tab: tab)
        if let button = statusItem.button {
            showPopover(relativeTo: button)
        }
    }

    @objc private func openBillingConsole() {
        if let url = URL(string: "https://console.cloud.google.com/billing") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
