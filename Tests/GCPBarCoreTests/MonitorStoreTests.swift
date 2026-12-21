import XCTest
@testable import GCPBarCore

private actor StubTokenProvider: AccessTokenProviding {
    var result: Result<String, Error>
    private(set) var invalidationCount = 0

    init(result: Result<String, Error> = .success("ya29.stub")) {
        self.result = result
    }

    func setResult(_ newResult: Result<String, Error>) {
        result = newResult
    }

    func accessToken(for authMode: AuthMode) async throws -> String {
        try result.get()
    }

    func invalidate(for authMode: AuthMode) async {
        invalidationCount += 1
    }
}

private actor StubBillingClient: BigQueryBillingFetching {
    var handler: @Sendable (YearMonth) throws -> BillingSnapshot
    var discoveredTable: BigQueryTableReference?
    private var discoveryError: (any Error)?
    private(set) var discoverCallCount = 0

    init(
        discoveredTable: BigQueryTableReference? = nil,
        handler: @escaping @Sendable (YearMonth) throws -> BillingSnapshot
    ) {
        self.discoveredTable = discoveredTable
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping @Sendable (YearMonth) throws -> BillingSnapshot) {
        handler = newHandler
    }

    func setDiscoveredTable(_ table: BigQueryTableReference?) {
        discoveredTable = table
    }

    func setDiscoveryError(_ error: (any Error)?) {
        discoveryError = error
    }

    func discoverBillingExportTable(
        preferredProjectID: String,
        accessToken: String
    ) async throws -> BigQueryTableReference? {
        discoverCallCount += 1
        if let discoveryError { throw discoveryError }
        return discoveredTable
    }

    func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        creditGrant: CreditGrantConfig?,
        accessToken: String
    ) async throws -> BillingSnapshot {
        try handler(month)
    }
}

private actor StubComputeClient: ComputeEngineFetching {
    var handler: @Sendable (YearMonth) throws -> ComputeSnapshot

    init(handler: @escaping @Sendable (YearMonth) throws -> ComputeSnapshot) {
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping @Sendable (YearMonth) throws -> ComputeSnapshot) {
        handler = newHandler
    }

    func fetchMonthlyCompute(
        projectID: String,
        month: YearMonth,
        vmNamePrefix: String,
        hourlyRateUSD: Double,
        accessToken: String,
        now: Date
    ) async throws -> ComputeSnapshot {
        try handler(month)
    }
}

private actor StubUpdater: AppUpdating {
    let release: ReleaseInfo
    private(set) var installStarted = false
    private(set) var installWasCancelledOnResume: Bool?
    private var installContinuation: CheckedContinuation<Void, Error>?

    private var holdChecks = false
    private(set) var heldCheckCount = 0
    private var checkContinuations: [CheckedContinuation<Void, Never>] = []

    init(release: ReleaseInfo) {
        self.release = release
    }

    func checkForUpdates(currentVersion: String) async throws -> ReleaseInfo? {
        if holdChecks {
            heldCheckCount += 1
            await withCheckedContinuation { continuation in
                checkContinuations.append(continuation)
            }
        }
        return release
    }

    func setHoldChecks(_ hold: Bool) {
        holdChecks = hold
    }

    func releaseHeldChecks() {
        let pending = checkContinuations
        checkContinuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    func waitForInstallStart() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !installStarted {
            guard ContinuousClock.now < deadline else { throw UsageFailure.timedOut }
            await Task.yield()
        }
    }

    func downloadAndInstall(release: ReleaseInfo, targetAppURL: URL) async throws {
        installStarted = true
        do {
            try await withCheckedThrowingContinuation { continuation in
                installContinuation = continuation
            }
            installWasCancelledOnResume = Task.isCancelled
        } catch {
            installWasCancelledOnResume = Task.isCancelled
            throw error
        }
    }

    func finishInstall(throwing error: Error) {
        installContinuation?.resume(throwing: error)
        installContinuation = nil
    }
}

private func makeRelease() -> ReleaseInfo {
    ReleaseInfo(
        version: SemanticVersion("0.2.0")!,
        tagName: "v0.2.0",
        dmgURL: URL(string: "https://example.com/GCPBar-v0.2.0.dmg")!,
        sha256URL: URL(string: "https://example.com/GCPBar-v0.2.0.dmg.sha256")!
    )
}

private final class StubKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    func save(data: Data, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items[account] = data
    }

    func load(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items[account]
    }

    func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items.removeValue(forKey: account)
    }
}

private struct FixedUsage: SubscriptionFetching {
    let result: Result<SubscriptionUsage, UsageFailure>
    init(_ result: Result<SubscriptionUsage, UsageFailure> = .failure(.cliNotFound)) {
        self.result = result
    }
    func fetchUsage(now: Date) async throws -> SubscriptionUsage { try result.get() }
}

private actor PendingUsage: SubscriptionFetching {
    private var calls: [CheckedContinuation<SubscriptionUsage, Error>] = []
    func fetchUsage(now: Date) async throws -> SubscriptionUsage {
        try await withCheckedThrowingContinuation { calls.append($0) }
    }
    func wait(_ count: Int) async throws {
        for _ in 0..<2000 {
            if calls.count >= count { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw UsageFailure.timedOut
    }
    func finish(_ index: Int, _ result: Result<SubscriptionUsage, UsageFailure>) {
        calls[index].resume(with: result.mapError { $0 as Error })
    }
}

private actor PendingBilling: BigQueryBillingFetching {
    private(set) var fetchedTables: [BigQueryTableReference] = []
    private var calls: [CheckedContinuation<Result<BillingSnapshot, Error>, Never>] = []

    func wait(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while calls.count < count {
            guard ContinuousClock.now < deadline else { throw UsageFailure.timedOut }
            await Task.yield()
        }
    }

    func finish(_ index: Int, _ result: Result<BillingSnapshot, Error>) {
        calls[index].resume(returning: result)
    }

    private var discoveries: [CheckedContinuation<Result<BigQueryTableReference?, Error>, Never>] = []

    func waitForDiscovery(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while discoveries.count < count {
            guard ContinuousClock.now < deadline else { throw UsageFailure.timedOut }
            await Task.yield()
        }
    }

    func finishDiscovery(_ index: Int, _ result: Result<BigQueryTableReference?, Error>) {
        discoveries[index].resume(returning: result)
    }

    func discoverBillingExportTable(
        preferredProjectID: String,
        accessToken: String
    ) async throws -> BigQueryTableReference? {
        let result = await withCheckedContinuation { discoveries.append($0) }
        try Task.checkCancellation()
        return try result.get()
    }

    func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        creditGrant: CreditGrantConfig?,
        accessToken: String
    ) async throws -> BillingSnapshot {
        fetchedTables.append(tableReference)
        let result = await withCheckedContinuation { calls.append($0) }
        try Task.checkCancellation()
        return try result.get()
    }
}

private actor PendingCompute: ComputeEngineFetching {
    private var calls: [CheckedContinuation<Result<ComputeSnapshot, Error>, Never>] = []

    func wait(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while calls.count < count {
            guard ContinuousClock.now < deadline else { throw UsageFailure.timedOut }
            await Task.yield()
        }
    }

    func finish(_ index: Int, _ result: Result<ComputeSnapshot, Error>) {
        calls[index].resume(returning: result)
    }

    func fetchMonthlyCompute(
        projectID: String,
        month: YearMonth,
        vmNamePrefix: String,
        hourlyRateUSD: Double,
        accessToken: String,
        now: Date
    ) async throws -> ComputeSnapshot {
        let result = await withCheckedContinuation { calls.append($0) }
        try Task.checkCancellation()
        return try result.get()
    }
}

@MainActor
private struct PendingMonths {
    let store: MonitorStore
    let billing = PendingBilling()
    let compute = PendingCompute()
    let current = YearMonth.current()

    init(defaults: UserDefaults, profiles: [Profile]) {
        let profileStore = ProfileStore(userDefaults: defaults)
        for profile in profiles {
            profileStore.saveSettings(ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"), for: profile.id)
        }
        store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billing,
            computeClient: compute,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { profiles },
            currentMonthProvider: { [current] in current }
        )
    }

    func wait(_ count: Int) async throws {
        try await billing.wait(count)
        try await compute.wait(count)
    }

    func finish(_ index: Int, month: YearMonth) async {
        await billing.finish(index, .success(makeBillingSnapshot(month, total: Double(index + 1))))
        await compute.finish(index, .success(ComputeSnapshot(
            month: month, runningVMs: [], completedVMCount: index + 1,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
    }
}

@MainActor
final class MonitorStoreTests: XCTestCase {
    func testSpendAndWeeklyColumns() async throws {
        XCTAssertNil(MenuBarColumn.spend(0.005, currency: "USD"))
        XCTAssertNil(MenuBarColumn.spend(-1, currency: "USD"))
        XCTAssertEqual(MenuBarColumn.spend(0.01, currency: "USD"), .init("$", "<1"))
        XCTAssertEqual(MenuBarColumn.spend(1234, currency: "EUR"), .init("€", "1.2k"))
        XCTAssertEqual(MenuBarColumn.spend(14.32, currency: "USD", estimate: true), .init("~$", "14"))
        let (d, key) = try makeDefaults()
        defer { d.removePersistentDomain(forName: key) }
        func fixed(_ used: Double) -> FixedUsage {
            FixedUsage(.success(SubscriptionUsage([UsageWindow("Session", used: 5), UsageWindow("Week", used: used, weekly: true)], at: .now)))
        }
        let profile = makeGCloudProfile()
        let ps = ProfileStore(userDefaults: d)
        ps.saveSettings(ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"), for: profile.id)
        let store = MonitorStore(profileStore: ps, keychain: StubKeychain(), tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { makeBillingSnapshot($0, total: 14.32) },
            computeClient: makeEmptyComputeClient(), claudeClient: fixed(38), codexClient: fixed(20),
            antigravityClient: StubAntigravityClient { makeAntigravitySnapshot(fiveHour: 0.79, weekly: 0.68, fetchedAt: $0) },
            discoveredProfilesProvider: { [profile] })
        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("$", "14"), .init("C", "62"), .init("X", "80"), .init("G", "68")])
    }

    func testNoWeeklyFallback() async throws {
        let (d, key) = try makeDefaults()
        defer { d.removePersistentDomain(forName: key) }
        let store = quotaStore(d, FixedUsage(.success(SubscriptionUsage([UsageWindow("Session", used: 1)], at: .now))), FixedUsage())
        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [])
        XCTAssertEqual(store.menuBarTitle, "GCP")
    }

    func testPathAndPolling() async throws {
        for isC in [true, false] {
            let (d, key) = try makeDefaults()
            defer { d.removePersistentDomain(forName: key) }
            let p = PendingUsage()
            let store = isC ? quotaStore(d, p, FixedUsage()) : quotaStore(d, FixedUsage(), p)
            let state = { @MainActor in isC ? store.claudeUsage : store.codexUsage }
            let old = Task { await store.refreshNow() }
            try await p.wait(1)
            var settings = store.globalSettings
            settings.antigravityRefreshMinutes = 0
            if isC { settings.customClaudePath = "/new" } else { settings.customCodexPath = "/new" }
            store.updateGlobalSettings(settings)
            await p.finish(0, .success(SubscriptionUsage([UsageWindow("old", used: 1)], at: .now)))
            await old.value
            try await p.wait(2)
            XCTAssertNil(state().value)
            await p.finish(1, .failure(.cliNotFound))
            for _ in 0..<1000 {
                if state() == .unconfigured { break }
                await Task.yield()
            }
            XCTAssertEqual(state(), .unconfigured)
            XCTAssertEqual(store.quotaPollingMinutes, 1)
            store.startPolling()
            defer { store.stopPolling() }
            XCTAssertTrue(store.subscriptionPollingActive)
            settings.antigravityRefreshMinutes = 13
            store.updateGlobalSettings(settings)
            XCTAssertEqual(store.quotaPollingMinutes, 13)
            XCTAssertTrue(store.subscriptionPollingActive)
            store.stopPolling()
            XCTAssertFalse(store.subscriptionPollingActive)
        }
    }

    func testPathAndPollingSkipsBusyAndRestoresCancellation() async throws {
        let (d, key) = try makeDefaults()
        defer { d.removePersistentDomain(forName: key) }
        let p = PendingUsage()
        let store = quotaStore(d, p, FixedUsage())
        let poll = Task { await store.pollClaude() }
        try await p.wait(1)
        await store.pollClaude()
        poll.cancel()
        await p.finish(0, .failure(.timedOut))
        await poll.value
        XCTAssertEqual(store.claudeUsage, .idle)
    }

    private func quotaStore(_ defaults: UserDefaults, _ c: any SubscriptionFetching, _ x: any SubscriptionFetching) -> MonitorStore {
        MonitorStore(profileStore: ProfileStore(userDefaults: defaults), keychain: StubKeychain(),
                     tokenProvider: StubTokenProvider(), claudeClient: c, codexClient: x,
                     antigravityClient: makeUnconfiguredAntigravityClient(), discoveredProfilesProvider: { [] })
    }

    func testNoProfileAndIndependentErrors() async throws {
        let (d, key) = try makeDefaults()
        defer { d.removePersistentDomain(forName: key) }
        let store = quotaStore(d, FixedUsage(), FixedUsage(.failure(.unavailable)))
        await store.refreshNow()
        XCTAssertEqual(store.claudeUsage, .unconfigured)
        XCTAssertTrue(store.codexUsage.isFailed)
        XCTAssertFalse(store.menuBarNeedsAttention)
    }

    func testBothGenerationGuards() async throws {
        for isC in [true, false] {
            let (d, key) = try makeDefaults()
            defer { d.removePersistentDomain(forName: key) }
            let p = PendingUsage()
            let store = isC ? quotaStore(d, p, FixedUsage()) : quotaStore(d, FixedUsage(), p)
            let state = { @MainActor in isC ? store.claudeUsage : store.codexUsage }
            let fresh = SubscriptionUsage([UsageWindow("Week", used: 20, weekly: true)], at: .now)
            let first = Task { await store.refreshNow() }
            try await p.wait(1)
            XCTAssertTrue(store.isRefreshing)
            let second = Task { await store.refreshNow() }
            try await p.wait(2)
            await p.finish(1, .success(fresh))
            await second.value
            await p.finish(0, .failure(.cliNotFound))
            await first.value
            XCTAssertEqual(state(), .loaded(fresh))
            let third = Task { await store.refreshNow() }
            try await p.wait(3)
            XCTAssertEqual(state(), .loading(previous: fresh))
            await p.finish(2, .failure(.timedOut))
            await third.value
            guard case .stale(let saved, _) = state() else { return XCTFail() }
            XCTAssertEqual(saved, fresh)
            XCTAssertFalse(store.menuBarNeedsAttention)
            let fourth = Task { await store.refreshNow() }
            try await p.wait(4)
            await p.finish(3, .failure(.cliNotFound))
            await fourth.value
            let fifth = Task { await store.refreshNow() }
            try await p.wait(5)
            XCTAssertEqual(state(), .unconfigured)
            await p.finish(4, .failure(.cliNotFound))
            await fifth.value
        }
    }

    func testUnexpectedTurnsSuspendUntilManualRefresh() async throws {
        let (d, key) = try makeDefaults()
        defer { d.removePersistentDomain(forName: key) }
        let probe = TurnProbe()
        let store = quotaStore(d, probe, FixedUsage())
        await store.refreshNow()
        XCTAssertTrue(store.claudeUsage.isFailed)
        await store.refreshClaudeUsage()
        let count = await probe.count
        XCTAssertEqual(count, 1)
        await store.refreshNow()
        XCTAssertEqual(store.claudeUsage.value?.weeklyRemaining, 85)
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "com.gcpbar.monitor.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    func testSpendOmitsVMCount() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let billingClient = StubBillingClient { month in
            BillingSnapshot(
                month: month,
                currency: "USD",
                totalNetCost: 14.32,
                projects: [],
                services: [],
                fetchedAt: Date()
            )
        }
        let computeClient = StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [
                    RunningVM(id: "1", name: "vm-1", zone: "europe-west4-a", machineType: "c3d-standard-4", startedAt: Date()),
                    RunningVM(id: "2", name: "vm-2", zone: "europe-west4-a", machineType: "c3d-standard-4", startedAt: Date())
                ],
                completedVMCount: 1,
                completedMinutes: 10,
                activeMinutes: 20,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("$", "14")])
        XCTAssertEqual(store.currentMonthCompute.value?.runningVMs.count, 2)

        await store.updateActiveProfileSettings(ProfileSettings(bigQueryTable: nil))
        await computeClient.setHandler { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 1,
                completedMinutes: 142,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }
        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("~$", "<1")])
    }

    func testLeavingPastMonthMidFetchStopsRefreshing() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store
        let refresh = Task { await store.refreshNow() }
        try await months.wait(1)
        await months.finish(0, month: months.current)
        await refresh.value

        let previous = months.current.previous()
        let selection = Task { await store.selectMonth(previous) }
        try await months.wait(2)
        XCTAssertTrue(store.isRefreshing)
        await store.selectMonth(months.current)
        XCTAssertFalse(store.isRefreshing)
        await months.finish(1, month: previous)
        await selection.value
        XCTAssertFalse(store.isRefreshing)
    }

    func testLatestPastMonthWinsWhenResultsArriveOutOfOrder() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store
        let a = months.current.previous()
        let b = a.previous()
        let first = Task { await store.selectMonth(a) }
        try await months.wait(1)
        let second = Task { await store.selectMonth(b) }
        try await months.wait(2)
        let latest = Task { await store.selectMonth(a) }
        try await months.wait(3)

        await months.finish(2, month: a)
        await latest.value
        await months.finish(1, month: b)
        await second.value
        await months.finish(0, month: a)
        await first.value
        XCTAssertEqual(store.selectedMonth, a)
        XCTAssertEqual(store.popoverBilling.value?.totalNetCost, 3)
        XCTAssertEqual(store.popoverCompute.value?.completedVMCount, 3)
    }

    func testProfileSwitchKeepsSelectedPastMonth() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let work = Profile(
            id: "gcloud:work", displayName: "work", projectID: "proj-2",
            authMode: .gcloud(configurationName: "work"), isDiscovered: true
        )
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile(), work])
        let store = months.store
        let previous = months.current.previous()
        let selection = Task { await store.selectMonth(previous) }
        try await months.wait(1)
        await months.finish(0, month: previous)
        await selection.value
        XCTAssertEqual(store.popoverBilling.value?.totalNetCost, 1)
        XCTAssertEqual(store.popoverCompute.value?.completedVMCount, 1)

        let change = Task { await store.selectProfile(work.id) }
        try await months.wait(2)
        XCTAssertEqual(store.selectedMonth, previous)
        XCTAssertEqual(store.popoverBilling, .idle)
        XCTAssertEqual(store.popoverCompute, .idle)
        await months.finish(1, month: months.current)
        try await months.wait(3)
        await months.finish(2, month: previous)
        await change.value
        XCTAssertEqual(store.selectedMonth, previous)
        XCTAssertEqual(store.popoverBilling.value?.totalNetCost, 3)
        XCTAssertEqual(store.popoverCompute.value?.completedVMCount, 3)
    }

    func testOlderBillingRefreshCannotOverwriteNewer() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store

        let first = Task { await store.refreshNow() }
        try await months.wait(1)
        let second = Task { await store.refreshNow() }
        try await months.wait(2)

        await months.billing.finish(1, .success(makeBillingSnapshot(months.current, total: 9)))
        await months.compute.finish(1, .success(ComputeSnapshot(
            month: months.current, runningVMs: [], completedVMCount: 2,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
        await second.value

        await months.billing.finish(0, .success(makeBillingSnapshot(months.current, total: 5)))
        await months.compute.finish(0, .success(ComputeSnapshot(
            month: months.current, runningVMs: [], completedVMCount: 1,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
        await first.value

        XCTAssertEqual(store.currentMonthBilling.value?.totalNetCost, 9)
    }

    func testOlderComputeRefreshCannotOverwriteNewer() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store

        let first = Task { await store.refreshNow() }
        try await months.wait(1)
        let second = Task { await store.refreshNow() }
        try await months.wait(2)

        await months.billing.finish(1, .success(makeBillingSnapshot(months.current, total: 9)))
        await months.compute.finish(1, .success(ComputeSnapshot(
            month: months.current, runningVMs: [], completedVMCount: 9,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
        await second.value

        await months.billing.finish(0, .success(makeBillingSnapshot(months.current, total: 5)))
        await months.compute.finish(0, .success(ComputeSnapshot(
            month: months.current, runningVMs: [], completedVMCount: 5,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
        await first.value

        XCTAssertEqual(store.currentMonthCompute.value?.completedVMCount, 9)
    }

    func testComputePollDoesNotDropPendingBilling() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store

        let billingPoll = Task { await store.pollBilling() }
        try await months.billing.wait(1)

        let computePoll = Task { await store.pollCompute() }
        try await months.compute.wait(1)
        await months.compute.finish(0, .success(ComputeSnapshot(
            month: months.current, runningVMs: [], completedVMCount: 3,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )))
        await computePoll.value

        await months.billing.finish(0, .success(makeBillingSnapshot(months.current, total: 7)))
        await billingPoll.value

        if case .loaded(let billing) = store.currentMonthBilling {
            XCTAssertEqual(billing.totalNetCost, 7)
        } else {
            XCTFail("Expected currentMonthBilling to be loaded")
        }
        if case .loaded(let compute) = store.currentMonthCompute {
            XCTAssertEqual(compute.completedVMCount, 3)
        } else {
            XCTFail("Expected currentMonthCompute to be loaded")
        }
    }

    func testCancelledPollStillDeliversBilling() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store

        let poll = Task { await store.pollBilling() }
        try await months.billing.wait(1)
        poll.cancel()
        await months.billing.finish(0, .success(makeBillingSnapshot(months.current, total: 12)))
        await poll.value

        if case .loaded(let billing) = store.currentMonthBilling {
            XCTAssertEqual(billing.totalNetCost, 12)
        } else {
            XCTFail("Expected currentMonthBilling to be loaded")
        }
    }

    func testCancelledUpdatePollKeepsInstalling() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let release = makeRelease()
        let updater = StubUpdater(release: release)
        let profileStore = ProfileStore(userDefaults: defaults)
        var settings = GlobalSettings()
        settings.automaticallyCheckForUpdates = true
        settings.automaticallyInstallUpdates = true
        profileStore.saveGlobalSettings(settings)

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { _ in throw GCPAPIError.notFound("unused") },
            computeClient: StubComputeClient { _ in throw GCPAPIError.notFound("unused") },
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            updater: updater,
            currentVersionProvider: { "0.1.0" },
            discoveredProfilesProvider: { [] }
        )

        let poll = Task { await store.pollForUpdates() }
        try await updater.waitForInstallStart()
        XCTAssertEqual(store.updateState, .installing(release))

        poll.cancel()
        await Task.yield()
        XCTAssertEqual(store.updateState, .installing(release))

        await updater.finishInstall(throwing: URLError(.timedOut))
        await poll.value

        let wasCancelled = await updater.installWasCancelledOnResume
        XCTAssertEqual(wasCancelled, false)
    }

    func testBillingPollSkipsWhileRefreshing() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let months = PendingMonths(defaults: defaults, profiles: [makeGCloudProfile()])
        let store = months.store

        let refresh = Task { await store.refreshNow() }
        try await months.wait(1)

        await store.pollBilling()

        await months.finish(0, month: months.current)
        await refresh.value

        let fetchedCount = await months.billing.fetchedTables.count
        XCTAssertEqual(fetchedCount, 1)
    }

    func testChangingClaudePathWhilePausedKeepsWarning() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let probe = TurnProbe()
        let store = quotaStore(defaults, probe, FixedUsage())

        await store.refreshNow()
        XCTAssertTrue(store.claudeUsage.isFailed)
        let countAfterFirstRefresh = await probe.count
        XCTAssertEqual(countAfterFirstRefresh, 1)

        var settings = store.globalSettings
        settings.customClaudePath = "/custom/claude"
        store.updateGlobalSettings(settings)
        await Task.yield()

        XCTAssertTrue(store.claudeUsage.isFailed)
        let countAfterPathChange = await probe.count
        XCTAssertEqual(countAfterPathChange, 1)

        await store.refreshNow()
        XCTAssertEqual(store.claudeUsage.value?.weeklyRemaining, 85)
    }

    func testDiscoveryFromOldIdentityIsNotCached() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = makeGCloudProfile()
        let current = YearMonth.current()
        let billing = PendingBilling()
        let compute = PendingCompute()
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billing,
            computeClient: compute,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] },
            currentMonthProvider: { current }
        )

        let tableA = try BigQueryTableReference(rawValue: "proj-a.billing.export_a")
        let tableB = try BigQueryTableReference(rawValue: "proj-b.billing.export_b")
        let emptyCompute = ComputeSnapshot(
            month: current, runningVMs: [], completedVMCount: 0,
            completedMinutes: 0, activeMinutes: 0, hourlyRateUSD: 0.059, fetchedAt: .now
        )

        let first = Task { await store.refreshNow() }
        try await billing.waitForDiscovery(1)
        try await compute.wait(1)

        let second = Task { await store.updateActiveProfileSettings(ProfileSettings(bigQueryTable: nil)) }
        try await billing.waitForDiscovery(2)
        try await compute.wait(2)

        await billing.finishDiscovery(1, .success(tableB))
        try await billing.wait(1)

        await billing.finishDiscovery(0, .success(tableA))
        try await billing.wait(2)

        await billing.finish(0, .success(makeBillingSnapshot(current, total: 2)))
        await billing.finish(1, .success(makeBillingSnapshot(current, total: 1)))
        await compute.finish(0, .success(emptyCompute))
        await compute.finish(1, .success(emptyCompute))
        await second.value
        await first.value

        let third = Task { await store.refreshNow() }
        try await billing.wait(3)
        try await compute.wait(3)
        await billing.finish(2, .success(makeBillingSnapshot(current, total: 3)))
        await compute.finish(2, .success(emptyCompute))
        await third.value

        let fetched = await billing.fetchedTables
        XCTAssertEqual(fetched, [tableB, tableA, tableB])
    }

    func testSelectingPastMonthKeepsMenuBarPinnedToCurrentMonth() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let currentMonth = YearMonth.current()
        let previousMonth = currentMonth.previous()

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let billingClient = StubBillingClient { month in
            let amount = month == currentMonth ? 14.32 : 9.50
            return BillingSnapshot(
                month: month,
                currency: "USD",
                totalNetCost: amount,
                projects: [],
                services: [],
                fetchedAt: Date()
            )
        }
        let computeClient = StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 0,
                completedMinutes: 0,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("$", "14")])

        await store.selectMonth(previousMonth)
        XCTAssertEqual(store.menuBarColumns, [.init("$", "14")])
        if case .loaded(let snapshot) = store.popoverBilling {
            XCTAssertEqual(snapshot.month, previousMonth)
            XCTAssertEqual(snapshot.totalNetCost, 9.50, accuracy: 0.001)
        } else {
            XCTFail("Expected popoverBilling to be loaded for previous month")
        }
    }

    func testPartialFailureAndStalePreservation() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let billingClient = StubBillingClient { month in
            BillingSnapshot(
                month: month,
                currency: "USD",
                totalNetCost: 10.0,
                projects: [],
                services: [],
                fetchedAt: Date()
            )
        }
        let computeClient = StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 2,
                completedMinutes: 20,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()

        await billingClient.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }
        await store.refreshNow()

        if case .stale(let snapshot, _) = store.currentMonthBilling {
            XCTAssertEqual(snapshot.totalNetCost, 10.0, accuracy: 0.001)
        } else {
            XCTFail("Expected stale BigQuery snapshot after transient network error")
        }
        if case .loaded = store.currentMonthCompute {
        } else {
            XCTFail("Expected Compute to stay loaded when BigQuery fails")
        }
    }

    func testReauthErrorExposesCopyableGCloudCommand() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(result: .failure(AuthError.reauthRequired(configurationName: "personal"))),
            billingClient: StubBillingClient { _ in throw GCPAPIError.unauthorized },
            computeClient: StubComputeClient { _ in throw GCPAPIError.unauthorized },
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()

        XCTAssertTrue(store.menuBarNeedsAttention)
        if case .failed(_, let command) = store.currentMonthCompute {
            XCTAssertEqual(command, "gcloud auth login --configuration=personal")
        } else {
            XCTFail("Expected failed compute state with reauthCommand")
        }
    }

    func testInvalidatesCachedTokenAndRetriesOnceOnUnauthorized() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        let tokenProvider = StubTokenProvider(result: .success("ya29.expired"))

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int {
                lock.lock()
                defer { lock.unlock() }
                value += 1
                return value
            }
        }
        let calls = Counter()
        let computeClient = StubComputeClient { month in
            if calls.next() == 1 {
                throw GCPAPIError.unauthorized
            }
            return ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 3,
                completedMinutes: 30,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: tokenProvider,
            billingClient: StubBillingClient { _ in throw GCPAPIError.unauthorized },
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()

        let invalidations = await tokenProvider.invalidationCount
        XCTAssertEqual(invalidations, 1)
        if case .loaded(let snapshot) = store.currentMonthCompute {
            XCTAssertEqual(snapshot.completedVMCount, 3)
        } else {
            XCTFail("Expected retry after 401 to succeed")
        }
    }

    func testAutoDiscoversBigQueryTableWhenUnconfiguredInSettings() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
        let profileStore = ProfileStore(userDefaults: defaults)
        let discovered = try BigQueryTableReference(rawValue: "proj-1.billing.gcp_billing_export_v1_123456")

        let billingClient = StubBillingClient(discoveredTable: discovered) { month in
            BillingSnapshot(
                month: month,
                currency: "USD",
                grossCost: 20.0,
                creditsTotal: -20.0,
                totalNetCost: 0.0,
                projects: [],
                services: [],
                fetchedAt: Date()
            )
        }
        let computeClient = StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 0,
                completedMinutes: 0,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()

        if case .loaded(let snapshot) = store.currentMonthBilling {
            XCTAssertEqual(snapshot.grossCost, 20.0, accuracy: 0.001)
            XCTAssertEqual(snapshot.totalNetCost, 0.0, accuracy: 0.001)
        } else {
            XCTFail("Expected auto-discovered BigQuery table to load billing snapshot")
        }
    }
    private func makeEmptyComputeClient() -> StubComputeClient {
        StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 0,
                completedMinutes: 0,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }
    }

    private func makeGCloudProfile() -> Profile {
        Profile(
            id: "gcloud:personal",
            displayName: "personal",
            projectID: "proj-1",
            authMode: .gcloud(configurationName: "personal"),
            isDiscovered: true
        )
    }

    func testRetriesDiscoveryAfterNoTableFound() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = makeGCloudProfile()
        let billingClient = StubBillingClient(discoveredTable: nil) { month in
            makeBillingSnapshot(month)
        }
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.currentMonthBilling, .unconfigured)

        await billingClient.setDiscoveredTable(try BigQueryTableReference(rawValue: "proj-1.billing.export_v1"))
        await store.refreshNow()

        guard case .loaded = store.currentMonthBilling else {
            return XCTFail("Expected billing to load after the table appears, got \(store.currentMonthBilling)")
        }
        let discoverCalls = await billingClient.discoverCallCount
        XCTAssertEqual(discoverCalls, 2)
    }

    func testTransientDiscoveryFailureKeepsBilling() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = makeGCloudProfile()
        let billingClient = StubBillingClient(
            discoveredTable: try BigQueryTableReference(rawValue: "proj-1.billing.export_v1")
        ) { month in
            makeBillingSnapshot(month)
        }
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        guard case .loaded(let earlier) = store.currentMonthBilling else {
            return XCTFail("Expected billing to load, got \(store.currentMonthBilling)")
        }

        await billingClient.setDiscoveryError(GCPAPIError.httpStatus(503, "down"))
        await store.updateActiveProfileSettings(ProfileSettings(vmNamePrefix: "ghr-"))

        XCTAssertEqual(store.currentMonthBilling, .stale(earlier, errorMessage: "HTTP 503: down"))
        let discoverCalls = await billingClient.discoverCallCount
        XCTAssertEqual(discoverCalls, 2)
    }

    func testDropsDiscoveredTableAfterNotFound() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = makeGCloudProfile()
        let calls = CallCounter()
        let billingClient = StubBillingClient(
            discoveredTable: try BigQueryTableReference(rawValue: "proj-1.billing.export_v1")
        ) { month in
            if calls.next() == 1 {
                throw GCPAPIError.notFound("Not found: Table")
            }
            return makeBillingSnapshot(month)
        }
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        await store.refreshNow()

        guard case .loaded = store.currentMonthBilling else {
            return XCTFail("Expected billing to load after rediscovery, got \(store.currentMonthBilling)")
        }
        let discoverCalls = await billingClient.discoverCallCount
        XCTAssertEqual(discoverCalls, 2)
    }

    func testRemovingServiceAccountProfileClearsItsSettings() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profileStore = ProfileStore(userDefaults: defaults)
        let id = "sa:proj-1:abcd1234"
        let profile = Profile(
            id: id,
            displayName: "proj-1",
            projectID: "proj-1",
            account: "reader@proj-1.iam.gserviceaccount.com",
            authMode: .serviceAccount(keychainAccount: id, clientEmail: "reader@proj-1.iam.gserviceaccount.com"),
            isDiscovered: false
        )
        profileStore.appendManualProfile(profile)
        profileStore.saveSettings(ProfileSettings(vmNamePrefix: "ghr-"), for: id)
        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [] }
        )

        await store.removeServiceAccountProfile(id)

        XCTAssertTrue(profileStore.loadManualProfiles().isEmpty)
        XCTAssertEqual(profileStore.settings(for: id), ProfileSettings())
    }
    func testCheckingForUpdatesDuringInstallKeepsInstallingState() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = StubUpdater(release: makeRelease())
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { _ in throw GCPAPIError.notFound("unused") },
            computeClient: StubComputeClient { _ in throw GCPAPIError.notFound("unused") },
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            updater: updater,
            currentVersionProvider: { "0.1.0" },
            discoveredProfilesProvider: { [] }
        )
        await store.checkForUpdates(manual: true)
        let install = Task { await store.installAvailableUpdate() }
        while await !updater.installStarted {
            await Task.yield()
        }

        await store.checkForUpdates(manual: true)
        XCTAssertEqual(store.updateState, .installing(makeRelease()))

        await updater.finishInstall(throwing: AppUpdaterError.checksumMismatch)
        await install.value
        XCTAssertEqual(store.updateState, .failed(AppUpdaterError.checksumMismatch.localizedDescription))
    }
    func testInvalidRequestFailsInsteadOfShowingStaleData() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"), for: profile.id)
        let calls = CallCounter()
        let billingClient = StubBillingClient { month in
            if calls.next() == 1 {
                return makeBillingSnapshot(month)
            }
            throw GCPAPIError.invalidRequest("Invalid GCP project ID")
        }
        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        await store.refreshNow()

        XCTAssertEqual(store.currentMonthBilling, .failed(errorMessage: "Invalid GCP project ID", reauthCommand: nil))
    }
    func testReturningToCurrentMonthShowsLatestCurrentData() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let currentMonth = YearMonth.current()
        let previousMonth = currentMonth.previous()
        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"), for: profile.id)
        let billingClient = StubBillingClient { month in
            makeBillingSnapshot(month, total: month == currentMonth ? 14.32 : 9.50)
        }
        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        await store.selectMonth(previousMonth)
        await billingClient.setHandler { month in
            makeBillingSnapshot(month, total: month == currentMonth ? 20.00 : 9.50)
        }
        await store.refreshNow()

        guard case .loaded(let past) = store.popoverBilling else {
            return XCTFail("Expected past month billing, got \(store.popoverBilling)")
        }
        XCTAssertEqual(past.month, previousMonth)
        XCTAssertEqual(past.totalNetCost, 9.50, accuracy: 0.001)

        await store.selectMonth(currentMonth)

        guard case .loaded(let current) = store.popoverBilling else {
            return XCTFail("Expected current month billing, got \(store.popoverBilling)")
        }
        XCTAssertEqual(current.totalNetCost, 20.00, accuracy: 0.001)
        XCTAssertEqual(store.menuBarColumns, [.init("$", "20")])
    }
    func testMonthRolloverKeepsPopoverOnLiveMonth() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let november = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let december = try XCTUnwrap(YearMonth(isoString: "2026-12"))
        let clock = MonthClock(november)
        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"), for: profile.id)
        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            discoveredProfilesProvider: { [profile] },
            currentMonthProvider: { clock.month }
        )
        await store.refreshNow()

        clock.month = december

        XCTAssertEqual(store.selectedMonth, december)
        guard case .loaded = store.popoverBilling else {
            return XCTFail("Expected the popover to keep showing live billing after rollover, got \(store.popoverBilling)")
        }
    }
    func testUpdateCheckInFlightWhenInstallStartsKeepsInstallingState() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = StubUpdater(release: makeRelease())
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { _ in throw GCPAPIError.notFound("unused") },
            computeClient: StubComputeClient { _ in throw GCPAPIError.notFound("unused") },
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: makeUnconfiguredAntigravityClient(),
            updater: updater,
            currentVersionProvider: { "0.1.0" },
            discoveredProfilesProvider: { [] }
        )
        await store.checkForUpdates(manual: true)
        await updater.setHoldChecks(true)
        let backgroundCheck = Task { await store.checkForUpdates(manual: false) }
        while await updater.heldCheckCount < 1 {
            await Task.yield()
        }

        let install = Task { await store.installAvailableUpdate() }
        while await !updater.installStarted {
            await Task.yield()
        }
        await updater.releaseHeldChecks()
        await backgroundCheck.value

        XCTAssertEqual(store.updateState, .installing(makeRelease()))

        await updater.finishInstall(throwing: AppUpdaterError.checksumMismatch)
        await install.value
    }

    func testFormatCurrencyAvoidsNegativeZero() {
        XCTAssertEqual(MonitorStore.formatCurrency(-0.0, currency: "USD"), "$0.00")
        XCTAssertEqual(MonitorStore.formatCurrency(-0.0, currency: "CZK"), "CZK\u{00A0}0.00")
        XCTAssertEqual(MonitorStore.formatCurrency(-1e-12, currency: "CZK"), "CZK\u{00A0}0.00")
        XCTAssertEqual(MonitorStore.formatCurrency(-0.0049, currency: "CZK"), "CZK\u{00A0}0.00")
        XCTAssertEqual(MonitorStore.formatCurrency(-0.005, currency: "USD"), "$0.00")
        XCTAssertEqual(MonitorStore.formatCurrency(-0.0051, currency: "USD"), "-$0.01")
        XCTAssertEqual(MonitorStore.formatCurrency(-11.88, currency: "CZK"), "-CZK\u{00A0}11.88")
        XCTAssertEqual(MonitorStore.formatCurrency(11.88, currency: "CZK"), "CZK\u{00A0}11.88")
    }

    func testMenuBarShowsAntigravityQuotaWhenNetSpendIsZeroIncludingCreditCoveredMonth() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let billingClient = StubBillingClient { month in
            BillingSnapshot(
                month: month,
                currency: "USD",
                grossCost: 42.50,
                creditsTotal: -42.50,
                totalNetCost: 0.0,
                projects: [],
                services: [],
                fetchedAt: Date()
            )
        }
        let computeClient = StubComputeClient { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [],
                completedVMCount: 0,
                completedMinutes: 0,
                activeMinutes: 0,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }
        let antigravityClient = StubAntigravityClient { now in
            makeAntigravitySnapshot(fiveHour: 0.79, weekly: 0.68, fetchedAt: now)
        }

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: billingClient,
            computeClient: computeClient,
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: antigravityClient,
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("G", "68")])

        await computeClient.setHandler { month in
            ComputeSnapshot(
                month: month,
                runningVMs: [
                    RunningVM(id: "1", name: "vm-1", zone: "europe-west4-a", machineType: "c3d-standard-4", startedAt: Date())
                ],
                completedVMCount: 0,
                completedMinutes: 0,
                activeMinutes: 10,
                hourlyRateUSD: 0.059,
                fetchedAt: Date()
            )
        }
        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("G", "68")])
    }

    func testPositiveSpendCoexistsWithWeeklyQuota() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month, total: 0.01) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: StubAntigravityClient { now in
                makeAntigravitySnapshot(fiveHour: 0.79, weekly: 0.68, fetchedAt: now)
            },
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.menuBarColumns, [.init("$", "<1"), .init("G", "68")])
        if case .loaded = store.antigravityUsage {
        } else {
            XCTFail("Expected antigravityUsage to remain loaded for popover display")
        }
    }

    func testMissingAgySetsUnconfiguredAndKeepsCurrencyMenuBar() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month, total: 0.0) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: StubAntigravityClient { _ in throw AntigravityUsageError.cliNotFound },
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        XCTAssertEqual(store.antigravityUsage, .unconfigured)
        XCTAssertEqual(store.menuBarColumns, [])
        XCTAssertEqual(store.menuBarTitle, "$0.00")
        XCTAssertFalse(store.menuBarNeedsAttention)
    }

    func testAntigravityTransientErrorPreservesStaleDataWithoutAttentionIcon() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let profile = makeGCloudProfile()
        let profileStore = ProfileStore(userDefaults: defaults)
        profileStore.saveSettings(
            ProfileSettings(bigQueryTable: "proj-1.billing.export_v1"),
            for: profile.id
        )

        let antigravityClient = StubAntigravityClient { now in
            makeAntigravitySnapshot(fiveHour: 0.79, weekly: 0.68, fetchedAt: now)
        }
        let store = MonitorStore(
            profileStore: profileStore,
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month, total: 0.0) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: antigravityClient,
            discoveredProfilesProvider: { [profile] }
        )

        await store.refreshNow()
        await antigravityClient.setHandler { _ in throw AntigravityUsageError.commandFailed("offline") }
        await store.refreshNow()

        if case .stale(let snapshot, let message) = store.antigravityUsage {
            XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 68)
            XCTAssertEqual(message, "offline")
        } else {
            XCTFail("Expected stale antigravityUsage, got \(store.antigravityUsage)")
        }
        XCTAssertFalse(store.menuBarNeedsAttention)
        XCTAssertEqual(store.menuBarColumns, [.init("G", "68")])
    }

    func testAntigravityRefreshesEvenWithoutGCPProfiles() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: StubAntigravityClient { now in
                makeAntigravitySnapshot(fiveHour: 0.79, weekly: 0.68, fetchedAt: now)
            },
            discoveredProfilesProvider: { [] }
        )

        await store.refreshNow()

        if case .loaded = store.antigravityUsage {
        } else {
            XCTFail("Expected antigravityUsage to load even without GCP profiles")
        }
        XCTAssertEqual(store.menuBarColumns, [.init("G", "68")])
    }

    func testUpdatingCustomAgyPathTriggersImmediateAntigravityRefresh() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = StubAntigravityClient { _ in throw AntigravityUsageError.cliNotFound }
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: client,
            discoveredProfilesProvider: { [] }
        )

        await store.refreshAntigravityUsage()
        XCTAssertEqual(store.antigravityUsage, .unconfigured)

        await client.setHandler { now in
            makeAntigravitySnapshot(fiveHour: 0.85, weekly: 0.72, fetchedAt: now)
        }
        var updated = store.globalSettings
        updated.customAgyPath = "/custom/bin/agy"
        store.updateGlobalSettings(updated)

        for _ in 0..<20 {
            if case .loaded = store.antigravityUsage {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        if case .loaded(let snapshot) = store.antigravityUsage {
            XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 72)
        } else {
            XCTFail("Expected updating customAgyPath to trigger an immediate refresh, got \(store.antigravityUsage)")
        }
    }

    func testOverlappingAntigravityRefreshIgnoresStaleCompletion() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = ControllableAntigravityClient()
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: client,
            discoveredProfilesProvider: { [] }
        )

        let firstRefresh = Task { await store.refreshAntigravityUsage() }
        while await client.pendingCount < 1 {
            await Task.yield()
        }

        let secondRefresh = Task { await store.refreshAntigravityUsage() }
        while await client.pendingCount < 2 {
            await Task.yield()
        }

        let newer = makeAntigravitySnapshot(fiveHour: 0.80, weekly: 0.70, fetchedAt: Date())
        await client.resolve(index: 1, with: .success(newer))
        await secondRefresh.value

        await client.resolve(index: 0, with: .failure(AntigravityUsageError.commandFailed("timed out")))
        await firstRefresh.value

        if case .loaded(let snapshot) = store.antigravityUsage {
            XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 70)
        } else {
            XCTFail("Expected newer Antigravity snapshot to survive older failed refresh, got \(store.antigravityUsage)")
        }
    }

    func testRefreshingWhileUnconfiguredDoesNotFlashLoadingState() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = ControllableAntigravityClient()
        let store = MonitorStore(
            profileStore: ProfileStore(userDefaults: defaults),
            keychain: StubKeychain(),
            tokenProvider: StubTokenProvider(),
            billingClient: StubBillingClient { month in makeBillingSnapshot(month) },
            computeClient: makeEmptyComputeClient(),
            claudeClient: FixedUsage(), codexClient: FixedUsage(),
            antigravityClient: client,
            discoveredProfilesProvider: { [] }
        )

        let first = Task { await store.refreshAntigravityUsage() }
        while await client.pendingCount < 1 {
            await Task.yield()
        }
        await client.resolve(index: 0, with: .failure(AntigravityUsageError.cliNotFound))
        await first.value
        XCTAssertEqual(store.antigravityUsage, .unconfigured)

        let second = Task { await store.refreshAntigravityUsage() }
        while await client.pendingCount < 2 {
            await Task.yield()
        }
        XCTAssertEqual(store.antigravityUsage, .unconfigured)

        await client.resolve(index: 1, with: .failure(AntigravityUsageError.cliNotFound))
        await second.value
        XCTAssertEqual(store.antigravityUsage, .unconfigured)
    }
}

private actor ControllableAntigravityClient: AntigravityUsageFetching {
    private var continuations: [CheckedContinuation<AntigravityUsageSnapshot, Error>?] = []

    var pendingCount: Int {
        continuations.count
    }

    func fetchUsage(now: Date) async throws -> AntigravityUsageSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func resolve(index: Int, with result: Result<AntigravityUsageSnapshot, Error>) {
        guard index < continuations.count, let continuation = continuations[index] else { return }
        continuations[index] = nil
        continuation.resume(with: result)
    }
}

private actor StubAntigravityClient: AntigravityUsageFetching {
    var handler: @Sendable (Date) throws -> AntigravityUsageSnapshot

    init(handler: @escaping @Sendable (Date) throws -> AntigravityUsageSnapshot) {
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping @Sendable (Date) throws -> AntigravityUsageSnapshot) {
        handler = newHandler
    }

    func fetchUsage(now: Date) async throws -> AntigravityUsageSnapshot {
        try handler(now)
    }
}

private func makeUnconfiguredAntigravityClient() -> StubAntigravityClient {
    StubAntigravityClient { _ in throw AntigravityUsageError.cliNotFound }
}

private func makeAntigravitySnapshot(
    fiveHour: Double,
    weekly: Double,
    fetchedAt: Date
) -> AntigravityUsageSnapshot {
    AntigravityUsageSnapshot(
        description: "Quota",
        groups: [
            AntigravityQuotaGroup(
                name: "Gemini Models",
                description: "Gemini 4 Neon",
                buckets: [
                    AntigravityQuotaBucket(
                        id: "gemini-weekly",
                        name: "Weekly Limit Remaining",
                        description: "",
                        window: .weekly,
                        remainingFraction: weekly,
                        resetTime: fetchedAt.addingTimeInterval(3600 * 24 * 6),
                        isDisabled: false
                    ),
                    AntigravityQuotaBucket(
                        id: "gemini-5h",
                        name: "Five Hour Limit Remaining",
                        description: "",
                        window: .fiveHour,
                        remainingFraction: fiveHour,
                        resetTime: fetchedAt.addingTimeInterval(3600 * 2),
                        isDisabled: false
                    )
                ]
            )
        ],
        fetchedAt: fetchedAt
    )
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private func makeBillingSnapshot(_ month: YearMonth, total: Double = 5.0) -> BillingSnapshot {
    BillingSnapshot(
        month: month,
        currency: "USD",
        totalNetCost: total,
        projects: [],
        services: [],
        fetchedAt: Date()
    )
}

private final class MonthClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: YearMonth

    init(_ month: YearMonth) {
        current = month
    }

    var month: YearMonth {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

private actor TurnProbe: SubscriptionFetching {
    private(set) var count = 0

    func fetchUsage(now: Date) throws -> SubscriptionUsage {
        count += 1
        let turns = count == 1 ? 1 : 0
        let json = #"{"local_command":"usage","num_turns":\#(turns),"result":"Current week (all models): 15% used"}"#
        return try ClaudeUsageParser.parse(Data(json.utf8), now: now)
    }
}
