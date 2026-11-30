import Foundation

public enum ProfileSettingsDraftError: Error, Equatable, LocalizedError {
    case invalidTable
    case invalidRate
    case invalidCreditAmount
    case invalidGrantStartDate

    public var errorDescription: String? {
        switch self {
        case .invalidTable:
            return "Invalid BigQuery table format. Use project.dataset.table."
        case .invalidRate:
            return "Hourly rate must be a non-negative number."
        case .invalidCreditAmount:
            return "Credit allowance must be a positive number."
        case .invalidGrantStartDate:
            return "Grant start date must be a valid YYYY-MM-DD date."
        }
    }
}

public struct ProfileSettingsDraft: Equatable, Sendable {
    public var bigQueryTable: String
    public var bigQueryQueryProjectID: String
    public var creditGrantMode: CreditGrantMode
    public var creditGrantAmount: String
    public var creditGrantStartDate: String
    public var vmNamePrefix: String
    public var hourlyRate: String

    public init(_ settings: ProfileSettings) {
        bigQueryTable = settings.bigQueryTable ?? ""
        bigQueryQueryProjectID = settings.bigQueryQueryProjectID ?? ""
        creditGrantMode = settings.creditGrantMode
        creditGrantAmount = settings.creditGrantAmount.map { String(format: "%.2f", $0) } ?? ""
        creditGrantStartDate = settings.creditGrantStartDate ?? ""
        vmNamePrefix = settings.vmNamePrefix
        hourlyRate = String(format: "%.3f", settings.estimatedHourlyRateUSD)
    }

    public func applying(to base: ProfileSettings) throws(ProfileSettingsDraftError) -> ProfileSettings {
        let table = Self.trimmed(bigQueryTable)
        if !table.isEmpty {
            guard (try? BigQueryTableReference(rawValue: table)) != nil else {
                throw .invalidTable
            }
        }

        guard let rate = Double(Self.trimmed(hourlyRate)), rate >= 0 else {
            throw .invalidRate
        }

        let grant = try parsedGrant()
        let queryProject = Self.trimmed(bigQueryQueryProjectID)

        var settings = base
        settings.bigQueryTable = table.isEmpty ? nil : table
        settings.bigQueryQueryProjectID = queryProject.isEmpty ? nil : queryProject
        settings.creditGrantMode = creditGrantMode
        settings.creditGrantAmount = grant?.amount
        settings.creditGrantStartDate = grant?.startDate
        settings.vmNamePrefix = Self.trimmed(vmNamePrefix)
        settings.estimatedHourlyRateUSD = rate
        return settings
    }

    private func parsedGrant() throws(ProfileSettingsDraftError) -> CreditGrantConfig? {
        let amountText = Self.trimmed(creditGrantAmount)
        let startDate = Self.trimmed(creditGrantStartDate)
        guard !amountText.isEmpty || (creditGrantMode == .oneTime && !startDate.isEmpty) else {
            return nil
        }
        guard let amount = Double(amountText), amount > 0 else {
            throw .invalidCreditAmount
        }
        guard let grant = try? CreditGrantConfig(mode: creditGrantMode, amount: amount, startDate: startDate) else {
            throw .invalidGrantStartDate
        }
        return grant
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
