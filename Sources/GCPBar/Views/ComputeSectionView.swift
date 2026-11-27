import AppKit
import GCPBarCore
import SwiftUI

struct ComputeSectionView: View {
    let state: SectionState<ComputeSnapshot>
    let liveRunningVMs: [RunningVM]
    let selectedMonth: YearMonth

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Compute Engine")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                let count = liveRunningVMs.count
                Text(count == 1 ? "1 active VM" : "\(count) active VMs")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(count > 0 ? Color.green : Color.secondary)
            }

            if !liveRunningVMs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(liveRunningVMs) { vm in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(vm.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text("\(vm.machineType) · \(vm.zone)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let startedAt = vm.startedAt {
                                Text(startedAt, style: .relative)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            switch state {
            case .idle, .unconfigured:
                Text("Waiting for Compute data...")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .loading(let previous):
                if let previous {
                    metricsRows(previous, staleWarning: nil)
                        .opacity(0.75)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading Compute operations...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

            case .loaded(let snapshot):
                metricsRows(snapshot, staleWarning: nil)

            case .stale(let snapshot, let errorMessage):
                metricsRows(snapshot, staleWarning: errorMessage)

            case .failed(let errorMessage, let reauthCommand):
                VStack(alignment: .leading, spacing: 6) {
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
    }

    @ViewBuilder
    private func metricsRows(_ snapshot: ComputeSnapshot, staleWarning: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let staleWarning {
                Label("Stale data: \(staleWarning)", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            metricRow(
                label: "Completed VMs (\(selectedMonth.displayName))",
                value: "\(snapshot.completedVMCount) (\(String(format: "%.1f", snapshot.completedMinutes)) min)"
            )
            metricRow(
                label: "Total VM time",
                value: String(format: "%.1f min (%.2f hrs)", snapshot.totalMinutes, snapshot.totalMinutes / 60.0)
            )
            metricRow(
                label: String(format: "Est. Compute cost ($%.3f/hr)", snapshot.hourlyRateUSD),
                value: MonitorStore.formatCurrency(snapshot.estimatedCostUSD, currency: "USD")
            )
        }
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
