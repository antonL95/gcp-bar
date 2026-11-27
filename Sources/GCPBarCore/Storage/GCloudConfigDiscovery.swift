import Foundation

public enum GCloudConfigDiscovery {
    public static func defaultConfigurationsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/gcloud/configurations", isDirectory: true)
    }

    public static func discoverProfiles(in directory: URL = defaultConfigurationsDirectory()) -> [Profile] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let prefix = "config_"
        var discovered: [Profile] = []

        for fileURL in entries where fileURL.lastPathComponent.hasPrefix(prefix) {
            let configName = String(fileURL.lastPathComponent.dropFirst(prefix.count))
            guard !configName.isEmpty,
                  let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }

            let core = parseCoreSection(from: content)
            guard let projectID = core["project"], !projectID.isEmpty else {
                continue
            }

            let account = core["account"].flatMap { $0.isEmpty ? nil : $0 }
            let profile = Profile(
                id: "gcloud:\(configName)",
                displayName: configName,
                projectID: projectID,
                account: account,
                authMode: .gcloud(configurationName: configName),
                isDiscovered: true
            )
            discovered.append(profile)
        }

        return discovered.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private static func parseCoreSection(from content: String) -> [String: String] {
        var values: [String: String] = [:]
        var currentSection: String?

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                currentSection = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard currentSection == "core", let separatorIndex = line.firstIndex(of: "=") else {
                continue
            }
            let key = line[..<separatorIndex].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separatorIndex)...].trimmingCharacters(in: .whitespaces)
            values[key] = value
        }

        return values
    }
}
