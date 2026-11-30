import XCTest
@testable import GCPBarCore

final class ProfileSettingsDraftTests: XCTestCase {
    func testRoundTripKeepsSettings() throws {
        let settings = ProfileSettings(
            bigQueryTable: "p.d.t",
            vmNamePrefix: "ghr-",
            estimatedHourlyRateUSD: 0.075,
            creditGrantMode: .monthly,
            creditGrantAmount: 10
        )
        XCTAssertEqual(try ProfileSettingsDraft(settings).applying(to: settings), settings)
    }

    func testEmptyTableBecomesNil() throws {
        var draft = ProfileSettingsDraft(ProfileSettings(bigQueryTable: "p.d.t"))
        draft.bigQueryTable = "  "
        XCTAssertNil(try draft.applying(to: ProfileSettings()).bigQueryTable)
    }

    func testMalformedTableThrows() {
        var draft = ProfileSettingsDraft(ProfileSettings())
        draft.bigQueryTable = "a.b; DROP"
        XCTAssertThrowsError(try draft.applying(to: ProfileSettings())) { error in
            XCTAssertEqual(error as? ProfileSettingsDraftError, .invalidTable)
        }
    }

    func testNegativeRateThrows() {
        var draft = ProfileSettingsDraft(ProfileSettings())
        draft.hourlyRate = "-1"
        XCTAssertThrowsError(try draft.applying(to: ProfileSettings())) { error in
            XCTAssertEqual(error as? ProfileSettingsDraftError, .invalidRate)
        }
    }

    func testMonthlyDropsStartDate() throws {
        var draft = ProfileSettingsDraft(ProfileSettings())
        draft.creditGrantMode = .monthly
        draft.creditGrantAmount = "10"
        draft.creditGrantStartDate = "2026-01-01"
        let result = try draft.applying(to: ProfileSettings())
        XCTAssertEqual(result.creditGrantAmount, 10)
        XCTAssertNil(result.creditGrantStartDate)
    }

    func testOneTimeWithoutDateThrows() {
        var draft = ProfileSettingsDraft(ProfileSettings())
        draft.creditGrantMode = .oneTime
        draft.creditGrantAmount = "300"
        draft.creditGrantStartDate = ""
        XCTAssertThrowsError(try draft.applying(to: ProfileSettings())) { error in
            XCTAssertEqual(error as? ProfileSettingsDraftError, .invalidGrantStartDate)
        }
    }

    func testNonPositiveAmountThrows() {
        var draft = ProfileSettingsDraft(ProfileSettings())
        draft.creditGrantAmount = "0"
        XCTAssertThrowsError(try draft.applying(to: ProfileSettings())) { error in
            XCTAssertEqual(error as? ProfileSettingsDraftError, .invalidCreditAmount)
        }
    }

    func testBlankGrantClearsIt() throws {
        let base = ProfileSettings(creditGrantMode: .oneTime, creditGrantAmount: 300, creditGrantStartDate: "2026-01-15")
        var draft = ProfileSettingsDraft(base)
        draft.creditGrantAmount = ""
        draft.creditGrantStartDate = ""
        let result = try draft.applying(to: base)
        XCTAssertNil(result.creditGrantAmount)
        XCTAssertNil(result.creditGrantStartDate)
        XCTAssertEqual(result.creditGrantMode, .oneTime)
    }

    func testPreservesNonDraftFields() throws {
        let base = ProfileSettings(authModeOverride: .gcloud(configurationName: "x"))
        let result = try ProfileSettingsDraft(base).applying(to: base)
        XCTAssertEqual(result.authModeOverride, .gcloud(configurationName: "x"))
    }

    func testFormatsAmountAndRate() {
        let draft = ProfileSettingsDraft(ProfileSettings(estimatedHourlyRateUSD: 0.059, creditGrantAmount: 10))
        XCTAssertEqual(draft.creditGrantAmount, "10.00")
        XCTAssertEqual(draft.hourlyRate, "0.059")
    }
}
