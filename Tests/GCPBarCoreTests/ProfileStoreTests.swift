import XCTest
@testable import GCPBarCore

final class ProfileStoreTests: XCTestCase {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "com.gcpbar.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeServiceAccountProfile(_ id: String) -> Profile {
        Profile(
            id: id,
            displayName: id,
            projectID: "proj",
            account: "reader@proj.iam.gserviceaccount.com",
            authMode: .serviceAccount(keychainAccount: id, clientEmail: "reader@proj.iam.gserviceaccount.com"),
            isDiscovered: false
        )
    }

    private func rawJSON(_ defaults: UserDefaults, key: String) throws -> Any {
        try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key)))
    }

    func testSaveSettingsPreservesUndecodableEntries() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            Data(#"{"broken":{"vmNamePrefix":42},"ok":{"vmNamePrefix":"ghr-"}}"#.utf8),
            forKey: "gcpbar.profileSettings"
        )
        let store = ProfileStore(userDefaults: defaults)

        XCTAssertEqual(store.settings(for: "ok").vmNamePrefix, "ghr-")
        XCTAssertEqual(store.settings(for: "broken"), ProfileSettings())

        store.saveSettings(ProfileSettings(vmNamePrefix: "x"), for: "new")

        let raw = try XCTUnwrap(rawJSON(defaults, key: "gcpbar.profileSettings") as? [String: Any])
        XCTAssertEqual((raw["broken"] as? [String: Any])?["vmNamePrefix"] as? Int, 42)
        XCTAssertEqual(store.settings(for: "ok").vmNamePrefix, "ghr-")
        XCTAssertEqual(store.settings(for: "new").vmNamePrefix, "x")
    }

    func testRemoveSettingsDeletesOnlyThatEntry() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(userDefaults: defaults)
        store.saveSettings(ProfileSettings(vmNamePrefix: "a-"), for: "a")
        store.saveSettings(ProfileSettings(vmNamePrefix: "b-"), for: "b")

        store.removeSettings(for: "a")

        XCTAssertEqual(store.settings(for: "a"), ProfileSettings())
        XCTAssertEqual(store.settings(for: "b").vmNamePrefix, "b-")
    }

    func testManualProfileAppendAndRemovePreserveUndecodableEntries() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let p1 = makeServiceAccountProfile("sa:one")
        let p2 = makeServiceAccountProfile("sa:two")
        let p1JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p1)))
        defaults.set(
            try JSONSerialization.data(withJSONObject: [["garbage": true], p1JSON]),
            forKey: "gcpbar.manualProfiles"
        )
        let store = ProfileStore(userDefaults: defaults)

        store.appendManualProfile(p2)
        XCTAssertEqual(store.loadManualProfiles(), [p1, p2])
        XCTAssertEqual((try rawJSON(defaults, key: "gcpbar.manualProfiles") as? [Any])?.count, 3)

        store.removeManualProfile(id: p1.id)
        XCTAssertEqual(store.loadManualProfiles(), [p2])
        let raw = try XCTUnwrap(rawJSON(defaults, key: "gcpbar.manualProfiles") as? [Any])
        XCTAssertEqual(raw.count, 2)
        XCTAssertEqual((raw.first as? [String: Any])?["garbage"] as? Bool, true)
    }

    func testPersistsProfileSettingsManualProfilesAndGlobalSettings() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ProfileStore(userDefaults: defaults)

        XCTAssertNil(store.loadActiveProfileID())
        XCTAssertEqual(store.settings(for: "gcloud:personal").estimatedHourlyRateUSD, 0.059)
        XCTAssertEqual(store.loadGlobalSettings().bigQueryRefreshMinutes, 15)
        XCTAssertEqual(store.loadGlobalSettings().computeRefreshMinutes, 5)

        store.saveActiveProfileID("sa:billing-reader")
        XCTAssertEqual(store.loadActiveProfileID(), "sa:billing-reader")

        let customSettings = ProfileSettings(
            bigQueryTable: "my-proj.billing_export.gcp_billing_export_v1_ABC",
            bigQueryQueryProjectID: "query-proj",
            vmNamePrefix: "ghr-",
            estimatedHourlyRateUSD: 0.075
        )
        store.saveSettings(customSettings, for: "gcloud:personal")
        XCTAssertEqual(store.settings(for: "gcloud:personal"), customSettings)

        let manual = Profile(
            id: "sa:billing-reader",
            displayName: "Billing Reader",
            projectID: "proj-prod",
            account: "reader@proj-prod.iam.gserviceaccount.com",
            authMode: .serviceAccount(
                keychainAccount: "sa:billing-reader",
                clientEmail: "reader@proj-prod.iam.gserviceaccount.com"
            ),
            isDiscovered: false
        )
        store.saveManualProfiles([manual])
        XCTAssertEqual(store.loadManualProfiles(), [manual])

        let global = GlobalSettings(
            bigQueryRefreshMinutes: 30,
            computeRefreshMinutes: 10,
            customGCloudPath: "/opt/homebrew/bin/gcloud"
        )
        store.saveGlobalSettings(global)
        XCTAssertEqual(store.loadGlobalSettings(), global)
    }
    func testProfileSettingsCreditGrantFromSavedFields() {
        XCTAssertEqual(
            ProfileSettings(creditGrantMode: .oneTime, creditGrantAmount: 300, creditGrantStartDate: "2026-01-15").creditGrant,
            .oneTime(amount: 300, startDate: "2026-01-15")
        )
        XCTAssertNil(ProfileSettings(creditGrantMode: .oneTime, creditGrantAmount: 300, creditGrantStartDate: nil).creditGrant)
        XCTAssertNil(ProfileSettings(creditGrantMode: .monthly, creditGrantAmount: nil).creditGrant)
        XCTAssertEqual(ProfileSettings(creditGrantMode: .monthly, creditGrantAmount: 10).creditGrant, .monthly(amount: 10))
    }

    func testGlobalSettingsDecodesLegacyPayloadWithAntigravityDefaults() throws {
        let legacy = Data(#"{"bigQueryRefreshMinutes":20,"computeRefreshMinutes":3}"#.utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: legacy)

        XCTAssertEqual(decoded.bigQueryRefreshMinutes, 20)
        XCTAssertEqual(decoded.computeRefreshMinutes, 3)
        XCTAssertEqual(decoded.antigravityRefreshMinutes, 5)
        XCTAssertNil(decoded.customAgyPath)

        let custom = GlobalSettings(
            bigQueryRefreshMinutes: 30,
            computeRefreshMinutes: 10,
            antigravityRefreshMinutes: 2,
            customGCloudPath: "/opt/homebrew/bin/gcloud",
            customAgyPath: "/Users/test/.local/bin/agy",
            customClaudePath: "/c",
            customCodexPath: "/x"
        )
        let encoded = try JSONEncoder().encode(custom)
        XCTAssertEqual(try JSONDecoder().decode(GlobalSettings.self, from: encoded), custom)
    }

    func testSubscriptionPaths() throws {
        let legacy = Data(#"{"antigravityRefreshMinutes":17,"customAgyPath":"/a","automaticallyCheckForUpdates":false}"#.utf8)
        var s = try JSONDecoder().decode(GlobalSettings.self, from: legacy)
        XCTAssertNil(s.customClaudePath)
        XCTAssertNil(s.customCodexPath)
        XCTAssertEqual(s.antigravityRefreshMinutes, 17)
        XCTAssertEqual(s.customAgyPath, "/a")
        XCTAssertFalse(s.automaticallyCheckForUpdates)
        s.customClaudePath = "/c"
        s.customCodexPath = "/x"
        XCTAssertEqual(try JSONDecoder().decode(GlobalSettings.self, from: JSONEncoder().encode(s)), s)
    }

    func testNormalizedGlobalSettings() {
        let paths: [WritableKeyPath<GlobalSettings, String?>] = [
            \.customGCloudPath, \.customAgyPath, \.customClaudePath, \.customCodexPath
        ]
        for path in paths {
            var settings = GlobalSettings()
            settings[keyPath: path] = "  /a "
            XCTAssertEqual(settings.normalized()[keyPath: path], "/a")
            settings[keyPath: path] = "   "
            XCTAssertNil(settings.normalized()[keyPath: path])
        }

        var updates = GlobalSettings(automaticallyCheckForUpdates: false, automaticallyInstallUpdates: true)
        XCTAssertFalse(updates.normalized().automaticallyInstallUpdates)
        updates.automaticallyCheckForUpdates = true
        XCTAssertTrue(updates.normalized().automaticallyInstallUpdates)

        let intervals = GlobalSettings(
            bigQueryRefreshMinutes: 31,
            computeRefreshMinutes: 11,
            antigravityRefreshMinutes: 7
        ).normalized()
        XCTAssertEqual(intervals.bigQueryRefreshMinutes, 31)
        XCTAssertEqual(intervals.computeRefreshMinutes, 11)
        XCTAssertEqual(intervals.antigravityRefreshMinutes, 7)
    }
}
