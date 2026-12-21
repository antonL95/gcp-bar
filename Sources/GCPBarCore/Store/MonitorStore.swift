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
    private struct PastMonth {
        let month: YearMonth
        var billing: SectionState<BillingSnapshot> = .idle
        var compute: SectionState<ComputeSnapshot> = .idle
    }

    @Published public private(set) var profiles: [Profile] = []
    @Published public private(set) var activeProfileID: String?
    @Published private var pastMonth: PastMonth?
    @Published public var breakdownMode: BillingBreakdownMode = .byProject
    @Published public private(set) var currentMonthBilling: SectionState<BillingSnapshot> = .idle
    @Published public private(set) var currentMonthCompute: SectionState<ComputeSnapshot> = .idle
    @Published public private(set) var claudeUsage: SectionState<SubscriptionUsage> = .idle
    @Published public private(set) var codexUsage: SectionState<SubscriptionUsage> = .idle
    @Published public private(set) var antigravityUsage: SectionState<AntigravityUsageSnapshot> = .idle
    @Published public private(set) var globalSettings: GlobalSettings
    @Published public private(set) var updateState: UpdateState = .idle

    private let profileStore: ProfileStore
    private let keychain: KeychainStoring
    private let tokenProvider: AccessTokenProviding
    private let billingClient: BigQueryBillingFetching
    private let computeClient: ComputeEngineFetching
    private let claudeClient: any SubscriptionFetching
    private var claudeGeneration: UInt64 = 0
    private let codexClient: any SubscriptionFetching
    private var codexGeneration: UInt64 = 0
    private let antigravityClient: AntigravityUsageFetching
    private let updater: AppUpdating
    private let currentVersionProvider: @Sendable () -> String
    private let discoveredProfilesProvider: @Sendable () -> [Profile]
    private let currentMonthProvider: @Sendable () -> YearMonth
    private var billingPollingTask: Task<Void, Never>?
    private var computePollingTask: Task<Void, Never>?
    private var claudePollingTask: Task<Void, Never>?
    private var codexPollingTask: Task<Void, Never>?
    private var antigravityPollingTask: Task<Void, Never>?
    private var updatePollingTask: Task<Void, Never>?
    private var profileGeneration: UInt64 = 0
    private var billingGeneration: UInt64 = 0
    private var computeGeneration: UInt64 = 0
    private var pastMonthGeneration: UInt64 = 0
    private var claudeSuspended = false
    private var antigravityGeneration: UInt64 = 0
    private var discoveredTablesByProfileID: [String: BigQueryTableReference] = [:]

    public init(
        profileStore: ProfileStore = ProfileStore(),
        keychain: KeychainStoring = MacOSKeychainStore(),
        tokenProvider: AccessTokenProviding? = nil,
        billingClient: BigQueryBillingFetching = BigQueryBillingClient(),
        computeClient: ComputeEngineFetching = ComputeEngineClient(history: FileComputeHistory()),
        claudeClient: (any SubscriptionFetching)? = nil,
        codexClient: (any SubscriptionFetching)? = nil,
        antigravityClient: AntigravityUsageFetching? = nil,
        updater: AppUpdating = AppUpdater(),
        currentVersionProvider: @escaping @Sendable () -> String = { AppUpdater.currentAppVersion() },
        discoveredProfilesProvider: @escaping @Sendable () -> [Profile] = { GCloudConfigDiscovery.discoverProfiles() },
        currentMonthProvider: @escaping @Sendable () -> YearMonth = { YearMonth.current() }
    ) {
        self.profileStore = profileStore
        self.keychain = keychain
        self.updater = updater
        self.currentVersionProvider = currentVersionProvider
        let loadedGlobal = profileStore.loadGlobalSettings()
        self.globalSettings = loadedGlobal
        let storeRef = profileStore
        if let tokenProvider {
            self.tokenProvider = tokenProvider
        } else {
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
        self.claudeClient = claudeClient ?? ClaudeUsageClient(executablePathProvider: {
            UsagePath.resolve("claude", custom: storeRef.loadGlobalSettings().customClaudePath)
        })
        self.codexClient = codexClient ?? CodexUsageClient(executablePathProvider: {
            UsagePath.resolve("codex", custom: storeRef.loadGlobalSettings().customCodexPath)
        }, version: currentVersionProvider)
        if let antigravityClient {
            self.antigravityClient = antigravityClient
        } else {
            self.antigravityClient = AntigravityUsageClient(
                executablePathProvider: {
                    AntigravityUsageClient.resolveAgyPath(customPath: storeRef.loadGlobalSettings().customAgyPath)
                }
            )
        }
        self.discoveredProfilesProvider = discoveredProfilesProvider
        self.currentMonthProvider = currentMonthProvider
        reloadProfiles()
    }

    public var selectedMonth: YearMonth {
        pastMonth?.month ?? currentMonthProvider()
    }

    public var popoverBilling: SectionState<BillingSnapshot> {
        pastMonth?.billing ?? currentMonthBilling
    }

    public var popoverCompute: SectionState<ComputeSnapshot> {
        pastMonth?.compute ?? currentMonthCompute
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

    public var menuBarColumns: [MenuBarColumn] {
        var spend: MenuBarColumn?
        if activeProfile != nil {
            if let billing = currentMonthBilling.value {
                spend = .spend(billing.totalNetCost, currency: billing.currency)
            } else if let compute = currentMonthCompute.value {
                spend = .spend(compute.estimatedCostUSD, currency: "USD", estimate: true)
            }
        }
        return [
            spend,
            claudeUsage.value?.weeklyRemaining.map { MenuBarColumn("C", String($0)) },
            codexUsage.value?.weeklyRemaining.map { MenuBarColumn("X", String($0)) },
            (antigravityUsage.value?.geminiGroup?.weeklyBucket?.remainingPercent).map { MenuBarColumn("G", String($0)) }
        ].compactMap { $0 }
    }

    public var menuBarTitle: String {
        guard activeProfile != nil else { return "GCP" }
        if let billing = currentMonthBilling.value {
            return Self.formatCurrency(billing.totalNetCost, currency: billing.currency)
        }
        if let compute = currentMonthCompute.value {
            return "~\(Self.formatCurrency(compute.estimatedCostUSD, currency: "USD"))"
        }
        return "GCP"
    }

    public var menuBarNeedsAttention: Bool {
        currentMonthBilling.isFailed || currentMonthCompute.isFailed
    }

    public var isRefreshing: Bool {
        currentMonthBilling.isLoading || currentMonthCompute.isLoading ||
            claudeUsage.isLoading || codexUsage.isLoading || antigravityUsage.isLoading ||
            pastMonth?.billing.isLoading == true || pastMonth?.compute.isLoading == true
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
        invalidateProfileContext(id)
        activeProfileID = id
        profileStore.saveActiveProfileID(id)
        currentMonthBilling = .idle
        currentMonthCompute = .idle
        if let month = pastMonth?.month {
            pastMonth = PastMonth(month: month)
        }
        await refreshNow(manual: false)
    }

    public func selectMonth(_ month: YearMonth) async {
        guard month < currentMonthProvider() else {
            pastMonth = nil
            if case .idle = currentMonthCompute {
                await refreshNow(manual: false)
            }
            return
        }
        pastMonth = PastMonth(month: month)
        await refreshPastMonth()
    }

    public func updateActiveProfileSettings(_ settings: ProfileSettings) async {
        guard let profile = activeProfile else { return }
        invalidateProfileContext(profile.id)
        profileStore.saveSettings(settings, for: profile.id)
        objectWillChange.send()
        await refreshNow(manual: false)
    }

    public func updateGlobalSettings(_ settings: GlobalSettings) {
        let agyPathChanged = globalSettings.customAgyPath != settings.customAgyPath
        let claudeChanged = globalSettings.customClaudePath != settings.customClaudePath
        if claudeChanged && !claudeSuspended {
            claudeGeneration &+= 1
            claudeUsage = .idle
        }
        let codexChanged = globalSettings.customCodexPath != settings.customCodexPath
        if codexChanged {
            codexGeneration &+= 1
            codexUsage = .idle
        }
        globalSettings = settings
        profileStore.saveGlobalSettings(settings)
        restartPolling()
        if claudeChanged && !claudeSuspended {
            let generation = claudeGeneration
            Task {
                guard generation == claudeGeneration else { return }
                await refreshClaudeUsage()
            }
        }
        if codexChanged {
            let generation = codexGeneration
            Task {
                guard generation == codexGeneration else { return }
                await refreshCodexUsage()
            }
        }
        if agyPathChanged {
            Task { await refreshAntigravityUsage() }
        }
    }

    public func importServiceAccountJSON(data: Data, attachToProfileID: String?) async throws {
        let credentials = try JSONDecoder().decode(ServiceAccountCredentials.self, from: data)
        try credentials.validate()
        _ = try PKCS8RSAKeyParser.extractPKCS1PrivateKey(fromPEM: credentials.privateKey)

        if let attachToProfileID, profiles.contains(where: { $0.id == attachToProfileID }) {
            let keychainAccount = "sa-override:\(attachToProfileID)"
            var settings = profileStore.settings(for: attachToProfileID)
            if let existingOverride = settings.authModeOverride {
                await tokenProvider.invalidate(for: existingOverride)
            }
            try keychain.save(data: data, account: keychainAccount)
            let newMode = AuthMode.serviceAccount(
                keychainAccount: keychainAccount,
                clientEmail: credentials.clientEmail
            )
            await tokenProvider.invalidate(for: newMode)
            settings.authModeOverride = newMode
            profileStore.saveSettings(settings, for: attachToProfileID)
            invalidateProfileContext(attachToProfileID)
            objectWillChange.send()
            await refreshNow(manual: false)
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
        profileStore.appendManualProfile(profile)
        reloadProfiles()
        await selectProfile(profileID)
    }

    public func detachServiceAccount(fromProfileID profileID: String) async {
        var settings = profileStore.settings(for: profileID)
        if let existingOverride = settings.authModeOverride {
            await tokenProvider.invalidate(for: existingOverride)
            if case .serviceAccount(let keychainAccount, _) = existingOverride {
                try? keychain.delete(account: keychainAccount)
            }
        }
        settings.authModeOverride = nil
        profileStore.saveSettings(settings, for: profileID)
        invalidateProfileContext(profileID)
        objectWillChange.send()
        await refreshNow(manual: false)
    }

    public func removeServiceAccountProfile(_ id: String) async {
        if let existing = profileStore.loadManualProfiles().first(where: { $0.id == id }) {
            await tokenProvider.invalidate(for: existing.authMode)
            if case .serviceAccount(let keychainAccount, _) = existing.authMode {
                try? keychain.delete(account: keychainAccount)
            }
        }
        profileStore.removeManualProfile(id: id)
        profileStore.removeSettings(for: id)
        invalidateProfileContext(id)
        currentMonthBilling = .idle
        currentMonthCompute = .idle
        if let month = pastMonth?.month {
            pastMonth = PastMonth(month: month)
        }
        reloadProfiles()
        await refreshNow(manual: false)
    }

    public func refreshNow(manual: Bool = true) async {
        if manual { claudeSuspended = false }
        async let claudeRefresh: Void = refreshClaudeUsage()
        async let codexRefresh: Void = refreshCodexUsage()
        async let currentRefresh: Void = refreshCurrentMonth(includeBilling: true, includeCompute: true)
        async let antigravityRefresh: Void = refreshAntigravityUsage()
        _ = await (currentRefresh, antigravityRefresh, claudeRefresh, codexRefresh)
        if pastMonth != nil {
            await refreshPastMonth()
        }
    }

    private func subscriptionResult(_ client: any SubscriptionFetching) async -> Result<SubscriptionUsage, UsageFailure> {
        do {
            return .success(try await client.fetchUsage(now: Date()))
        } catch {
            return .failure(error as? UsageFailure ?? .commandFailed)
        }
    }

    private func subscriptionState(
        _ result: Result<SubscriptionUsage, UsageFailure>, previous: SubscriptionUsage?
    ) -> SectionState<SubscriptionUsage> {
        switch result {
        case .success(let usage): return .loaded(usage)
        case .failure(.cliNotFound): return .unconfigured
        case .failure(let failure):
            if let previous { return .stale(previous, errorMessage: failure.localizedDescription) }
            return .failed(errorMessage: failure.localizedDescription, reauthCommand: nil)
        }
    }

    public func refreshClaudeUsage() async {
        guard !claudeSuspended else { return }
        claudeGeneration &+= 1
        let generation = claudeGeneration
        let prior = claudeUsage
        if prior != .unconfigured { claudeUsage = .loading(previous: prior.value) }
        let result = await subscriptionResult(claudeClient)
        if case .failure(.unexpectedTurns) = result {
            claudeSuspended = true
            claudeGeneration &+= 1
            claudeUsage = subscriptionState(result, previous: claudeUsage.value)
            return
        }
        guard generation == claudeGeneration else { return }
        claudeUsage = Task.isCancelled ? prior : subscriptionState(result, previous: prior.value)
    }

    public func refreshCodexUsage() async {
        codexGeneration &+= 1
        let generation = codexGeneration
        let prior = codexUsage
        if prior != .unconfigured { codexUsage = .loading(previous: prior.value) }
        let result = await subscriptionResult(codexClient)
        guard generation == codexGeneration else { return }
        codexUsage = Task.isCancelled ? prior : subscriptionState(result, previous: prior.value)
    }

    public func refreshAntigravityUsage() async {
        antigravityGeneration &+= 1
        let generation = antigravityGeneration
        let previous = antigravityUsage.value
        if antigravityUsage != .unconfigured {
            antigravityUsage = .loading(previous: previous)
        }
        do {
            let snapshot = try await antigravityClient.fetchUsage(now: Date())
            guard antigravityGeneration == generation else { return }
            antigravityUsage = .loaded(snapshot)
        } catch let error as AntigravityUsageError where error == .cliNotFound {
            guard antigravityGeneration == generation else { return }
            antigravityUsage = .unconfigured
        } catch {
            guard antigravityGeneration == generation else { return }
            let message = error.localizedDescription
            if let previous {
                antigravityUsage = .stale(previous, errorMessage: message)
            } else {
                antigravityUsage = .failed(errorMessage: message, reauthCommand: nil)
            }
        }
    }

    public var currentVersion: String {
        currentVersionProvider()
    }

    public func checkForUpdates(manual: Bool = false) async {
        if case .installing = updateState {
            return
        }
        if manual {
            updateState = .checking
        }
        let version = currentVersionProvider()
        do {
            let release = try await updater.checkForUpdates(currentVersion: version)
            if case .installing = updateState {
                return
            }
            if let release {
                updateState = .available(release)
                if !manual && globalSettings.automaticallyInstallUpdates {
                    await installAvailableUpdate()
                }
            } else if manual {
                updateState = .upToDate(currentVersion: version)
            }
        } catch {
            if case .installing = updateState {
                return
            }
            if manual {
                updateState = .failed(error.localizedDescription)
            }
        }
    }

    public func installAvailableUpdate() async {
        guard case .available(let release) = updateState else {
            return
        }
        let appURL = Bundle.main.bundleURL
        updateState = .installing(release)
        do {
            try await updater.downloadAndInstall(release: release, targetAppURL: appURL)
            exit(0)
        } catch {
            updateState = .failed(error.localizedDescription)
        }
    }

    var quotaPollingMinutes: Int { max(1, globalSettings.antigravityRefreshMinutes) }

    var subscriptionPollingActive: Bool {
        claudePollingTask?.isCancelled == false && codexPollingTask?.isCancelled == false
    }

    private func subscriptionPolling(
        _ refresh: @escaping @MainActor (MonitorStore) async -> SectionState<SubscriptionUsage>
    ) -> Task<Void, Never> {
        let seconds = Double(quotaPollingMinutes) * 60
        return Task { [weak self] in
            var multiplier = 1.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(seconds * multiplier)) } catch { break }
                guard let self, !Task.isCancelled else { break }
                switch await refresh(self) {
                case .failed, .stale: multiplier = min(4, multiplier * 2)
                default: multiplier = 1
                }
            }
        }
    }

    func pollClaude() async {
        guard !claudeUsage.isLoading, !Task.isCancelled else { return }
        await refreshClaudeUsage()
    }

    func pollBilling() async {
        guard !Task.isCancelled, !currentMonthBilling.isLoading else { return }
        await Task {
            await refreshCurrentMonth(includeBilling: true, includeCompute: false)
        }.value
    }

    func pollCompute() async {
        guard !Task.isCancelled, !currentMonthCompute.isLoading else { return }
        await Task {
            await refreshCurrentMonth(includeBilling: false, includeCompute: true)
        }.value
    }

    func pollForUpdates() async {
        guard !Task.isCancelled else { return }
        await Task {
            await checkForUpdates(manual: false)
        }.value
    }

    public func startPolling() {
        stopPolling()
        let bqInterval = max(1, globalSettings.bigQueryRefreshMinutes)
        let computeInterval = max(1, globalSettings.computeRefreshMinutes)
        let antigravityInterval = quotaPollingMinutes

        billingPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(bqInterval) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self?.pollBilling()
            }
        }

        computePollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(computeInterval) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self?.pollCompute()
            }
        }

        claudePollingTask = subscriptionPolling { store in
            await store.pollClaude()
            return store.claudeUsage
        }

        codexPollingTask = subscriptionPolling { store in
            if !store.codexUsage.isLoading { await store.refreshCodexUsage() }
            return store.codexUsage
        }

        antigravityPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(antigravityInterval) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self?.refreshAntigravityUsage()
            }
        }

        if globalSettings.automaticallyCheckForUpdates {
            updatePollingTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
                if Task.isCancelled { return }
                await self?.pollForUpdates()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 12 * 3600 * 1_000_000_000)
                    if Task.isCancelled { break }
                    await self?.pollForUpdates()
                }
            }
        }
    }

    public func stopPolling() {
        billingPollingTask?.cancel()
        computePollingTask?.cancel()
        claudePollingTask?.cancel()
        codexPollingTask?.cancel()
        antigravityPollingTask?.cancel()
        updatePollingTask?.cancel()
        billingPollingTask = nil
        computePollingTask = nil
        claudePollingTask = nil
        codexPollingTask = nil
        antigravityPollingTask = nil
        updatePollingTask = nil
    }

    private func restartPolling() {
        if billingPollingTask != nil || computePollingTask != nil || claudePollingTask != nil || codexPollingTask != nil || antigravityPollingTask != nil {
            startPolling()
        }
    }

    private func invalidateProfileContext(_ profileID: String) {
        profileGeneration &+= 1
        discoveredTablesByProfileID.removeValue(forKey: profileID)
    }

    private func refreshCurrentMonth(includeBilling: Bool, includeCompute: Bool) async {
        guard let profile = activeProfile else { return }
        let generation = profileGeneration
        let bGen: UInt64?
        if includeBilling {
            billingGeneration &+= 1
            bGen = billingGeneration
        } else {
            bGen = nil
        }
        let cGen: UInt64?
        if includeCompute {
            computeGeneration &+= 1
            cGen = computeGeneration
        } else {
            cGen = nil
        }
        let settings = profileStore.settings(for: profile.id)
        let authMode = effectiveAuthMode(for: profile)
        let current = currentMonthProvider()

        if includeBilling {
            currentMonthBilling = .loading(previous: currentMonthBilling.value)
        }

        if includeCompute {
            currentMonthCompute = .loading(previous: currentMonthCompute.value)
        }

        async let billingResult: SectionState<BillingSnapshot>? = includeBilling
            ? fetchBillingState(
                profile: profile,
                settings: settings,
                authMode: authMode,
                month: current,
                previous: currentMonthBilling.value,
                profileGeneration: generation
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

        let nextBilling = await billingResult
        let nextCompute = await computeResult

        guard profileGeneration == generation, activeProfile?.id == profile.id else {
            return
        }

        if let nextBilling, billingGeneration == bGen {
            currentMonthBilling = nextBilling
        }

        if let nextCompute, computeGeneration == cGen {
            currentMonthCompute = nextCompute
        }
    }

    private func refreshPastMonth() async {
        guard let profile = activeProfile, let target = pastMonth else { return }
        pastMonthGeneration &+= 1
        let pGen = profileGeneration
        let mGen = pastMonthGeneration
        let settings = profileStore.settings(for: profile.id)
        let authMode = effectiveAuthMode(for: profile)

        pastMonth = PastMonth(
            month: target.month,
            billing: .loading(previous: target.billing.value),
            compute: .loading(previous: target.compute.value)
        )

        async let billingResult = fetchBillingState(
            profile: profile,
            settings: settings,
            authMode: authMode,
            month: target.month,
            previous: target.billing.value,
            profileGeneration: pGen
        )
        async let computeResult = fetchComputeState(
            profile: profile,
            settings: settings,
            authMode: authMode,
            month: target.month,
            previous: target.compute.value
        )

        let nextBilling = await billingResult
        let nextCompute = await computeResult
        guard profileGeneration == pGen,
              pastMonthGeneration == mGen,
              activeProfile?.id == profile.id,
              pastMonth?.month == target.month else {
            return
        }
        pastMonth = PastMonth(month: target.month, billing: nextBilling, compute: nextCompute)
    }

    private func withTokenRetry<T: Sendable>(
        authMode: AuthMode,
        operation: (String) async throws -> T
    ) async throws -> T {
        let token = try await tokenProvider.accessToken(for: authMode)
        do {
            return try await operation(token)
        } catch let error as GCPAPIError where error == .unauthorized {
            await tokenProvider.invalidate(for: authMode)
            let refreshedToken = try await tokenProvider.accessToken(for: authMode)
            return try await operation(refreshedToken)
        }
    }

    private func fetchBillingState(
        profile: Profile,
        settings: ProfileSettings,
        authMode: AuthMode,
        month: YearMonth,
        previous: BillingSnapshot?,
        profileGeneration expectedProfileGeneration: UInt64
    ) async -> SectionState<BillingSnapshot> {
        let tableRef: BigQueryTableReference
        let usesDiscoveredTable: Bool
        if let rawTable = settings.bigQueryTable?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTable.isEmpty {
            usesDiscoveredTable = false
            do {
                tableRef = try BigQueryTableReference(rawValue: rawTable)
            } catch {
                return .failed(
                    errorMessage: "Invalid BigQuery table format. Expected project.dataset.table.",
                    reauthCommand: nil
                )
            }
        } else {
            usesDiscoveredTable = true
            if let cached = discoveredTablesByProfileID[profile.id] {
                tableRef = cached
            } else {
                do {
                    let discovered = try await withTokenRetry(authMode: authMode) { token in
                        try await billingClient.discoverBillingExportTable(
                            preferredProjectID: profile.projectID,
                            accessToken: token
                        )
                    }
                    guard let resolved = discovered else {
                        return .unconfigured
                    }
                    if profileGeneration == expectedProfileGeneration {
                        discoveredTablesByProfileID[profile.id] = resolved
                    }
                    tableRef = resolved
                } catch {
                    return mapErrorState(error, previous: previous)
                }
            }
        }

        let queryProjectID: String
        if let override = settings.bigQueryQueryProjectID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            queryProjectID = override
        } else {
            queryProjectID = profile.projectID
        }

        let creditGrant = settings.creditGrant

        do {
            let snapshot = try await withTokenRetry(authMode: authMode) { token in
                try await billingClient.fetchMonthlyBilling(
                    tableReference: tableRef,
                    queryProjectID: queryProjectID,
                    month: month,
                    creditGrant: creditGrant,
                    accessToken: token
                )
            }
            return .loaded(snapshot)
        } catch {
            if usesDiscoveredTable, profileGeneration == expectedProfileGeneration, case .notFound = error as? GCPAPIError {
                discoveredTablesByProfileID.removeValue(forKey: profile.id)
            }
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
            let snapshot = try await withTokenRetry(authMode: authMode) { token in
                try await computeClient.fetchMonthlyCompute(
                    projectID: profile.projectID,
                    month: month,
                    vmNamePrefix: settings.vmNamePrefix,
                    hourlyRateUSD: settings.estimatedHourlyRateUSD,
                    accessToken: token,
                    now: Date()
                )
            }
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
            case .invalidRequest(let detail):
                return .failed(errorMessage: detail, reauthCommand: nil)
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
        let normalized = (amount * 100).rounded(.toNearestOrEven) == 0 ? 0.0 : amount
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: normalized)) ?? String(format: "$%.2f", normalized)
    }
}
