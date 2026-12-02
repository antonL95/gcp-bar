import AppKit
import GCPBarCore
import SwiftUI

struct BillingSectionView: View {
    let state: SectionState<BillingSnapshot>
    @Binding var breakdownMode: BillingBreakdownMode
    let onOpenSettings: () -> Void
    @State private var expandedProjectIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Billing", systemImage: "creditcard.fill")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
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
                    .controlSize(.mini)
                    .frame(width: 148)
                }
            }

            switch state {
            case .idle:
                Text("Waiting for first refresh...")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .unconfigured:
                VStack(alignment: .leading, spacing: 8) {
                    Text("No BigQuery Billing Export table found automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Enable Export") {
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
                        .opacity(0.65)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading billing data...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .loaded(let snapshot):
                snapshotContent(snapshot, staleWarning: nil)

            case .stale(let snapshot, let errorMessage):
                snapshotContent(snapshot, staleWarning: errorMessage)

            case .failed(let errorMessage, let reauthCommand):
                errorBox(message: errorMessage, reauthCommand: reauthCommand)
            }
        }
        .modernCard()
    }

    @ViewBuilder
    private func snapshotContent(_ snapshot: BillingSnapshot, staleWarning: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MonitorStore.formatCurrency(snapshot.totalNetCost, currency: snapshot.currency))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("Billed (real money)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if snapshot.grossCost > 0.005 && snapshot.totalNetCost <= 0.005 {
                    Label("Covered", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Gross usage")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(MonitorStore.formatCurrency(snapshot.grossCost, currency: snapshot.currency))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }

                HStack {
                    Text("Credits applied")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(MonitorStore.formatCurrency(snapshot.creditsTotal, currency: snapshot.currency))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.creditsTotal < -0.005 ? Color.green : Color.secondary)
                }

                if !snapshot.creditItems.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(snapshot.creditItems) { credit in
                            HStack {
                                Text(credit.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(MonitorStore.formatCurrency(credit.amount, currency: snapshot.currency))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.leading, 8)
                        }
                    }
                }

                if let balance = snapshot.creditBalance {
                    Divider()
                        .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(balance.grant.mode == .monthly ? "Monthly credits left" : "Est. credits left")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Text("\(MonitorStore.formatCurrency(balance.remainingAmount, currency: balance.currency)) / \(MonitorStore.formatCurrency(balance.grant.amount, currency: balance.currency))")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(balance.remainingAmount > 0 ? Color.green : Color.orange)
                        }

                        GeometryReader { geo in
                            let ratio = min(1.0, max(0.0, balance.creditsUsed / max(balance.grant.amount, 0.01)))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.1))
                                Capsule()
                                    .fill(ratio < 0.85 ? Color.green : Color.orange)
                                    .frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 5)

                        switch balance.grant {
                        case .monthly:
                            Text("Used \(MonitorStore.formatCurrency(balance.creditsUsed, currency: balance.currency)) this month · resets monthly")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        case .oneTime(_, let startDate):
                            Text("Used \(MonitorStore.formatCurrency(balance.creditsUsed, currency: balance.currency)) since \(startDate)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let staleWarning {
                Label("Stale data: \(staleWarning)", systemImage: "exclamationmark.triangle.fill")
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
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(snapshot.projects) { project in
                            projectRow(project, currency: snapshot.currency)
                        }
                    }
                }
            } else {
                if snapshot.services.isEmpty {
                    Text("No billed usage recorded for this month.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(displayedServices(from: snapshot.services)) { service in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(service.serviceName)
                                        .font(.caption.weight(.medium))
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
                            .hoverRow()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func projectRow(_ project: ProjectSpend, currency: String) -> some View {
        let isExpanded = expandedProjectIDs.contains(project.id)
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedProjectIDs.remove(project.id)
                    } else {
                        expandedProjectIDs.insert(project.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(project.projectName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text(costLabel(gross: project.grossCost, net: project.netCost, currency: currency))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverRow()

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(project.services) { service in
                        HStack {
                            Text(service.serviceName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(costLabel(gross: service.grossCost, net: service.netCost, currency: currency))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 22)
                        .padding(.trailing, 8)
                        .padding(.vertical, 1)
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func errorBox(message: String, reauthCommand: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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
