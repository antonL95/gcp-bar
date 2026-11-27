import XCTest
@testable import GCPBarCore

final class ProfileStoreTests: XCTestCase {
    func testPersistsProfileSettingsManualProfilesAndGlobalSettings() throws {
        let suiteName = "com.gcpbar.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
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
}
