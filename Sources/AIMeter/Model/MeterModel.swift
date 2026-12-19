import SwiftUI
import MeterCore
import Combine

/// Thin macOS presentation ViewModel composing `ServiceCoordinator` (domain orchestration)
/// with `PlatformActions` (AppKit / ServiceManagement side effects) and ephemeral UI state.
@MainActor final class MeterModel: ObservableObject {
    @Published var showingSettings = false {
        didSet {
            expandedServiceID = showingSettings ? editingAPIKeyServiceID : nil
            if !showingSettings {
                editingAPIKeyServiceID = nil
                apiKeyDraft = ""
            }
        }
    }
    @Published private(set) var expandedServiceID: ServiceID?
    @Published var editingAPIKeyServiceID: ServiceID?
    @Published var apiKeyDraft = ""
    @Published var toggledSectionIDs: Set<String> = []
    private var pinnedGroupID: String?
    @Published var loginEnabled: Bool
    @Published var preferenceError: String?
    @Published private(set) var copiedLoginCommand: String?
    private(set) var isPresentingPanel = false

    let coordinator: ServiceCoordinator
    private let platform: any PlatformActions
    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private var copiedResetTask: Task<Void, Never>?

    init(
        coordinator: ServiceCoordinator? = nil,
        registry: ServiceRegistry? = nil,
        configStore: any ProviderConfigStore = UserDefaultsConfigStore(),
        platform: (any PlatformActions)? = nil,
        startAutomatically: Bool = true,
        scheduler: RefreshScheduler.TestHandler? = nil
    ) {
        let resolvedPlatform = platform ?? MacPlatformActions()
        self.platform = resolvedPlatform
        self.loginEnabled = resolvedPlatform.loginItemStatus() == .enabled
        self.coordinator = coordinator ?? ServiceCoordinator(
            registry: registry,
            configStore: configStore,
            startAutomatically: startAutomatically,
            scheduler: scheduler
        )

        self.coordinator.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        self.coordinator.$activeServiceID
            .dropFirst()
            .sink { [weak self] _ in self?.copiedLoginCommand = nil }
            .store(in: &cancellables)

        if startAutomatically {
            observers = resolvedPlatform.observeSystemEvents(
                onWake: { [weak self] in
                    self?.coordinator.resumeEnvironment()
                    self?.syncLoginStatus()
                },
                onAppActive: { [weak self] in
                    self?.syncLoginStatus()
                },
                onTerminate: { [weak self] in
                    self?.stop()
                }
            )
        }
    }

    // MARK: - Forwarded Service State

    var allServices: [DetectedService] { coordinator.allServices }
    var detectedServices: [DetectedService] { coordinator.detectedServices }
    var enabledServices: [DetectedService] { coordinator.enabledServices }
    var activeServiceID: ServiceID? { coordinator.activeServiceID }
    var activeDescriptor: ServiceDescriptor? { coordinator.activeDescriptor }
    var activeState: ServiceState? { coordinator.activeState }
    var menuBarConfig: MenuBarDisplayConfig { coordinator.menuBarConfig }
    var resolvedMenuBarServiceIDs: [ServiceID] { coordinator.resolvedMenuBarServiceIDs }

    func setMenuBarConfig(_ config: MenuBarDisplayConfig) {
        coordinator.setMenuBarConfig(config)
    }

    func setMenuBarDisplayMode(_ mode: MenuBarDisplayMode) {
        guard mode != .dual || enabledServices.count >= 2 else { return }
        var config = coordinator.menuBarConfig
        config.mode = mode
        if mode == .dual,
           case .service(let primaryID) = config.primarySlot,
           case .service(let secondaryID) = config.secondarySlot,
           primaryID == secondaryID {
            config.secondarySlot = .auto
        }
        coordinator.setMenuBarConfig(config)
    }

    func setPrimaryMenuBarSlot(_ target: MenuBarSlotTarget) {
        var config = coordinator.menuBarConfig
        let previous = config.primarySlot
        config.primarySlot = target
        if config.mode == .dual,
           case .service(let newID) = target,
           case .service(let secondaryID) = config.secondarySlot,
           newID == secondaryID {
            if case .service(let oldID) = previous, oldID != newID {
                config.secondarySlot = previous
            } else {
                config.secondarySlot = .auto
            }
        }
        coordinator.setMenuBarConfig(config)
    }

    func setSecondaryMenuBarSlot(_ target: MenuBarSlotTarget) {
        var config = coordinator.menuBarConfig
        let previous = config.secondarySlot
        config.secondarySlot = target
        if config.mode == .dual,
           case .service(let newID) = target,
           case .service(let primaryID) = config.primarySlot,
           newID == primaryID {
            if case .service(let oldID) = previous, oldID != newID {
                config.primarySlot = previous
            } else {
                config.primarySlot = .auto
            }
        }
        coordinator.setMenuBarConfig(config)
    }

    func isServiceRecentlyActive(_ serviceID: ServiceID) -> Bool {
        coordinator.isRecentlyActive(serviceID)
    }

    func hasAPIKey(for serviceID: ServiceID) -> Bool {
        coordinator.hasAPIKey(for: serviceID)
    }

    func saveAPIKey(_ apiKey: String?, for serviceID: ServiceID) {
        preferenceError = nil
        coordinator.saveAPIKey(apiKey, for: serviceID)
    }

    func isServiceEnabled(_ serviceID: ServiceID) -> Bool {
        coordinator.isServiceEnabled(serviceID)
    }

    func state(for serviceID: ServiceID) -> ServiceState? {
        coordinator.state(for: serviceID)
    }

    func configSpec(for serviceID: ServiceID) -> ProviderConfigSpec? {
        coordinator.configSpec(for: serviceID)
    }

    func displaySource(for serviceID: ServiceID) -> String? {
        coordinator.displaySource(for: serviceID)
    }

    func hasCustomExecutable(for serviceID: ServiceID) -> Bool {
        coordinator.hasCustomExecutable(for: serviceID)
    }

    func hasCustomSupplementalFile(for serviceID: ServiceID) -> Bool {
        coordinator.hasCustomSupplementalFile(for: serviceID)
    }

    // MARK: - Service & Lifecycle Actions

    func rescanServices() { coordinator.rescanServices() }
    func selectService(_ serviceID: ServiceID) { coordinator.selectService(serviceID) }
    func setServiceEnabled(_ serviceID: ServiceID, enabled: Bool) {
        coordinator.setServiceEnabled(serviceID, enabled: enabled)
    }
    func refresh(force: Bool = false) { coordinator.refresh(force: force) }
    func resumeEnvironment() { coordinator.resumeEnvironment() }
    func popoverDidShow(slot: Int = 0) { coordinator.popoverDidShow(slot: slot) }
    func popoverDidClose() {
        showingSettings = false
        pinnedGroupID = nil
        toggledSectionIDs.removeAll()
        coordinator.popoverDidClose()
    }

    func toggleServiceSettings(_ id: ServiceID) {
        apiKeyDraft = ""
        editingAPIKeyServiceID = nil
        expandedServiceID = expandedServiceID == id ? nil : id
    }

    // MARK: - Collapsible Section UI State

    func primaryGroupID(for snapshot: UsageSnapshot, headline: HeadlineMetric?) -> String? {
        guard snapshot.serviceID == .antigravity else { return nil }
        if let pinnedGroupID, snapshot.sections.contains(where: { $0.id == pinnedGroupID }) { return pinnedGroupID }
        return headline?.sectionID
    }

    func isSectionExpanded(_ section: QuotaSection) -> Bool {
        if activeServiceID == .antigravity { return toggledSectionIDs.contains(section.id) }
        return section.isExpandedByDefault != toggledSectionIDs.contains(section.id)
    }

    func toggleSection(_ id: String) {
        if activeServiceID == .antigravity, let snapshot = activeState?.snapshot {
            pinnedGroupID = primaryGroupID(for: snapshot, headline: activeState?.effectiveHeadline)
        }
        if toggledSectionIDs.contains(id) {
            toggledSectionIDs.remove(id)
        } else {
            toggledSectionIDs.insert(id)
        }
    }

    // MARK: - Preferences & Platform Actions

    func chooseExecutable(for serviceID: ServiceID) {
        guard let provider = coordinator.registry.provider(for: serviceID),
              provider.configSpec.executablePathKey != nil else { return }
        let descriptor = provider.descriptor
        isPresentingPanel = true
        defer { isPresentingPanel = false }
        guard let url = platform.chooseFile(
            title: "Choose \(descriptor.requirementLabel) executable",
            initialDirectory: URL(fileURLWithPath: "/opt/homebrew/bin")
        ) else { return }

        guard platform.isExecutableFile(atPath: url.path) else {
            preferenceError = "Choose an executable file, such as /opt/homebrew/bin/\(descriptor.executableName)."
            return
        }
        preferenceError = nil
        coordinator.setCustomExecutablePath(url.path, for: serviceID)
    }

    func useAutomaticExecutable(for serviceID: ServiceID) {
        preferenceError = nil
        coordinator.setCustomExecutablePath(nil, for: serviceID)
    }

    func chooseSupplementalFile(for serviceID: ServiceID) {
        guard let spec = coordinator.configSpec(for: serviceID)?.supplementalFile else { return }
        let initialDir = spec.defaultRelativeDirectory.map {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0)
        }
        isPresentingPanel = true
        defer { isPresentingPanel = false }
        guard let url = platform.chooseFile(
            title: spec.panelTitle,
            initialDirectory: initialDir
        ) else { return }

        guard platform.isReadableFile(atPath: url.path) else {
            preferenceError = spec.unreadableErrorMessage
            return
        }
        preferenceError = nil
        coordinator.setSupplementalFilePath(url.path, for: serviceID)
    }

    func clearSupplementalFile(for serviceID: ServiceID) {
        preferenceError = nil
        coordinator.setSupplementalFilePath(nil, for: serviceID)
    }

    func copyLoginCommand(_ command: String) {
        platform.copyToClipboard(command)
        copiedLoginCommand = command
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.copiedLoginCommand = nil
        }
    }

    func setLogin(_ enabled: Bool) {
        do {
            let status = try platform.setLoginItemEnabled(enabled)
            loginEnabled = status == .enabled
            preferenceError = status == .requiresApproval
                ? "Allow AI Meter in System Settings → General → Login Items."
                : nil
        } catch {
            loginEnabled = platform.loginItemStatus() == .enabled
            preferenceError = "Could not update Launch at Login. Check permissions for ~/Library/LaunchAgents."
        }
    }

    func quit() {
        stop()
        platform.terminateApp()
    }

    func stop() {
        platform.removeSystemObservers(observers)
        observers.removeAll()
        copiedResetTask?.cancel()
        copiedResetTask = nil
        coordinator.stop()
    }

    private func syncLoginStatus() {
        loginEnabled = platform.loginItemStatus() == .enabled
    }
}
