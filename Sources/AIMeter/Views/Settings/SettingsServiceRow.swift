import SwiftUI
import MeterCore

struct SettingsServiceRow: View {
    @ObservedObject var model: MeterModel
    let service: DetectedService

    private var isAPIKeyEditorVisible: Bool {
        model.editingAPIKeyServiceID == service.id
    }

    var body: some View {
        let isDetected = service.isDetected
        let isEnabled = model.isServiceEnabled(service.id)
        let statusColor: Color = !isEnabled
            ? Color.secondary.opacity(0.35)
            : (isDetected ? MeterTheme.healthyGreen : Color.secondary.opacity(0.45))
        let planSuffix = model.state(for: service.id)?.snapshot?.planName.map { " · \($0)" } ?? ""
        let statusLabel: String = !isEnabled
            ? "Disabled"
            : (isDetected ? "Ready\(planSuffix)" : "Not found")
        let sourceText: String = !isEnabled
            ? (model.displaySource(for: service.id) ?? "Disabled in Settings")
            : (model.displaySource(for: service.id) ?? "Not found · \(service.descriptor.requirementLabel)")
        let configSpec = model.configSpec(for: service.id)
        let supplementalFile = configSpec?.supplementalFile
        let apiKeyConfig = configSpec?.apiKeyConfig
        let hasAPIKey = model.hasAPIKey(for: service.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ServiceBadgeView(serviceID: service.id, size: 22)
                    .opacity(isEnabled ? 1 : 0.45)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(service.descriptor.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isEnabled ? .primary : .secondary)
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 5, height: 5)
                            Text(statusLabel)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(isEnabled && isDetected ? .secondary : .tertiary)
                        }
                    }
                    Text(sourceText)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { model.isServiceEnabled(service.id) },
                    set: { model.setServiceEnabled(service.id, enabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(isEnabled ? "Disable \(service.descriptor.name)" : "Enable \(service.descriptor.name)")
                .accessibilityLabel("Enable \(service.descriptor.name)")
            }

            HStack(spacing: 6) {
                if configSpec?.executablePathKey != nil {
                    InlineActionButton(title: "Locate…") {
                        model.chooseExecutable(for: service.id)
                    }

                    if model.hasCustomExecutable(for: service.id) {
                        InlineActionButton(title: "Auto") {
                            model.useAutomaticExecutable(for: service.id)
                        }
                    }
                }

                if let supplementalFile {
                    if model.hasCustomSupplementalFile(for: service.id) {
                        InlineActionButton(title: supplementalFile.clearButtonTitle) {
                            model.clearSupplementalFile(for: service.id)
                        }
                    } else {
                        InlineActionButton(title: supplementalFile.buttonTitle) {
                            model.chooseSupplementalFile(for: service.id)
                        }
                    }
                }

                if apiKeyConfig != nil {
                    InlineActionButton(title: hasAPIKey ? "Update Key" : "Set API Key") {
                        model.apiKeyDraft = ""
                        model.editingAPIKeyServiceID = service.id
                    }

                    if hasAPIKey {
                        InlineActionButton(title: "Clear Key") {
                            model.saveAPIKey(nil, for: service.id)
                            model.apiKeyDraft = ""
                            if model.editingAPIKeyServiceID == service.id {
                                model.editingAPIKeyServiceID = nil
                            }
                        }
                    }
                }

                Spacer(minLength: 0)

                Link(destination: service.descriptor.docsURL) {
                    HStack(spacing: 2.5) {
                        Text("Guide")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .help("Open \(service.descriptor.name) installation guide")
            }
            .padding(.leading, 30)

            if let apiKeyConfig, isAPIKeyEditorVisible {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        SecureField(apiKeyConfig.placeholder, text: $model.apiKeyDraft)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 10.5))
                            .onSubmit { saveAPIKey() }

                        InlineActionButton(title: "Save") {
                            saveAPIKey()
                        }

                        InlineActionButton(title: "Cancel") {
                            model.apiKeyDraft = ""
                            if model.editingAPIKeyServiceID == service.id {
                                model.editingAPIKeyServiceID = nil
                            }
                        }
                    }

                    Text(apiKeyConfig.helpText)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, 30)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
    }

    private func saveAPIKey() {
        model.saveAPIKey(model.apiKeyDraft, for: service.id)
        model.apiKeyDraft = ""
        if model.editingAPIKeyServiceID == service.id {
            model.editingAPIKeyServiceID = nil
        }
    }
}
