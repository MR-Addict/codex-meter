import SwiftUI
import MeterCore

struct SettingsView: View {
    @ObservedObject var model: MeterModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HeaderIconButton(symbol: "chevron.left", help: "Back to usage") {
                    model.showingSettings = false
                }
                Text("Settings")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("v\(AppMetadata.version)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            // Menu Bar
            VStack(alignment: .leading, spacing: 5) {
                MeterTheme.sectionHeaderLabel("Menu Bar")
                VStack(spacing: 0) {
                    HStack {
                        Text("Layout")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.menuBarConfig.mode },
                            set: { model.setMenuBarDisplayMode($0) }
                        )) {
                            Text("Single").tag(MenuBarDisplayMode.single)
                            Text("Dual").tag(MenuBarDisplayMode.dual)
                                .disabled(model.enabledServices.count < 2)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .frame(width: 120)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)

                    MeterTheme.hairlineDivider.padding(.horizontal, 11)

                    menuBarSlotRow(
                        label: model.menuBarConfig.mode == .dual ? "Left" : "Display",
                        selection: Binding(
                            get: { model.menuBarConfig.primarySlot },
                            set: { model.setPrimaryMenuBarSlot($0) }
                        )
                    )

                    if model.menuBarConfig.mode == .dual {
                        MeterTheme.hairlineDivider.padding(.horizontal, 11)
                        menuBarSlotRow(
                            label: "Right",
                            selection: Binding(
                                get: { model.menuBarConfig.secondarySlot },
                                set: { model.setSecondaryMenuBarSlot($0) }
                            )
                        )
                    }
                }
                .background(MeterTheme.cardBackground)
                if model.menuBarConfig.usesAutoSlot {
                    Text("Auto follows recent usage.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            // Services
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    MeterTheme.sectionHeaderLabel("Services")
                    Spacer()
                    Button {
                        model.rescanServices()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Rescan")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Rescan installed AI CLIs")
                }

                VStack(spacing: 0) {
                    ForEach(Array(model.allServices.enumerated()), id: \.element.id) { index, service in
                        SettingsServiceRow(model: model, service: service)
                        if index < model.allServices.count - 1 {
                            MeterTheme.hairlineDivider.padding(.horizontal, 11)
                        }
                    }
                }
                .background(MeterTheme.cardBackground)
            }

            HStack {
                Text("Launch at Login").font(.system(size: 11.5, weight: .medium))
                Spacer()
                Toggle("Launch at Login", isOn: Binding(get: { model.loginEnabled }, set: model.setLogin))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .padding(.leading, 11).padding(.trailing, 34)
            .padding(.vertical, 8.5)
            .background(MeterTheme.cardBackground)

            if let error = model.preferenceError {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                model.quit()
            } label: {
                HStack {
                    Text("Quit \(AppMetadata.displayName)")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text("⌘Q")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(MeterTheme.cardBackground)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
        }
    }

    private func menuBarSlotRow(label: String, selection: Binding<MenuBarSlotTarget>) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
            Picker("", selection: selection) {
                Text("Auto").tag(MenuBarSlotTarget.auto)
                Divider()
                ForEach(model.enabledServices) { service in
                    Text(service.descriptor.name).tag(MenuBarSlotTarget.service(service.id))
                }
                if case .service(let id) = selection.wrappedValue,
                   !model.enabledServices.contains(where: { $0.id == id }) {
                    Text("\(model.state(for: id)?.descriptor.name ?? id.rawValue) (unavailable)")
                        .tag(selection.wrappedValue).disabled(true)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 160, alignment: .trailing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
    }
}
