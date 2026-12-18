import AppKit
import GCPBarCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: MonitorStore
    @Binding var selectedTab: SettingsTab
    let onBack: () -> Void
    let onModalPresentationChanged: (Bool) -> Void

    @State private var draft = ProfileSettingsDraft(ProfileSettings())
    @State private var bigQueryRefreshMinutes = 15
    @State private var computeRefreshMinutes = 5
    @State private var antigravityRefreshMinutes = 5
    @State private var customGCloudPath = ""
    @State private var customAgyPath = ""
    @State private var customClaudePath = ""
    @State private var customCodexPath = ""
    @State private var automaticallyCheckForUpdates = true
    @State private var automaticallyInstallUpdates = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var feedback: SettingsFeedback?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    if selectedTab == .profile {
                        profileContent
                    } else {
                        generalContent
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footerBar
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .onAppear(perform: syncFromStore)
        .onChange(of: store.activeProfileID) { _ in
            syncFromStore()
        }
        .onChange(of: selectedTab) { _ in
            feedback = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(ModernIconButtonStyle())
            .help("Back")

            Text("Settings")
                .font(.system(.headline, design: .rounded))

            Spacer()

            Picker("Settings Tab", selection: $selectedTab) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .frame(width: 142)
        }
    }

    @ViewBuilder
    private var profileContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Active Profile", systemImage: "person.crop.circle.fill")

            if !store.profiles.isEmpty {
                Picker("Profile", selection: Binding(
                    get: { store.activeProfileID ?? "" },
                    set: { newID in
                        Task { await store.selectProfile(newID) }
                    }
                )) {
                    ForEach(store.profiles) { profile in
                        Text("\(profile.displayName) (\(profile.projectID))").tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Button("Add Service Account...") {
                    importServiceAccount(attachToProfileID: nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let active = store.activeProfile {
                    if active.isDiscovered {
                        if case .serviceAccount(_, let email) = store.effectiveAuthMode(for: active) {
                            Button("Remove Key") {
                                Task {
                                    await store.detachServiceAccount(fromProfileID: active.id)
                                    feedback = .success("Detached key (\(email)).")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button("Attach Key...") {
                                importServiceAccount(attachToProfileID: active.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Button("Delete", role: .destructive) {
                            Task {
                                await store.removeServiceAccountProfile(active.id)
                                feedback = .success("Removed profile.")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .modernCard()

        if store.activeProfile != nil {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("BigQuery Billing Export", systemImage: "tablecells.fill")

                labeledField("Table") {
                    TextField("project.dataset.table", text: $draft.bigQueryTable)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                labeledField("Query Project ID (optional)") {
                    TextField("Defaults to profile project", text: $draft.bigQueryQueryProjectID)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
            .modernCard()

            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("Credits Tracker (optional)", systemImage: "giftcard.fill")

                Picker("Credit Type", selection: $draft.creditGrantMode) {
                    ForEach(CreditGrantMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)

                labeledField(
                    draft.creditGrantMode == .monthly
                        ? "Monthly Allowance (USD)"
                        : "Starting Credit Grant (USD)"
                ) {
                    HStack(spacing: 6) {
                        TextField(
                            draft.creditGrantMode == .monthly ? "e.g. 10 or 100" : "e.g. 300",
                            text: $draft.creditGrantAmount
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                        if draft.creditGrantMode == .monthly {
                            Button("$10") { draft.creditGrantAmount = "10.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("$100") { draft.creditGrantAmount = "100.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }

                if draft.creditGrantMode == .oneTime {
                    labeledField("Grant Start Date") {
                        TextField("YYYY-MM-DD", text: $draft.creditGrantStartDate)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                    }
                }
            }
            .modernCard()

            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("Compute Engine Estimator", systemImage: "cpu.fill")

                labeledField("VM Name Prefix (blank = all VMs)") {
                    TextField("e.g. ghr-", text: $draft.vmNamePrefix)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                labeledField("Estimated Hourly Rate (USD)") {
                    TextField("0.059", text: $draft.hourlyRate)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
            .modernCard()
        }
    }

    @ViewBuilder
    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Refresh Intervals", systemImage: "arrow.clockwise")

            HStack {
                Text("BigQuery")
                    .font(.caption)
                Spacer()
                Stepper(
                    "\(bigQueryRefreshMinutes) min",
                    value: $bigQueryRefreshMinutes,
                    in: 5...120,
                    step: 5
                )
                .font(.caption)
                .monospacedDigit()
                .controlSize(.small)
            }

            HStack {
                Text("Compute Engine")
                    .font(.caption)
                Spacer()
                Stepper(
                    "\(computeRefreshMinutes) min",
                    value: $computeRefreshMinutes,
                    in: 1...60,
                    step: 1
                )
                .font(.caption)
                .monospacedDigit()
                .controlSize(.small)
            }

            HStack {
                Text("Quota refresh")
                    .font(.caption)
                Spacer()
                Stepper(
                    "\(antigravityRefreshMinutes) min",
                    value: $antigravityRefreshMinutes,
                    in: 1...60,
                    step: 1
                )
                .font(.caption)
                .monospacedDigit()
                .controlSize(.small)
            }

            Text("Applies to Claude, Codex and Antigravity.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .modernCard()

        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("System", systemImage: "desktopcomputer")

            labeledField("Custom gcloud Path (optional)") {
                TextField("/opt/homebrew/bin/gcloud", text: $customGCloudPath)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            labeledField("Custom agy Path (optional)") {
                TextField("~/.local/bin/agy", text: $customAgyPath)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            labeledField("Custom claude Path (optional)") {
                TextField("~/.local/bin/claude", text: $customClaudePath)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            labeledField("Custom codex Path (optional)") {
                TextField("~/.local/bin/codex", text: $customCodexPath)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            Toggle("Launch at login", isOn: $launchAtLogin)
                .font(.caption)
                .controlSize(.small)
                .onChange(of: launchAtLogin) { enabled in
                    do {
                        if enabled {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                        if case .failure = feedback {
                            feedback = nil
                        }
                    } catch {
                        feedback = .failure("Could not update Launch at Login: \(error.localizedDescription)")
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
        }
        .modernCard()

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("Updates", systemImage: "arrow.down.circle.fill")
                Spacer()
                Text("v\(store.currentVersion)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Toggle("Automatically check for updates", isOn: $automaticallyCheckForUpdates)
                .font(.caption)
                .controlSize(.small)

            Toggle("Automatically install updates", isOn: $automaticallyInstallUpdates)
                .font(.caption)
                .controlSize(.small)
                .disabled(!automaticallyCheckForUpdates)

            HStack(spacing: 8) {
                Button("Check for Updates") {
                    Task { await store.checkForUpdates(manual: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.updateState.isBusy)

                switch store.updateState {
                case .idle:
                    EmptyView()
                case .checking:
                    ProgressView().controlSize(.small)
                case .upToDate(let version):
                    Text("Up to date (v\(version))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .available(let release):
                    Button("Install \(release.tagName)") {
                        Task { await store.installAvailableUpdate() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                case .installing:
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small)
                        Text("Installing...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                case .failed(let message):
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
        }
        .modernCard()
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            switch feedback {
            case .failure(let message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            case .success(let message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .lineLimit(1)
            case .none:
                EmptyView()
            }

            Spacer()

            if selectedTab == .profile {
                if store.activeProfile != nil {
                    Button("Save Profile") {
                        saveProfileSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                Button("Save General") {
                    saveGeneralSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 4)
    }

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(.caption, design: .rounded, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func syncFromStore() {
        draft = ProfileSettingsDraft(store.activeProfileSettings)

        let global = store.globalSettings
        bigQueryRefreshMinutes = global.bigQueryRefreshMinutes
        computeRefreshMinutes = global.computeRefreshMinutes
        antigravityRefreshMinutes = global.antigravityRefreshMinutes
        customGCloudPath = global.customGCloudPath ?? ""
        customAgyPath = global.customAgyPath ?? ""
        customClaudePath = global.customClaudePath ?? ""
        customCodexPath = global.customCodexPath ?? ""
        automaticallyCheckForUpdates = global.automaticallyCheckForUpdates
        automaticallyInstallUpdates = global.automaticallyInstallUpdates
        launchAtLogin = SMAppService.mainApp.status == .enabled
        feedback = nil
    }

    private func saveGeneralSettings() {
        let trimmedGCloud = customGCloudPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAgy = customAgyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClaude = customClaudePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCodex = customCodexPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = GlobalSettings(
            bigQueryRefreshMinutes: bigQueryRefreshMinutes,
            computeRefreshMinutes: computeRefreshMinutes,
            antigravityRefreshMinutes: antigravityRefreshMinutes,
            customGCloudPath: trimmedGCloud.isEmpty ? nil : trimmedGCloud,
            customAgyPath: trimmedAgy.isEmpty ? nil : trimmedAgy,
            customClaudePath: trimmedClaude.isEmpty ? nil : trimmedClaude,
            customCodexPath: trimmedCodex.isEmpty ? nil : trimmedCodex,
            automaticallyCheckForUpdates: automaticallyCheckForUpdates,
            automaticallyInstallUpdates: automaticallyCheckForUpdates && automaticallyInstallUpdates
        )
        store.updateGlobalSettings(updated)
        feedback = .success("General settings saved.")
    }

    private func saveProfileSettings() {
        let settings: ProfileSettings
        do {
            settings = try draft.applying(to: store.activeProfileSettings)
        } catch {
            feedback = .failure(error.errorDescription ?? "Could not save settings.")
            return
        }

        feedback = .success("Saved.")
        Task {
            await store.updateActiveProfileSettings(settings)
        }
    }

    private func importServiceAccount(attachToProfileID: String?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Select GCP Service Account JSON Key"

        onModalPresentationChanged(true)
        let response = panel.runModal()
        onModalPresentationChanged(false)

        guard response == .OK, let url = panel.url else {
            return
        }

        do {
            let data = try Data(contentsOf: url)
            Task {
                do {
                    try await store.importServiceAccountJSON(data: data, attachToProfileID: attachToProfileID)
                    feedback = .success("Service Account key imported.")
                    syncFromStore()
                } catch {
                    feedback = .failure("Failed to import key: \(error.localizedDescription)")
                }
            }
        } catch {
            feedback = .failure("Could not read file: \(error.localizedDescription)")
        }
    }
}

private enum SettingsFeedback: Equatable {
    case success(String)
    case failure(String)
}
