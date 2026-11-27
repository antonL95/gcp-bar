import Combine
import Foundation

public enum SectionState<Value: Equatable & Sendable>: Equatable, Sendable {
    case idle
    case unconfigured
    case loading(previous: Value?)
    case loaded(Value)
    case stale(Value, errorMessage: String)
    case failed(errorMessage: String, reauthCommand: String?)

    public var value: Value? {
        switch self {
        case .loaded(let value), .stale(let value, _):
            return value
        case .loading(let previous):
            return previous
        case .idle, .unconfigured, .failed:
            return nil
        }
    }

    public var isLoading: Bool {
        if case .loading = self {
            return true
        }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

@MainActor
public final class MonitorStore: ObservableObject {
    @Published public private(set) var profiles: [Profile] = []
    @Published public private(set) var activeProfileID: String?
    @Published public private(set) var selectedMonth: YearMonth
    @Published public var breakdownMode: BillingBreakdownMode = .byProject
    @Published public private(set) var currentMonthBilling: SectionState<BillingSnapshot> = .idle
    @Published public private(set) var currentMonthCompute: SectionState<ComputeSnapshot> = .idle
    @Published public private(set) var popoverBilling: SectionState<BillingSnapshot> = .idle
    @Published public private(set) var popoverCompute: SectionState<ComputeSnapshot> = .idle
    @Published public private(set) var globalSettings: GlobalSettings

    private let profileStore: ProfileStore
    private let keychain: KeychainStoring
    private let tokenProvider: AccessTokenProviding
    private let billingClient: BigQueryBillingFetching
    private let computeClient: ComputeEngineFetching
    private let discoveredProfilesProvider: @Sendable () -> [Profile]
    private var billingPollingTask: Task<Void, Never>?
    private var computePollingTask: Task<Void, Never>?

    public init(
        profileStore: ProfileStore = ProfileStore(),
        keychain: KeychainStoring = MacOSKeychainStore(),
        tokenProvider: AccessTokenProviding? = nil,
        billingClient: BigQueryBillingFetching = BigQueryBillingClient(),
        computeClient: ComputeEngineFetching = ComputeEngineClient(),
        discoveredProfilesProvider: @escaping @Sendable () -> [Profile] = { GCloudConfigDiscovery.discoverProfiles() }
    ) {
        self.profileStore = profileStore
        self.keychain = keychain
        let loadedGlobal = profileStore.loadGlobalSettings()
        self.globalSettings = loadedGlobal
        if let tokenProvider {
            self.tokenProvider = tokenProvider
        } else {
            let storeRef = profileStore
            let gcloudProvider = GCloudTokenProvider(
                executablePathProvider: {
                    GCloudTokenProvider.resolveGCloudPath(customPath: storeRef.loadGlobalSettings().customGCloudPath)
                }
            )
            let saProvider = ServiceAccountTokenProvider(keychain: keychain)
            self.tokenProvider = CompositeTokenProvider(
                gcloudProvider: gcloudProvider,
                serviceAccountProvider: saProvider
            )
        }
        self.billingClient = billingClient
        self.computeClient = computeClient
        self.discoveredProfilesProvider = discoveredProfilesProvider
        self.selectedMonth = YearMonth.current()
        reloadProfiles()
    }

    public var activeProfile: Profile? {
        guard let activeProfileID else { return profiles.first }
        return profiles.first { $0.id == activeProfileID } ?? profiles.first
    }

    public var activeProfileSettings: ProfileSettings {
        guard let profile = activeProfile else { return ProfileSettings() }
        return profileStore.settings(for: profile.id)
    }

    public func effectiveAuthMode(for profile: Profile) -> AuthMode {
        profileStore.settings(for: profile.id).authModeOverride ?? profile.authMode
    }

    public var menuBarTitle: String {
        guard activeProfile != nil else {
            return "GCP"
        }

        let costLabel: String
        if let billing = currentMonthBilling.value {
            costLabel = Self.formatCurrency(billing.totalNetCost, currency: billing.currency)
        } else if let compute = currentMonthCompute.value {
            costLabel = "~\(Self.formatCurrency(compute.estimatedCostUSD, currency: "USD"))"
        } else {
            costLabel = "GCP"
        }

        let activeVMs = currentMonthCompute.value?.runningVMs.count ?? 0
        if activeVMs > 0 {
            let suffix = activeVMs == 1 ? "1 VM" : "\(activeVMs) VMs"
            return "\(costLabel) · \(suffix)"
        }
        return costLabel
    }

    public var menuBarNeedsAttention: Bool {
        currentMonthBilling.isFailed || currentMonthCompute.isFailed
    }

    public var isRefreshing: Bool {
        currentMonthBilling.isLoading || currentMonthCompute.isLoading ||
            popoverBilling.isLoading || popoverCompute.isLoading
    }

    public func reloadProfiles() {
        let discovered = discoveredProfilesProvider()
        let manual = profileStore.loadManualProfiles()
        profiles = discovered + manual

        let savedID = profileStore.loadActiveProfileID()
        if let savedID, profiles.contains(where: { $0.id == savedID }) {
            activeProfileID = savedID
        } else {
            activeProfileID = profiles.first?.id
            profileStore.saveActiveProfileID(activeProfileID)
        }
    }

    public func selectProfile(_ id: String) async {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        profileStore.saveActiveProfileID(id)
        currentMonthBilling = .idle
        currentMonthCompute = .idle
        popoverBilling = .idle
        popoverCompute = .idle
        await refreshNow()
    }

    public func selectMonth(_ month: YearMonth) async {
        let current = YearMonth.current()
        selectedMonth = min(month, current)
        if selectedMonth == current {
            popoverBilling = currentMonthBilling
            popoverCompute = currentMonthCompute
            if case .idle = currentMonthCompute {
                await refreshNow()
            }
            return
        }
        popoverBilling = .idle
        popoverCompute = .idle
        await refreshPopoverMonthOnly()
    }

    public func updateActiveProfileSettings(_ settings: ProfileSettings) async {
        guard let profile = activeProfile else { return }
        profileStore.saveSettings(settings, for: profile.id)
        objectWillChange.send()
        await refreshNow()
    }

    public func updateGlobalSettings(_ settings: GlobalSettings) {
        globalSettings = settings
        profileStore.saveGlobalSettings(settings)
        restartPolling()
    }

    public func importServiceAccountJSON(data: Data, attachToProfileID: String?) async throws {
        let credentials = try JSONDecoder().decode(ServiceAccountCredentials.self, from: data)
        _ = try PKCS8RSAKeyParser.extractPKCS1PrivateKey(fromPEM: credentials.privateKey)

        if let attachToProfileID, profiles.contains(where: { $0.id == attachToProfileID }) {
            let keychainAccount = "sa-override:\(attachToProfileID)"
            try keychain.save(data: data, account: keychainAccount)
            var settings = profileStore.settings(for: attachToProfileID)
            settings.authModeOverride = .serviceAccount(
                keychainAccount: keychainAccount,
                clientEmail: credentials.clientEmail
            )
            profileStore.saveSettings(settings, for: attachToProfileID)
            objectWillChange.send()
            await refreshNow()
            return
        }

        let profileID = "sa:\(credentials.projectID):\(UUID().uuidString.prefix(8))"
        try keychain.save(data: data, account: profileID)
        let profile = Profile(
            id: profileID,
            displayName: credentials.projectID,
            projectID: credentials.projectID,
            account: credentials.clientEmail,
            authMode: .serviceAccount(
                keychainAccount: profileID,
                clientEmail: credentials.clientEmail
            ),
            isDiscovered: false
        )
        var manual = profileStore.loadManualProfiles()
        manual.append(profile)
        profileStore.saveManualProfiles(manual)
        reloadProfiles()
        await selectProfile(profileID)
    }

    public func detachServiceAccount(fromProfileID profileID: String) async {
        var settings = profileStore.settings(for: profileID)
        if case .serviceAccount(let keychainAccount, _) = settings.authModeOverride {
            try? keychain.delete(account: keychainAccount)
        }
        settings.authModeOverride = nil
        profileStore.saveSettings(settings, for: profileID)
        objectWillChange.send()
        await refreshNow()
    }

    public func removeServiceAccountProfile(_ id: String) async {
        var manual = profileStore.loadManualProfiles()
        if let existing = manual.first(where: { $0.id == id }),
           case .serviceAccount(let keychainAccount, _) = existing.authMode {
            try? keychain.delete(account: keychainAccount)
        }
        manual.removeAll { $0.id == id }
        profileStore.saveManualProfiles(manual)
        reloadProfiles()
        await refreshNow()
    }

    public func refreshNow() async {
        await refreshCurrentMonth(includeBilling: true, includeCompute: true)
        if selectedMonth != YearMonth.current() {
            await refreshPopoverMonthOnly()
        }
    }

    public func startPolling() {
        stopPolling()
        let bqInterval = max(1, globalSettings.bigQueryRefreshMinutes)
        let computeInterval = max(1, globalSettings.computeRefreshMinutes)

        billingPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(bqInterval) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self?.refreshCurrentMonth(includeBilling: true, includeCompute: false)
            }
        }

        computePollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(computeInterval) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self?.refreshCurrentMonth(includeBilling: false, includeCompute: true)
            }
        }
    }

    public func stopPolling() {
        billingPollingTask?.cancel()
        computePollingTask?.cancel()
        billingPollingTask = nil
        computePollingTask = nil
    }

    private func restartPolling() {
        if billingPollingTask != nil || computePollingTask != nil {
            startPolling()
        }
    }

    private func refreshCurrentMonth(includeBilling: Bool, includeCompute: Bool) async {
        guard let profile = activeProfile else { return }
        let settings = profileStore.settings(for: profile.id)
        let authMode = effectiveAuthMode(for: profile)
        let current = YearMonth.current()
        let syncPopover = (selectedMonth == current)

        if includeBilling {
            if let rawTable = settings.bigQueryTable?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawTable.isEmpty {
                currentMonthBilling = .loading(previous: currentMonthBilling.value)
                if syncPopover { popoverBilling = currentMonthBilling }
            } else {
                currentMonthBilling = .unconfigured
                if syncPopover { popoverBilling = .unconfigured }
            }
        }

        if includeCompute {
            currentMonthCompute = .loading(previous: currentMonthCompute.value)
            if syncPopover { popoverCompute = currentMonthCompute }
        }

        async let billingResult: SectionState<BillingSnapshot>? = includeBilling
            ? fetchBillingState(
                profile: profile,
                settings: settings,
                authMode: authMode,
                month: current,
                previous: currentMonthBilling.value
            )
            : nil

        async let computeResult: SectionState<ComputeSnapshot>? = includeCompute
            ? fetchComputeState(
                profile: profile,
                settings: settings,
                authMode: authMode,
                month: current,
                previous: currentMonthCompute.value
            )
            : nil

        if let nextBilling = await billingResult {
            currentMonthBilling = nextBilling
            if selectedMonth == current {
                popoverBilling = nextBilling
            }
        }

        if let nextCompute = await computeResult {
            currentMonthCompute = nextCompute
            if selectedMonth == current {
                popoverCompute = nextCompute
            }
        }
    }

    private func refreshPopoverMonthOnly() async {
        guard let profile = activeProfile else { return }
        let settings = profileStore.settings(for: profile.id)
        let authMode = effectiveAuthMode(for: profile)
        let targetMonth = selectedMonth

        if let rawTable = settings.bigQueryTable?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTable.isEmpty {
            popoverBilling = .loading(previous: popoverBilling.value)
        } else {
            popoverBilling = .unconfigured
        }
        popoverCompute = .loading(previous: popoverCompute.value)

        async let billingResult = fetchBillingState(
            profile: profile,
            settings: settings,
            authMode: authMode,
            month: targetMonth,
            previous: popoverBilling.value
        )
        async let computeResult = fetchComputeState(
            profile: profile,
            settings: settings,
            authMode: authMode,
            month: targetMonth,
            previous: popoverCompute.value
        )

        let nextBilling = await billingResult
        let nextCompute = await computeResult
        if selectedMonth == targetMonth {
            popoverBilling = nextBilling
            popoverCompute = nextCompute
        }
    }

    private func fetchBillingState(
        profile: Profile,
        settings: ProfileSettings,
        authMode: AuthMode,
        month: YearMonth,
        previous: BillingSnapshot?
    ) async -> SectionState<BillingSnapshot> {
        guard let rawTable = settings.bigQueryTable?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTable.isEmpty else {
            return .unconfigured
        }

        let tableRef: BigQueryTableReference
        do {
            tableRef = try BigQueryTableReference(rawValue: rawTable)
        } catch {
            return .failed(
                errorMessage: "Invalid BigQuery table format. Expected project.dataset.table.",
                reauthCommand: nil
            )
        }

        let queryProjectID: String
        if let override = settings.bigQueryQueryProjectID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            queryProjectID = override
        } else {
            queryProjectID = profile.projectID
        }

        do {
            let token = try await tokenProvider.accessToken(for: authMode)
            let snapshot = try await billingClient.fetchMonthlyBilling(
                tableReference: tableRef,
                queryProjectID: queryProjectID,
                month: month,
                accessToken: token
            )
            return .loaded(snapshot)
        } catch {
            return mapErrorState(error, previous: previous)
        }
    }

    private func fetchComputeState(
        profile: Profile,
        settings: ProfileSettings,
        authMode: AuthMode,
        month: YearMonth,
        previous: ComputeSnapshot?
    ) async -> SectionState<ComputeSnapshot> {
        do {
            let token = try await tokenProvider.accessToken(for: authMode)
            let snapshot = try await computeClient.fetchMonthlyCompute(
                projectID: profile.projectID,
                month: month,
                vmNamePrefix: settings.vmNamePrefix,
                hourlyRateUSD: settings.estimatedHourlyRateUSD,
                accessToken: token,
                now: Date()
            )
            return .loaded(snapshot)
        } catch {
            return mapErrorState(error, previous: previous)
        }
    }

    private func mapErrorState<T: Equatable & Sendable>(
        _ error: Error,
        previous: T?
    ) -> SectionState<T> {
        if let authError = error as? AuthError {
            switch authError {
            case .reauthRequired(let configName):
                return .failed(
                    errorMessage: "Re-authentication required for \(configName).",
                    reauthCommand: "gcloud auth login --configuration=\(configName)"
                )
            case .gcloudNotFound:
                return .failed(
                    errorMessage: "gcloud CLI not found. Set its path in Settings or import a Service Account key.",
                    reauthCommand: nil
                )
            case .serviceAccountKeyNotFound:
                return .failed(
                    errorMessage: "Service Account key not found in Keychain. Re-import it in Settings.",
                    reauthCommand: nil
                )
            case .invalidServiceAccountKey(let detail):
                return .failed(errorMessage: "Invalid Service Account key: \(detail)", reauthCommand: nil)
            case .tokenExchangeFailed(let detail):
                return .failed(errorMessage: "Auth failed: \(detail)", reauthCommand: nil)
            }
        }

        if let apiError = error as? GCPAPIError {
            switch apiError {
            case .unauthorized:
                return .failed(errorMessage: "Authentication rejected (401).", reauthCommand: nil)
            case .forbidden(let detail):
                return .failed(errorMessage: "Permission denied (403): \(detail)", reauthCommand: nil)
            case .notFound(let detail):
                return .failed(errorMessage: "Not found (404): \(detail)", reauthCommand: nil)
            case .httpStatus(let code, let detail):
                if let previous {
                    return .stale(previous, errorMessage: "HTTP \(code): \(detail)")
                }
                return .failed(errorMessage: "HTTP \(code): \(detail)", reauthCommand: nil)
            }
        }

        let message = error.localizedDescription
        if let previous {
            return .stale(previous, errorMessage: message)
        }
        return .failed(errorMessage: message, reauthCommand: nil)
    }

    public static func formatCurrency(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: amount)) ?? String(format: "$%.2f", amount)
    }
}
