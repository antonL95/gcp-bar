import Foundation

public final class ProfileStore: @unchecked Sendable {
    private let userDefaults: UserDefaults
    private let activeProfileKey = "gcpbar.activeProfileID"
    private let profileSettingsKey = "gcpbar.profileSettings"
    private let manualProfilesKey = "gcpbar.manualProfiles"
    private let globalSettingsKey = "gcpbar.globalSettings"

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    public func loadActiveProfileID() -> String? {
        userDefaults.string(forKey: activeProfileKey)
    }

    public func saveActiveProfileID(_ id: String?) {
        if let id {
            userDefaults.set(id, forKey: activeProfileKey)
        } else {
            userDefaults.removeObject(forKey: activeProfileKey)
        }
    }

    public func settings(for profileID: String) -> ProfileSettings {
        loadAllProfileSettings()[profileID] ?? ProfileSettings()
    }

    public func saveSettings(_ settings: ProfileSettings, for profileID: String) {
        var all = loadAllProfileSettings()
        all[profileID] = settings
        if let data = try? JSONEncoder().encode(all) {
            userDefaults.set(data, forKey: profileSettingsKey)
        }
    }

    public func loadManualProfiles() -> [Profile] {
        guard let data = userDefaults.data(forKey: manualProfilesKey),
              let profiles = try? JSONDecoder().decode([Profile].self, from: data) else {
            return []
        }
        return profiles
    }

    public func saveManualProfiles(_ profiles: [Profile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            userDefaults.set(data, forKey: manualProfilesKey)
        }
    }

    public func loadGlobalSettings() -> GlobalSettings {
        guard let data = userDefaults.data(forKey: globalSettingsKey),
              let settings = try? JSONDecoder().decode(GlobalSettings.self, from: data) else {
            return GlobalSettings()
        }
        return settings
    }

    public func saveGlobalSettings(_ settings: GlobalSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: globalSettingsKey)
        }
    }

    private func loadAllProfileSettings() -> [String: ProfileSettings] {
        guard let data = userDefaults.data(forKey: profileSettingsKey),
              let decoded = try? JSONDecoder().decode([String: ProfileSettings].self, from: data) else {
            return [:]
        }
        return decoded
    }
}
