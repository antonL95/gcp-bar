import Foundation

enum ClaudeUsageParser {
    private struct TurnCount: Decodable {
        let num_turns: Int
    }

    private struct Envelope: Decodable {
        let local_command: String
        let result: String
    }

    static func parse(_ data: Data, now: Date, exitCode: Int32 = 0) throws -> SubscriptionUsage {
        let decoder = JSONDecoder()
        let count = try? decoder.decode(TurnCount.self, from: data)
        if let count, count.num_turns != 0 { throw UsageFailure.unexpectedTurns }
        guard exitCode == 0 else { throw UsageFailure.commandFailed }
        guard count != nil, let envelope = try? decoder.decode(Envelope.self, from: data),
              envelope.local_command == "usage" else { throw UsageFailure.invalidOutput }
        let body = envelope.result
        let pattern = try NSRegularExpression(
            pattern: #"^(Current session|Current week \(.+\))\s*:\s*([+-]?[0-9]+(?:\.[0-9]+)?)\s*%\s+used$"#
        )
        let windows = body.split(whereSeparator: \.isNewline).compactMap { line -> UsageWindow? in
            let parts = line.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
            let head = parts[0]
            guard let match = pattern.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
                  let name = Range(match.range(at: 1), in: head),
                  let percent = Range(match.range(at: 2), in: head),
                  let used = Double(head[percent]), used.isFinite else { return nil }
            let label = String(head[name])
            let reset = parts.dropFirst().first { $0.hasPrefix("resets ") }
            return UsageWindow(label, used: used, weekly: label == "Current week (all models)", reset: reset.map(UsageReset.text))
        }
        guard !windows.isEmpty else { throw UsageFailure.invalidOutput }
        return SubscriptionUsage(windows, at: now)
    }
}
