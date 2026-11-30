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
        guard let entry = loadRawProfileSettings()[profileID] else {
            return ProfileSettings()
        }
        return Self.decode(ProfileSettings.self, fromJSONObject: entry) ?? ProfileSettings()
    }

    public func saveSettings(_ settings: ProfileSettings, for profileID: String) {
        guard let encoded = Self.jsonObject(encoding: settings) else { return }
        var raw = loadRawProfileSettings()
        raw[profileID] = encoded
        storeJSONObject(raw, forKey: profileSettingsKey)
    }

    public func removeSettings(for profileID: String) {
        var raw = loadRawProfileSettings()
        guard raw.removeValue(forKey: profileID) != nil else { return }
        storeJSONObject(raw, forKey: profileSettingsKey)
    }

    public func loadManualProfiles() -> [Profile] {
        loadRawManualProfiles().compactMap { Self.decode(Profile.self, fromJSONObject: $0) }
    }

    public func saveManualProfiles(_ profiles: [Profile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            userDefaults.set(data, forKey: manualProfilesKey)
        }
    }

    public func appendManualProfile(_ profile: Profile) {
        guard let encoded = Self.jsonObject(encoding: profile) else { return }
        storeJSONObject(loadRawManualProfiles() + [encoded], forKey: manualProfilesKey)
    }

    public func removeManualProfile(id: String) {
        let remaining = loadRawManualProfiles().filter { element in
            Self.decode(Profile.self, fromJSONObject: element)?.id != id
        }
        storeJSONObject(remaining, forKey: manualProfilesKey)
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

    private func loadRawProfileSettings() -> [String: Any] {
        guard let data = userDefaults.data(forKey: profileSettingsKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return raw
    }

    private func loadRawManualProfiles() -> [Any] {
        guard let data = userDefaults.data(forKey: manualProfilesKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        return raw
    }

    private func storeJSONObject(_ object: Any, forKey key: String) {
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            userDefaults.set(data, forKey: key)
        }
    }

    private static func jsonObject<T: Encodable>(encoding value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func decode<T: Decodable>(_ type: T.Type, fromJSONObject object: Any) -> T? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}
