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

    @State private var bigQueryTable = ""
    @State private var bigQueryQueryProjectID = ""
    @State private var creditGrantMode: CreditGrantMode = .monthly
    @State private var creditGrantAmountString = ""
    @State private var creditGrantStartDate = ""
    @State private var vmNamePrefix = ""
    @State private var hourlyRateString = "0.059"
    @State private var bigQueryRefreshMinutes = 15
    @State private var computeRefreshMinutes = 5
    @State private var customGCloudPath = ""
    @State private var automaticallyCheckForUpdates = true
    @State private var automaticallyInstallUpdates = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var statusMessage: String?
    @State private var errorMessage: String?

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
            statusMessage = nil
            errorMessage = nil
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
                                    statusMessage = "Detached key (\(email))."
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
                                statusMessage = "Removed profile."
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
                    TextField("project.dataset.table", text: $bigQueryTable)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                labeledField("Query Project ID (optional)") {
                    TextField("Defaults to profile project", text: $bigQueryQueryProjectID)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
            .modernCard()

            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("Credits Tracker (optional)", systemImage: "giftcard.fill")

                Picker("Credit Type", selection: $creditGrantMode) {
                    ForEach(CreditGrantMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)

                labeledField(
                    creditGrantMode == .monthly
                        ? "Monthly Allowance (USD)"
                        : "Starting Credit Grant (USD)"
                ) {
                    HStack(spacing: 6) {
                        TextField(
                            creditGrantMode == .monthly ? "e.g. 10 or 100" : "e.g. 300",
                            text: $creditGrantAmountString
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                        if creditGrantMode == .monthly {
                            Button("$10") { creditGrantAmountString = "10.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("$100") { creditGrantAmountString = "100.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }

                if creditGrantMode == .oneTime {
                    labeledField("Grant Start Date") {
                        TextField("YYYY-MM-DD", text: $creditGrantStartDate)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                    }
                }
            }
            .modernCard()

            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("Compute Engine Estimator", systemImage: "cpu.fill")

                labeledField("VM Name Prefix (blank = all VMs)") {
                    TextField("e.g. ghr-", text: $vmNamePrefix)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                labeledField("Estimated Hourly Rate (USD)") {
                    TextField("0.059", text: $hourlyRateString)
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
        }
        .modernCard()

        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("System", systemImage: "desktopcomputer")

            labeledField("Custom gcloud Path (optional)") {
                TextField("/opt/homebrew/bin/gcloud", text: $customGCloudPath)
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
                        errorMessage = nil
                    } catch {
                        errorMessage = "Could not update Launch at Login: \(error.localizedDescription)"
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
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let statusMessage {
                Text(statusMessage)
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .lineLimit(1)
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
        let profileSettings = store.activeProfileSettings
        bigQueryTable = profileSettings.bigQueryTable ?? ""
        bigQueryQueryProjectID = profileSettings.bigQueryQueryProjectID ?? ""
        creditGrantMode = profileSettings.creditGrantMode
        creditGrantAmountString = profileSettings.creditGrantAmount.map { String(format: "%.2f", $0) } ?? ""
        creditGrantStartDate = profileSettings.creditGrantStartDate ?? ""
        vmNamePrefix = profileSettings.vmNamePrefix
        hourlyRateString = String(format: "%.3f", profileSettings.estimatedHourlyRateUSD)

        let global = store.globalSettings
        bigQueryRefreshMinutes = global.bigQueryRefreshMinutes
        computeRefreshMinutes = global.computeRefreshMinutes
        customGCloudPath = global.customGCloudPath ?? ""
        automaticallyCheckForUpdates = global.automaticallyCheckForUpdates
        automaticallyInstallUpdates = global.automaticallyInstallUpdates
        launchAtLogin = SMAppService.mainApp.status == .enabled
        statusMessage = nil
        errorMessage = nil
    }

    private func saveGeneralSettings() {
        let trimmedGCloud = customGCloudPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = GlobalSettings(
            bigQueryRefreshMinutes: bigQueryRefreshMinutes,
            computeRefreshMinutes: computeRefreshMinutes,
            customGCloudPath: trimmedGCloud.isEmpty ? nil : trimmedGCloud,
            automaticallyCheckForUpdates: automaticallyCheckForUpdates,
            automaticallyInstallUpdates: automaticallyCheckForUpdates && automaticallyInstallUpdates
        )
        store.updateGlobalSettings(updated)
        statusMessage = "General settings saved."
        errorMessage = nil
    }

    private func saveProfileSettings() {
        let trimmedTable = bigQueryTable.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTable.isEmpty {
            do {
                _ = try BigQueryTableReference(rawValue: trimmedTable)
            } catch {
                errorMessage = "Invalid BigQuery table format. Use project.dataset.table."
                statusMessage = nil
                return
            }
        }

        guard let rate = Double(hourlyRateString.trimmingCharacters(in: .whitespacesAndNewlines)), rate >= 0 else {
            errorMessage = "Hourly rate must be a non-negative number."
            statusMessage = nil
            return
        }

        let trimmedGrantAmount = creditGrantAmountString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGrantStart = creditGrantStartDate.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedGrantAmount: Double?
        var parsedGrantStart: String?

        if !trimmedGrantAmount.isEmpty || (creditGrantMode == .oneTime && !trimmedGrantStart.isEmpty) {
            guard let amount = Double(trimmedGrantAmount), amount > 0 else {
                errorMessage = "Credit allowance must be a positive number."
                statusMessage = nil
                return
            }
            switch creditGrantMode {
            case .monthly:
                parsedGrantAmount = amount
                parsedGrantStart = nil
            case .oneTime:
                do {
                    let validated = try CreditGrantConfig(mode: .oneTime, amount: amount, startDate: trimmedGrantStart)
                    parsedGrantAmount = validated.amount
                    parsedGrantStart = validated.startDate
                } catch {
                    errorMessage = "Grant start date must be a valid YYYY-MM-DD date."
                    statusMessage = nil
                    return
                }
            }
        }

        let trimmedQueryProject = bigQueryQueryProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        var settings = store.activeProfileSettings
        settings.bigQueryTable = trimmedTable.isEmpty ? nil : trimmedTable
        settings.bigQueryQueryProjectID = trimmedQueryProject.isEmpty ? nil : trimmedQueryProject
        settings.creditGrantMode = creditGrantMode
        settings.creditGrantAmount = parsedGrantAmount
        settings.creditGrantStartDate = parsedGrantStart
        settings.vmNamePrefix = vmNamePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.estimatedHourlyRateUSD = rate

        errorMessage = nil
        statusMessage = "Saved."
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
                    statusMessage = "Service Account key imported."
                    errorMessage = nil
                    syncFromStore()
                } catch {
                    errorMessage = "Failed to import key: \(error.localizedDescription)"
                    statusMessage = nil
                }
            }
        } catch {
            errorMessage = "Could not read file: \(error.localizedDescription)"
            statusMessage = nil
        }
    }
}
