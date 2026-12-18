import AppKit
import GCPBarCore
import SwiftUI

struct PopoverView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var navigation: PopoverNavigationState
    let onModalPresentationChanged: (Bool) -> Void

    var body: some View {
        Group {
            if navigation.page == .settings {
                SettingsView(
                    store: store,
                    selectedTab: $navigation.settingsTab,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            navigation.showDashboard()
                        }
                    },
                    onModalPresentationChanged: onModalPresentationChanged
                )
            } else {
                dashboardContent
            }
        }
        .onAppear {
            if store.activeProfile != nil, case .idle = store.currentMonthCompute {
                Task { await store.refreshNow(manual: false) }
            } else {
                if case .idle = store.claudeUsage { Task { await store.refreshClaudeUsage() } }
                if case .idle = store.codexUsage { Task { await store.refreshCodexUsage() } }
                if case .idle = store.antigravityUsage { Task { await store.refreshAntigravityUsage() } }
            }
        }
    }

    @ViewBuilder private var quotaCards: some View {
        SubscriptionSectionView(title: "Claude Quota", state: store.claudeUsage)
        SubscriptionSectionView(title: "Codex Quota", state: store.codexUsage)
        AntigravitySectionView(state: store.antigravityUsage)
    }

    private var dashboardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 14)

            updateBanner
                .padding(.horizontal, 14)

            if store.activeProfile == nil {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        quotaCards

                        emptyProfilesState
                            .modernCard()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        BillingSectionView(
                            state: store.popoverBilling,
                            breakdownMode: $store.breakdownMode,
                            onOpenSettings: openSettings
                        )

                        quotaCards

                        ComputeSectionView(
                            state: store.popoverCompute,
                            liveRunningVMs: store.currentMonthCompute.value?.runningVMs,
                            selectedMonth: store.selectedMonth
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            footerBar
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if store.profiles.isEmpty {
                    Label("GCP Bar", systemImage: "cloud.fill")
                        .font(.system(.headline, design: .rounded))
                } else {
                    Picker("Profile", selection: Binding(
                        get: { store.activeProfileID ?? "" },
                        set: { newID in
                            Task { await store.selectProfile(newID) }
                        }
                    )) {
                        ForEach(store.profiles) { profile in
                            Text(profile.displayName).tag(profile.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 145, alignment: .leading)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Button {
                        Task { await store.selectMonth(store.selectedMonth.previous()) }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)

                    Text(store.selectedMonth.displayName)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(minWidth: 58)

                    Button {
                        Task { await store.selectMonth(store.selectedMonth.next()) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .opacity(store.selectedMonth >= YearMonth.current() ? 0.3 : 1.0)
                    .disabled(store.selectedMonth >= YearMonth.current())
                }
                .modernPill()

                Button {
                    Task { await store.refreshNow() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(ModernIconButtonStyle())
                .help("Refresh now")

                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(ModernIconButtonStyle())
                .help("Settings")
            }

            if let profile = store.activeProfile {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Text(profile.projectID)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if case .serviceAccount = store.effectiveAuthMode(for: profile) {
                        Label("Service Account", systemImage: "key.fill")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder
    private var updateBanner: some View {
        switch store.updateState {
        case .available(let release):
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update available (\(release.tagName))")
                        .font(.caption.weight(.semibold))
                    Text("Click to download and relaunch")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Update") {
                    Task { await store.installAvailableUpdate() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            .modernCard(cornerRadius: 11)

        case .installing(let release):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing \(release.tagName)...")
                    .font(.caption.weight(.medium))
                Spacer()
            }
            .modernCard(cornerRadius: 11)

        default:
            EmptyView()
        }
    }

    private var emptyProfilesState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("No GCP profiles found", systemImage: "cloud.slash")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
            Text("Configure gcloud CLI or import a read-only Service Account JSON key in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open Settings", action: openSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let lastUpdated = lastUpdatedDate {
                HStack(spacing: 4) {
                    Circle()
                        .fill(store.menuBarNeedsAttention ? Color.orange : Color.green)
                        .frame(width: 6, height: 6)
                    Text("Updated \(lastUpdated, style: .relative) ago")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Ready")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                if let url = URL(string: "https://console.cloud.google.com/billing") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Console", systemImage: "arrow.up.right")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)

            Text("·")
                .foregroundStyle(.quaternary)

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var lastUpdatedDate: Date? {
        let dates = [
            store.popoverBilling.value?.fetchedAt,
            store.popoverCompute.value?.fetchedAt,
            store.claudeUsage.value?.fetchedAt,
            store.codexUsage.value?.fetchedAt,
            store.antigravityUsage.value?.fetchedAt
        ].compactMap { $0 }
        return dates.max()
    }

    private func openSettings() {
        withAnimation(.easeInOut(duration: 0.16)) {
            navigation.showSettings()
        }
    }
}
