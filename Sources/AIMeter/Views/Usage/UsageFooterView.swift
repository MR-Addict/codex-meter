import SwiftUI
import MeterCore

extension ServiceState {
    func updatedText(at now: Date) -> String? {
        guard let lastSuccess else { return nil }
        let seconds = Int(now.timeIntervalSince(lastSuccess))
        if seconds < 5 { return "Updated just now" }
        if seconds < 60 { return "Updated \(seconds)s ago" }
        if seconds < 3600 { return "Updated \(seconds / 60)m ago" }
        return "Updated " + lastSuccess.formatted(date: .abbreviated, time: .shortened)
    }
}

struct UsageFooterView: View {
    @ObservedObject var model: MeterModel
    let now: Date

    var body: some View {
        VStack(spacing: 6) {
            MeterTheme.hairlineDivider
            HStack(spacing: 8) {
                if let state = model.activeState {
                    refreshControl(state)
                } else {
                    Button { model.rescanServices() } label: {
                        Label("Rescan Mac", systemImage: "arrow.clockwise")
                    }
                }
                Spacer(minLength: 0)
                Button { model.showingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 14)
                }
                .help("AI Meter Settings")
                .accessibilityLabel("AI Meter Settings")
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(FooterButtonStyle())
        }
        .padding(.bottom, -5)
    }

    @ViewBuilder private func refreshControl(_ state: ServiceState) -> some View {
        if state.refreshing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).frame(width: 12)
                Text(state.snapshot == nil ? "Connecting…" : "Refreshing…")
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 26)
        } else {
            let action = "Refresh \(state.descriptor.name) usage"
            let updated = state.updatedText(at: now)
            Button { model.refresh(force: true) } label: {
                HStack(spacing: 6) {
                    if state.error != nil {
                        Label("\(state.failure?.category.headerSubtitle ?? "Update failed") · Retry",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: "arrow.clockwise")
                        Text(updated ?? "Refresh").monospacedDigit()
                    }
                }
            }
            .help([state.error, state.isStale ? updated : nil, action].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(action)
            .accessibilityValue(state.error ?? updated ?? "")
        }
    }
}

private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterButtonLabel(configuration: configuration)
    }
}

private struct FooterButtonLabel: View {
    private let configuration: ButtonStyleConfiguration
    private var hover = State(initialValue: false)

    init(configuration: ButtonStyleConfiguration) {
        self.configuration = configuration
    }

    var body: some View {
        let hovering = hover.wrappedValue
        configuration.label
            .foregroundStyle(hovering ? .primary : .secondary)
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(
                Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.07 : 0)
            ))
            .contentShape(Rectangle())
            .onHover { hover.wrappedValue = $0 }
    }
}
