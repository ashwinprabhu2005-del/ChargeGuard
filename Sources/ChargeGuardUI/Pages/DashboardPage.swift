import SwiftUI
import ChargeGuardShared

/// Overview of the battery: gauge + status, power flow, key stats, history, cells and
/// helper state. Read-only apart from the Top Up / Discharge quick actions.
public struct DashboardPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            HelperRequiredBanner(model: model)
            if model.battery.hasBattery {
                DashboardHeroCard(model: model)
                DashboardPowerFlowCard(model: model)
                DashboardStatGrid(model: model)
                if DashboardHealthTrendCard.hasData(model.healthHistory) {
                    DashboardHealthTrendCard(model: model)
                }
                DashboardHistoryCard(model: model)
                CGAdaptiveGrid(minColumnWidth: 330, maxColumns: 2, spacing: 16, balanced: false) {
                    DashboardCellsCard(cellsmV: model.battery.cellVoltagesmV, packVoltage: model.battery.voltageV)
                    DashboardHelperCard(model: model)
                }
                .cgCardFillsHeight()
            } else {
                DashboardNoBatteryCard()
                DashboardHelperCard(model: model)
            }
        }
        .onAppear { model.loadHealthHistory() }
    }
}

/// Shown on Macs without a battery (or before the first reading arrives).
struct DashboardNoBatteryCard: View {
    var body: some View {
        CGCard(padding: 28) {
            VStack(spacing: 10) {
                Image(systemName: "battery.0percent")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No battery found").font(.title3.weight(.semibold))
                Text("ChargeGuard manages the internal battery of Mac laptops. If this Mac has one, its data will appear here in a moment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
