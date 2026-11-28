import AppKit
import GCPBarCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: MonitorStore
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
        TabView {
            profileTab
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }

            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .padding(16)
        .onAppear(perform: syncFromStore)
        .onChange(of: store.activeProfileID) { _ in
            syncFromStore()
        }
    }

    private var profileTab: some View {
        Form {
            Section("Active Profile") {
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
                }

                HStack {
                    Button("Add Service Account Profile...") {
                        importServiceAccount(attachToProfileID: nil)
                    }
                    if let active = store.activeProfile {
                        if active.isDiscovered {
                            if case .serviceAccount(_, let email) = store.effectiveAuthMode(for: active) {
                                Button("Remove Attached Key") {
                                    Task {
                                        await store.detachServiceAccount(fromProfileID: active.id)
                                        statusMessage = "Detached Service Account key (\(email))."
                                    }
                                }
                            } else {
                                Button("Attach Service Account Key...") {
                                    importServiceAccount(attachToProfileID: active.id)
                                }
                            }
                        } else {
                            Button("Delete Profile", role: .destructive) {
                                Task {
                                    await store.removeServiceAccountProfile(active.id)
                                    statusMessage = "Removed profile."
                                }
                            }
                        }
                    }
                }
            }

            if store.activeProfile != nil {
                Section("BigQuery Billing Export") {
                    TextField("Table (project.dataset.table)", text: $bigQueryTable)
                        .textFieldStyle(.roundedBorder)
                    TextField("Query Project ID (optional)", text: $bigQueryQueryProjectID)
                        .textFieldStyle(.roundedBorder)
                }

                Section("Credits Tracker (optional)") {
                    Picker("Credit Type", selection: $creditGrantMode) {
                        ForEach(CreditGrantMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        TextField(
                            creditGrantMode == .monthly
                                ? "Monthly Allowance in USD (e.g. 10 or 100)"
                                : "Starting Credit Grant in USD (e.g. 300)",
                            text: $creditGrantAmountString
                        )
                        .textFieldStyle(.roundedBorder)

                        if creditGrantMode == .monthly {
                            Button("$10") { creditGrantAmountString = "10.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("$100") { creditGrantAmountString = "100.00" }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }

                    if creditGrantMode == .oneTime {
                        TextField("Grant Start Date (YYYY-MM-DD)", text: $creditGrantStartDate)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Section("Compute Engine Estimator") {
                    TextField("VM Name Prefix (blank = all VMs)", text: $vmNamePrefix)
                        .textFieldStyle(.roundedBorder)
                    TextField("Estimated Hourly Rate (USD)", text: $hourlyRateString)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Button("Save Profile Settings") {
                        saveProfileSettings()
                    }
                    .buttonStyle(.borderedProminent)

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Section("Refresh Intervals") {
                Stepper(
                    "BigQuery refresh: every \(bigQueryRefreshMinutes) min",
                    value: $bigQueryRefreshMinutes,
                    in: 5...120,
                    step: 5
                )
                Stepper(
                    "Compute refresh: every \(computeRefreshMinutes) min",
                    value: $computeRefreshMinutes,
                    in: 1...60,
                    step: 1
                )
            }

            Section("System") {
                TextField("Custom gcloud Path (optional)", text: $customGCloudPath)
                    .textFieldStyle(.roundedBorder)

                Toggle("Launch at login", isOn: $launchAtLogin)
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

            Section("Updates (v\(store.currentVersion))") {
                Toggle("Automatically check for updates", isOn: $automaticallyCheckForUpdates)
                Toggle("Automatically install updates", isOn: $automaticallyInstallUpdates)
                    .disabled(!automaticallyCheckForUpdates)

                HStack(spacing: 8) {
                    Button("Check for Updates") {
                        Task { await store.checkForUpdates(manual: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    switch store.updateState {
                    case .idle:
                        EmptyView()
                    case .checking:
                        ProgressView().controlSize(.small)
                    case .upToDate(let version):
                        Text("Up to date (v\(version))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .available(let release):
                        Button("Install \(release.tagName)") {
                            Task { await store.installAvailableUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    case .downloading, .installing:
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.small)
                            Text("Installing...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .failed(let message):
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
            }

            HStack {
                Button("Save General Settings") {
                    let updated = GlobalSettings(
                        bigQueryRefreshMinutes: bigQueryRefreshMinutes,
                        computeRefreshMinutes: computeRefreshMinutes,
                        customGCloudPath: customGCloudPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? nil
                            : customGCloudPath.trimmingCharacters(in: .whitespacesAndNewlines),
                        automaticallyCheckForUpdates: automaticallyCheckForUpdates,
                        automaticallyInstallUpdates: automaticallyCheckForUpdates && automaticallyInstallUpdates
                    )
                    store.updateGlobalSettings(updated)
                    statusMessage = "General settings saved."
                    errorMessage = nil
                }
                .buttonStyle(.borderedProminent)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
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
                    let validated = try CreditGrantConfig.oneTime(amount: amount, startDate: trimmedGrantStart)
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

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let data = try Data(contentsOf: url)
            Task {
                do {
                    try await store.importServiceAccountJSON(data: data, attachToProfileID: attachToProfileID)
                    statusMessage = "Service Account key imported to Keychain."
                    errorMessage = nil
                    syncFromStore()
                } catch {
                    errorMessage = "Failed to import Service Account key: \(error.localizedDescription)"
                    statusMessage = nil
                }
            }
        } catch {
            errorMessage = "Could not read file: \(error.localizedDescription)"
            statusMessage = nil
        }
    }
}
