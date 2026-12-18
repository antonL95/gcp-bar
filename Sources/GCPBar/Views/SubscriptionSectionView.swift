import GCPBarCore
import SwiftUI

struct SubscriptionSectionView: View {
    let title: String
    let state: SectionState<SubscriptionUsage>

    var body: some View {
        switch state {
        case .idle, .unconfigured:
            EmptyView()
        default:
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: "gauge.medium")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)

                switch state {
                case .idle, .unconfigured:
                    EmptyView()
                case .loading(let previous):
                    if let previous {
                        snapshotContent(previous, staleWarning: nil).opacity(0.65)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                case .loaded(let usage):
                    snapshotContent(usage, staleWarning: nil)
                case .stale(let usage, let warning):
                    snapshotContent(usage, staleWarning: warning)
                case .failed(let warning, _):
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modernCard()
        }
    }

    private func snapshotContent(_ usage: SubscriptionUsage, staleWarning: String?) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 10) {
                if let staleWarning {
                    Label("Stale data. \(staleWarning)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                ForEach(usage.windows.indices, id: \.self) { index in
                    windowRow(usage.windows[index], now: context.date)
                }
                if let credits = usage.credits {
                    HStack {
                        Text(credits.balance.map { "Credits \($0)" } ?? (credits.unlimited ? "Credits" : "Credits available"))
                        if credits.unlimited { Text("Unlimited").fontWeight(.semibold) }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func windowRow(_ window: UsageWindow, now: Date) -> some View {
        let color: Color = window.remaining == 0 ? .red : window.remaining <= 25 ? .orange : .green
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text("\(window.remaining)% left")
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
                    .fixedSize()
            }
            .font(.caption)
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.1))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geo.size.width * CGFloat(window.remaining) / 100)
                    }
            }
            .frame(height: 5)
            if let reset = window.reset {
                let subtitle = switch reset {
                case .text(let text): text
                case .date(let date): AntigravityResetFormatter.format(resetTime: date, now: now)
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
