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
                    Text("No BigQuery Billing Export table found automatically for this account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Enable in GCP Console") {
                            if let url = URL(string: "https://console.cloud.google.com/billing/export") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Set Manually", action: onOpenSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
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
                Text("Billed (real money)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(MonitorStore.formatCurrency(snapshot.totalNetCost, currency: snapshot.currency))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Gross usage")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(MonitorStore.formatCurrency(snapshot.grossCost, currency: snapshot.currency))
                        .font(.caption)
                        .monospacedDigit()
                }
                HStack {
                    Text("Credits applied")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(MonitorStore.formatCurrency(snapshot.creditsTotal, currency: snapshot.currency))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.creditsTotal < 0 ? Color.green : Color.secondary)
                }

                if !snapshot.creditItems.isEmpty {
                    ForEach(snapshot.creditItems) { credit in
                        HStack {
                            Text(credit.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.leading, 8)
                            Spacer()
                            Text(MonitorStore.formatCurrency(credit.amount, currency: snapshot.currency))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let balance = snapshot.creditBalance {
                    Divider()
                        .padding(.vertical, 2)
                    HStack {
                        Text(balance.isMonthly ? "Monthly credits left" : "Est. credits left")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("\(MonitorStore.formatCurrency(balance.remainingAmount, currency: snapshot.currency)) / \(MonitorStore.formatCurrency(balance.grantAmount, currency: snapshot.currency))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(balance.remainingAmount > 0 ? Color.green : Color.orange)
                    }
                    ProgressView(
                        value: min(balance.creditsUsed, balance.grantAmount),
                        total: max(balance.grantAmount, 0.01)
                    )
                    .controlSize(.small)
                    if balance.isMonthly {
                        Text("Used \(MonitorStore.formatCurrency(balance.creditsUsed, currency: snapshot.currency)) this month (resets monthly)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if let startDate = balance.startDate {
                        Text("Used \(MonitorStore.formatCurrency(balance.creditsUsed, currency: snapshot.currency)) since \(startDate)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))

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
                                            Text(costLabel(gross: service.grossCost, net: service.netCost, currency: snapshot.currency))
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
                                    Text(costLabel(gross: project.grossCost, net: project.netCost, currency: snapshot.currency))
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
                                Text(costLabel(gross: service.grossCost, net: service.netCost, currency: snapshot.currency))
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
        let tailNet = services.dropFirst(8).reduce(0.0) { $0 + $1.netCost }
        let tailGross = services.dropFirst(8).reduce(0.0) { $0 + $1.grossCost }
        return top + [ServiceSpend(id: "__other__", serviceName: "Other", grossCost: tailGross, netCost: tailNet, usage: nil)]
    }

    private func costLabel(gross: Double, net: Double, currency: String) -> String {
        if abs(gross - net) > 0.005 && gross > 0 {
            return "\(MonitorStore.formatCurrency(net, currency: currency)) (\(MonitorStore.formatCurrency(gross, currency: currency)) gross)"
        }
        return MonitorStore.formatCurrency(net, currency: currency)
    }

    private func formatUsage(_ usage: UsageQuantity) -> String {
        let formatted = usage.amount >= 100
            ? String(format: "%.0f", usage.amount)
            : String(format: "%.2f", usage.amount)
        return "\(formatted) \(usage.unit)"
    }
}
