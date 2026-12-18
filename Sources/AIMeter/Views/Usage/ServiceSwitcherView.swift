import SwiftUI
import MeterCore

struct ServiceSwitcherView: View {
    @ObservedObject var model: MeterModel

    var body: some View {
        let services = model.enabledServices
        let isCompact = services.count == 4
        Group {
            if services.count <= 4 {
                HStack(spacing: 3) {
                    ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                        switcherButton(
                            service: service,
                            index: index,
                            fillWidth: true,
                            isCompact: isCompact
                        )
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                            switcherButton(
                                service: service,
                                index: index,
                                fillWidth: false,
                                isCompact: true
                            )
                        }
                    }
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    @ViewBuilder
    private func switcherButton(
        service: DetectedService,
        index: Int,
        fillWidth: Bool,
        isCompact: Bool
    ) -> some View {
        let isActive = service.id == model.activeServiceID
        let isRecentlyActive = model.isServiceRecentlyActive(service.id)
        let accent = ServiceAppearance.resolve(service.id).accentColor
        let button = Button {
            model.selectService(service.id)
        } label: {
            HStack(spacing: isCompact ? 3 : 5.5) {
                ServiceMarkView(serviceID: service.id, size: isCompact ? 11 : 12)
                    .foregroundStyle(isActive ? accent : .secondary)
                Text(service.descriptor.shortName)
                    .font(.system(size: isCompact ? 10.5 : 11, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(isCompact ? 0.75 : 1)
            }
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .padding(.horizontal, isCompact ? 4 : 9)
            .padding(.vertical, isCompact ? 4.5 : 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                    .shadow(color: isActive ? .black.opacity(0.10) : .clear, radius: 1.5, y: 0.5)
            )
            .overlay(alignment: .topTrailing) {
                if isRecentlyActive {
                    Circle()
                        .fill(MeterTheme.healthyGreen)
                        .frame(width: 4, height: 4)
                        .padding(3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Switch to \(service.descriptor.name) (⌘\(index + 1))")
        .accessibilityLabel("Switch to \(service.descriptor.name)\(isRecentlyActive ? ", recently active" : "")")

        if index < 9 {
            button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        } else {
            button
        }
    }
}
