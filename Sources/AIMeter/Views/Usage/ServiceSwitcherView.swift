import SwiftUI
import MeterCore

struct ServiceSwitcherView: View {
    @ObservedObject var model: MeterModel
    let now: Date

    var body: some View {
        let services = model.enabledServices
        HStack(spacing: 3) {
            ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                tab(service, index: index, compact: services.count >= 4)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
    }

    private func tab(_ service: DetectedService, index: Int, compact: Bool) -> some View {
        let selected = service.id == model.activeServiceID
        let recent = model.isServiceRecentlyActive(service.id)
        let state = model.state(for: service.id)
        let stale = state?.isStale == true || model.coordinator.isOverdue(service.id, at: now)
        let value = Text(state?.menuBarValue ?? "—")
            .font(.system(size: compact ? 11 : 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .opacity(stale ? 0.5 : 1)
        let label = [service.descriptor.name, state?.quotaDescription, state?.updatedText(at: now),
                     state?.error, recent ? "Recently active" : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { model.selectService(service.id) } label: {
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    ServiceMarkView(serviceID: service.id, size: 12)
                        .foregroundStyle(selected ? ServiceAppearance.resolve(service.id).accentColor : Color.secondary)
                    if compact {
                        value
                    } else {
                        Text(service.descriptor.shortName)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                if !compact { value }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, compact ? 7 : 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color(nsColor: .controlBackgroundColor) : .clear))
            .overlay(alignment: .topTrailing) {
                if recent {
                    Circle().fill(MeterTheme.healthyGreen).frame(width: 4, height: 4).padding(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        .help("\(label) (⌘\(index + 1))")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
