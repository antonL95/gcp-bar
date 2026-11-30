import AppKit
import GCPBarCore
import SwiftUI

struct ComputeSectionView: View {
    let state: SectionState<ComputeSnapshot>
    let liveRunningVMs: [RunningVM]?
    let selectedMonth: YearMonth

    private var activePillLabel: String {
        guard let liveRunningVMs else {
            return "unknown"
        }
        return liveRunningVMs.count == 1 ? "1 active" : "\(liveRunningVMs.count) active"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Compute Engine", systemImage: "cpu.fill")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                let count = liveRunningVMs?.count ?? 0
                HStack(spacing: 5) {
                    Circle()
                        .fill(count > 0 ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                    Text(activePillLabel)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(count > 0 ? Color.green : Color.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (count > 0 ? Color.green : Color.secondary).opacity(0.12),
                    in: Capsule()
                )
            }

            if let liveRunningVMs, !liveRunningVMs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(liveRunningVMs) { vm in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    Text(vm.machineType)
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                    Text(vm.zone)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let startedAt = vm.startedAt {
                                Text(startedAt, style: .relative)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }

            switch state {
            case .idle, .unconfigured:
                Text("Waiting for Compute data...")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .loading(let previous):
                if let previous {
                    metricsRows(previous, staleWarning: nil)
                        .opacity(0.65)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading Compute operations...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .loaded(let snapshot):
                metricsRows(snapshot, staleWarning: nil)

            case .stale(let snapshot, let errorMessage):
                metricsRows(snapshot, staleWarning: errorMessage)

            case .failed(let errorMessage, let reauthCommand):
                VStack(alignment: .leading, spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if let reauthCommand {
                        Button("Copy `\(reauthCommand)`") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(reauthCommand, forType: .string)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .modernCard()
    }

    @ViewBuilder
    private func metricsRows(_ snapshot: ComputeSnapshot, staleWarning: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let staleWarning {
                Label("Stale data: \(staleWarning)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            metricRow(
                label: "Completed (\(selectedMonth.displayName))",
                value: "\(snapshot.completedVMCount) (\(String(format: "%.1f", snapshot.completedMinutes)) min)"
            )
            metricRow(
                label: "Total VM time",
                value: String(format: "%.1f min (%.2f hrs)", snapshot.totalMinutes, snapshot.totalMinutes / 60.0)
            )
            metricRow(
                label: String(format: "Est. Compute ($%.3f/hr)", snapshot.hourlyRateUSD),
                value: MonitorStore.formatCurrency(snapshot.estimatedCostUSD, currency: "USD")
            )
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func metricRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
    }
}
