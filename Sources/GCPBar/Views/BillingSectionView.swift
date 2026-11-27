import AppKit
import GCPBarCore
import SwiftUI

struct BillingSectionView: View {
    let state: SectionState<BillingSnapshot>
    @Binding var breakdownMode: BillingBreakdownMode
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Billing Account Spend")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if state.value != nil {
                    Picker("Breakdown", selection: $breakdownMode) {
                        ForEach(BillingBreakdownMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 155)
                }
            }

            switch state {
            case .idle:
                Text("Waiting for first refresh...")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .unconfigured:
                VStack(alignment: .leading, spacing: 6) {
                    Text("BigQuery Billing Export is not configured for this profile.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Configure BigQuery Table", action: onOpenSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

            case .loading(let previous):
                if let previous {
                    snapshotContent(previous, staleWarning: nil)
                        .opacity(0.75)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading billing data...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

            case .loaded(let snapshot):
                snapshotContent(snapshot, staleWarning: nil)

            case .stale(let snapshot, let errorMessage):
                snapshotContent(snapshot, staleWarning: errorMessage)

            case .failed(let errorMessage, let reauthCommand):
                errorBox(message: errorMessage, reauthCommand: reauthCommand)
            }
        }
    }

    @ViewBuilder
    private func snapshotContent(_ snapshot: BillingSnapshot, staleWarning: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Month total")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(MonitorStore.formatCurrency(snapshot.totalNetCost, currency: snapshot.currency))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }

            if let staleWarning {
                Label("Stale data: \(staleWarning)", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            if breakdownMode == .byProject {
                if snapshot.projects.isEmpty {
                    Text("No billed usage recorded for this month.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(snapshot.projects) { project in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(project.services) { service in
                                        HStack {
                                            Text(service.serviceName)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(MonitorStore.formatCurrency(service.netCost, currency: snapshot.currency))
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.top, 2)
                            } label: {
                                HStack {
                                    Text(project.projectName)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(MonitorStore.formatCurrency(project.netCost, currency: snapshot.currency))
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                }
            } else {
                if snapshot.services.isEmpty {
                    Text("No billed usage recorded for this month.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(displayedServices(from: snapshot.services)) { service in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(service.serviceName)
                                        .font(.caption)
                                        .lineLimit(1)
                                    if let usage = service.usage {
                                        Text(formatUsage(usage))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(MonitorStore.formatCurrency(service.netCost, currency: snapshot.currency))
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }

    private func errorBox(message: String, reauthCommand: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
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

    private func displayedServices(from services: [ServiceSpend]) -> [ServiceSpend] {
        guard services.count > 8 else {
            return services
        }
        let top = Array(services.prefix(8))
        let tailSum = services.dropFirst(8).reduce(0.0) { $0 + $1.netCost }
        return top + [ServiceSpend(id: "__other__", serviceName: "Other", netCost: tailSum, usage: nil)]
    }

    private func formatUsage(_ usage: UsageQuantity) -> String {
        let formatted = usage.amount >= 100
            ? String(format: "%.0f", usage.amount)
            : String(format: "%.2f", usage.amount)
        return "\(formatted) \(usage.unit)"
    }
}
