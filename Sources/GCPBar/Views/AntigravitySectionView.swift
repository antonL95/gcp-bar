import GCPBarCore
import SwiftUI

struct AntigravitySectionView: View {
    let state: SectionState<AntigravityUsageSnapshot>

    var body: some View {
        switch state {
        case .idle, .unconfigured:
            EmptyView()

        default:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Antigravity Quota", systemImage: "sparkles")
                        .font(.system(.caption, design: .rounded, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                switch state {
                case .idle, .unconfigured:
                    EmptyView()

                case .loading(let previous):
                    if let previous {
                        snapshotContent(previous, staleWarning: nil)
                            .opacity(0.65)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading Antigravity quota...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                case .loaded(let snapshot):
                    snapshotContent(snapshot, staleWarning: nil)

                case .stale(let snapshot, let errorMessage):
                    snapshotContent(snapshot, staleWarning: errorMessage)

                case .failed(let errorMessage, _):
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }
            }
            .modernCard()
        }
    }

    @ViewBuilder
    private func snapshotContent(_ snapshot: AntigravityUsageSnapshot, staleWarning: String?) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 8) {
                if let staleWarning {
                    Label("Stale data: \(staleWarning)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }

                if snapshot.groups.isEmpty {
                    Text("No quota groups reported.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.groups) { group in
                        groupCard(group, now: context.date)
                    }
                }
            }
        }
    }

    private func groupCard(_ group: AntigravityQuotaGroup, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.name)
                .font(.caption.weight(.semibold))

            ForEach(orderedBuckets(group.buckets)) { bucket in
                bucketRow(bucket, now: now)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func bucketRow(_ bucket: AntigravityQuotaBucket, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(bucketLabel(bucket))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if bucket.isDisabled {
                    Text("Disabled")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(bucket.remainingPercent)% left")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(remainingColor(percent: bucket.remainingPercent))
                }
            }

            if !bucket.isDisabled {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(remainingColor(percent: bucket.remainingPercent))
                            .frame(width: geo.size.width * bucket.clampedRemainingFraction)
                    }
                }
                .frame(height: 5)
            }

            if bucket.isDisabled {
                Text("Weekly limit reached")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let resetTime = bucket.resetTime {
                Text(AntigravityResetFormatter.format(resetTime: resetTime, now: now))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func orderedBuckets(_ buckets: [AntigravityQuotaBucket]) -> [AntigravityQuotaBucket] {
        buckets.sorted { lhs, rhs in
            windowSortRank(lhs.window) < windowSortRank(rhs.window)
        }
    }

    private func windowSortRank(_ window: AntigravityQuotaWindow) -> Int {
        switch window {
        case .fiveHour:
            return 0
        case .weekly:
            return 1
        case .other:
            return 2
        }
    }

    private func bucketLabel(_ bucket: AntigravityQuotaBucket) -> String {
        switch bucket.window {
        case .fiveHour:
            return "5-hour limit"
        case .weekly:
            return "Weekly limit"
        case .other:
            return bucket.name
        }
    }

    private func remainingColor(percent: Int) -> Color {
        if percent <= 0 {
            return .red
        }
        if percent <= 25 {
            return .orange
        }
        return .green
    }
}
