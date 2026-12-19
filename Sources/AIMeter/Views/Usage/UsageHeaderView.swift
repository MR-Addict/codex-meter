import SwiftUI
import MeterCore

struct UsageHeaderView: View {
    @ObservedObject var model: MeterModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.activeDescriptor?.name ?? AppMetadata.displayName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            if let plan = model.activeState?.snapshot?.planName {
                PlanPill(plan: plan, accent: ServiceAppearance.resolve(model.activeServiceID).accentColor)
            }
            Spacer(minLength: 4)
        }
    }
}
