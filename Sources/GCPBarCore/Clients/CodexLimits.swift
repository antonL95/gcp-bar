import Foundation

enum CodexLimits {
    private struct Reply: Decodable {
        let id: Int
        let error: Failure?
        let result: Limits
        struct Failure: Decodable {}
    }

    private struct Limits: Decodable {
        let selected: Snapshot

        private enum Keys: CodingKey { case rateLimitsByLimitId, rateLimits, codex }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            if values.contains(.rateLimitsByLimitId), try !values.decodeNil(forKey: .rateLimitsByLimitId),
               let snapshot = try values.nestedContainer(keyedBy: Keys.self, forKey: .rateLimitsByLimitId)
                .decodeIfPresent(Snapshot.self, forKey: .codex) {
                selected = snapshot
            } else {
                selected = try values.decode(Snapshot.self, forKey: .rateLimits)
            }
        }
    }

    private struct Snapshot: Decodable {
        let primary: Window?
        let secondary: Window?
        let credits: Credits?
    }

    private struct Credits: Decodable {
        let hasCredits: Bool
        let unlimited: Bool
        let balance: String?
    }

    private struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Double?

        var usage: UsageWindow {
            let label = switch windowDurationMins {
            case 300: "5-hour limit"
            case 10080: "Weekly limit"
            case let minutes?: "\(minutes) min limit"
            case nil: "Limit"
            }
            return UsageWindow(label, used: usedPercent, weekly: windowDurationMins == 10080,
                               reset: resetsAt.map { .date(Date(timeIntervalSince1970: $0)) })
        }
    }

    static func parse(_ data: Data, now: Date) throws -> SubscriptionUsage {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              reply.id == 2, reply.error == nil else { throw UsageFailure.invalidOutput }
        let limits = reply.result.selected
        let windows = [limits.primary, limits.secondary].compactMap { $0?.usage }
        guard !windows.isEmpty else { throw UsageFailure.invalidOutput }
        let credits = limits.credits.flatMap { $0.hasCredits ? UsageCredits(balance: $0.balance, unlimited: $0.unlimited) : nil }
        return SubscriptionUsage(windows, at: now, credits: credits)
    }
}
