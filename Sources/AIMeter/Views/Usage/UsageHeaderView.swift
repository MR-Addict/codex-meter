import SwiftUI
import MeterCore

struct UsageHeaderView: View {
    @ObservedObject var model: MeterModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.activeDescriptor?.name ?? AppMetadata.displayName)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            if let plan = model.activeState?.snapshot?.planName {
                PlanPill(plan: plan, accent: ServiceAppearance.resolve(model.activeServiceID).accentColor)
            }
            Spacer(minLength: 4)
            if model.activeState?.refreshing == true {
                ProgressView().controlSize(.small).frame(width: 24, height: 24)
                    .accessibilityLabel("Refreshing usage")
            } else if model.activeDescriptor != nil {
                HeaderIconButton(symbol: "arrow.clockwise", help: "Refresh usage") {
                    model.refresh(force: true)
                }
            } else {
                HeaderIconButton(symbol: "arrow.clockwise", help: "Rescan installed services") {
                    model.rescanServices()
                }
            }
            HeaderIconButton(symbol: "gearshape", help: "Settings") {
                model.showingSettings = true
            }
        }
    }
}
