import AppKit
import GCPBarCore
import SwiftUI

struct PopoverView: View {
    @ObservedObject var store: MonitorStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            if store.activeProfile == nil {
                emptyProfilesState
                    .padding(16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        BillingSectionView(
                            state: store.popoverBilling,
                            breakdownMode: $store.breakdownMode,
                            onOpenSettings: openSettings
                        )

                        Divider()

                        ComputeSectionView(
                            state: store.popoverCompute,
                            liveRunningVMs: store.currentMonthCompute.value?.runningVMs ?? [],
                            selectedMonth: store.selectedMonth
                        )
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            footerBar
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .onAppear {
            if case .idle = store.currentMonthCompute {
                Task { await store.refreshNow() }
            }
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if store.profiles.isEmpty {
                    Text("GCP Bar")
                        .font(.headline)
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
                    .frame(maxWidth: 165, alignment: .leading)
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        Task { await store.selectMonth(store.selectedMonth.previous()) }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)

                    Text(store.selectedMonth.displayName)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .frame(minWidth: 62)

                    Button {
                        Task { await store.selectMonth(store.selectedMonth.next()) }
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.selectedMonth >= YearMonth.current())
                }

                Button {
                    Task { await store.refreshNow() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderless)
                .help("Refresh now")

                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings")
            }

            if let profile = store.activeProfile {
                HStack(spacing: 6) {
                    Text(profile.projectID)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if case .serviceAccount = store.effectiveAuthMode(for: profile) {
                        Text("Service Account")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private var emptyProfilesState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No GCP profiles found")
                .font(.subheadline.weight(.semibold))
            Text("Configure gcloud CLI or import a read-only Service Account JSON key in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open Settings", action: openSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private var footerBar: some View {
        HStack {
            if let lastUpdated = lastUpdatedDate {
                Text("Updated \(lastUpdated, style: .relative) ago")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("Ready")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Billing Console") {
                if let url = URL(string: "https://console.cloud.google.com/billing") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.link)
            .font(.caption)

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var lastUpdatedDate: Date? {
        let dates = [
            store.popoverBilling.value?.fetchedAt,
            store.popoverCompute.value?.fetchedAt
        ].compactMap { $0 }
        return dates.max()
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "settings")
    }
}
