import SwiftUI
import MeterCore

struct SettingsServiceRow: View {
    @ObservedObject var model: MeterModel
    let service: DetectedService
    private var expanded: Bool { model.expandedServiceID == service.id }
    private func toggle() { model.toggleServiceSettings(service.id) }

    private var enabled: Bool { model.isServiceEnabled(service.id) }
    private var state: ServiceState? { model.state(for: service.id) }
    private var editingKey: Bool { model.editingAPIKeyServiceID == service.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        ServiceBadgeView(serviceID: service.id, size: 21)
                        Text(service.descriptor.name)
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer(minLength: 4)
                        status
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .opacity(enabled || !service.isDetected ? 1 : 0.48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if service.isDetected {
                    Toggle("Enable \(service.descriptor.name)", isOn: Binding(
                        get: { enabled },
                        set: { model.setServiceEnabled(service.id, enabled: $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(expanded ? "Collapse" : "Expand") \(service.descriptor.name) settings")
            }
            if expanded {
                details.padding(.leading, 29)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var status: some View {
        if !service.isDetected {
            Text("Set up").foregroundStyle(Color.accentColor)
        } else if enabled {
            if state?.failure?.category == .auth {
                Text(state?.failure?.recovery == .configureAPIKey ? "Update key" : "Sign in")
                    .foregroundStyle(.orange)
            } else if let error = state?.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(error)
            } else if let plan = state?.snapshot?.planName {
                Text(plan)
            }
        }
    }

    private var details: some View {
        let id = service.id
        let spec = model.configSpec(for: id)
        let source = model.displaySource(for: id) ?? service.descriptor.requirementLabel
        let hasKey = model.hasAPIKey(for: id)
        return VStack(alignment: .leading, spacing: 7) {
            Text(source)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(source)
            if enabled, service.isDetected, let error = state?.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if case .copyLoginCommand(let command) = state?.failure?.recovery {
                    InlineActionButton(title: model.copiedLoginCommand == command ? "Copied" : "Copy login command") {
                        model.copyLoginCommand(command)
                    }
                }
            }
            HStack(spacing: 6) {
                if spec?.executablePathKey != nil {
                    InlineActionButton(title: "Locate…") { model.chooseExecutable(for: id) }
                    if model.hasCustomExecutable(for: id) {
                        InlineActionButton(title: "Reset") { model.useAutomaticExecutable(for: id) }
                    }
                }
                if let file = spec?.supplementalFile {
                    if model.hasCustomSupplementalFile(for: id) {
                        InlineActionButton(title: file.clearButtonTitle) { model.clearSupplementalFile(for: id) }
                    } else {
                        InlineActionButton(title: file.buttonTitle) { model.chooseSupplementalFile(for: id) }
                    }
                }
                if spec?.apiKeyConfig != nil && !editingKey {
                    InlineActionButton(title: hasKey ? "Update Key" : "Set API Key") {
                        model.apiKeyDraft = ""
                        model.editingAPIKeyServiceID = id
                    }
                    if hasKey {
                        InlineActionButton(title: "Clear Key") { model.saveAPIKey(nil, for: id) }
                    }
                }
                Spacer(minLength: 0)
                Link("Guide ↗", destination: service.descriptor.docsURL)
                    .font(.system(size: 10, weight: .medium))
            }
            if let key = spec?.apiKeyConfig, editingKey {
                HStack(spacing: 5) {
                    SecureField(key.placeholder, text: $model.apiKeyDraft)
                        .controlSize(.small)
                        .onSubmit(saveKey)
                    InlineActionButton(title: "Save", action: saveKey)
                        .disabled(model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    InlineActionButton(title: "Cancel", action: endEditing)
                }
                Text(key.helpText).font(.system(size: 9.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveKey() {
        guard !model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.saveAPIKey(model.apiKeyDraft, for: service.id)
        endEditing()
    }

    private func endEditing() {
        model.apiKeyDraft = ""
        model.editingAPIKeyServiceID = nil
    }
}
