import Foundation
import Combine

/// Pure, AppKit-free coordinator managing multi-service discovery, active selection,
/// per-service state caching, refresh cadence, retry backoff, and provider configuration.
@MainActor public final class ServiceCoordinator: ObservableObject {
    @Published public private(set) var allServices: [DetectedService] = []
    @Published public private(set) var disabledServiceIDs: Set<ServiceID> = []
    @Published public private(set) var activeServiceID: ServiceID?
    @Published public private(set) var menuBarConfig: MenuBarDisplayConfig

    public let registry: ServiceRegistry
    public let configStore: any ProviderConfigStore
    public let secretStore: any SecretStore

    private let schedulerTestHandler: RefreshScheduler.TestHandler?
    private let now: () -> Date
    private var states: [ServiceID: ServiceState] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var schedulers: [ServiceID: RefreshScheduler] = [:]
    private var refreshTasks: [ServiceID: Task<Void, Never>] = [:]
    private var consecutiveFailures: [ServiceID: Int] = [:]
    private var lastAttempts: [ServiceID: TimeInterval] = [:]
    private var refreshGenerations: [ServiceID: UUID] = [:]
    private var scheduledServiceIDs = Set<ServiceID>()
    private var monitoredIDs = Set<ServiceID>()
    private var lastResume = -Double.infinity
    private var stopping = false
    private var popoverIsOpen = false

    public static let activeServiceDefaultsKey = "activeServiceID"
    public static let disabledServicesDefaultsKey = "disabledServiceIDs"

    public init(
        registry: ServiceRegistry? = nil,
        configStore: any ProviderConfigStore = UserDefaultsConfigStore(),
        secretStore: any SecretStore = KeychainSecretStore(),
        startAutomatically: Bool = true,
        now: @escaping () -> Date = Date.init,
        scheduler: RefreshScheduler.TestHandler? = nil
    ) {
        self.configStore = configStore
        self.secretStore = secretStore
        self.registry = registry ?? .defaultRegistry(
            configStore: configStore,
            secretStore: secretStore
        )
        self.schedulerTestHandler = scheduler
        self.now = now
        self.menuBarConfig = MenuBarDisplayConfig.load(from: configStore)

        let savedDisabled = configStore.stringArray(forKey: Self.disabledServicesDefaultsKey) ?? []
        self.disabledServiceIDs = Set(savedDisabled.map { ServiceID($0) })

        for provider in self.registry.providers {
            let serviceState = ServiceState(descriptor: provider.descriptor)
            states[provider.descriptor.id] = serviceState
            serviceState.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }

        performInitialDiscovery()
        monitoredIDs = monitoredServiceIDs

        if startAutomatically {
            reconcileMonitoring(forceRefreshNew: false)
        }
    }

    // MARK: - Derived State

    public var detectedServices: [DetectedService] {
        allServices.filter(\.isDetected)
    }

    public var enabledServices: [DetectedService] {
        allServices.filter { $0.isDetected && !disabledServiceIDs.contains($0.id) }
    }

    public func isServiceEnabled(_ serviceID: ServiceID) -> Bool {
        !disabledServiceIDs.contains(serviceID)
    }

    public var activeDescriptor: ServiceDescriptor? {
        guard let activeServiceID else { return nil }
        return registry.provider(for: activeServiceID)?.descriptor
    }

    public var activeState: ServiceState? {
        guard let activeServiceID else { return nil }
        return states[activeServiceID]
    }

    public func state(for serviceID: ServiceID) -> ServiceState? {
        states[serviceID]
    }

    public func configSpec(for serviceID: ServiceID) -> ProviderConfigSpec? {
        registry.provider(for: serviceID)?.configSpec
    }

    public func detectionStatus(for serviceID: ServiceID) -> DetectionStatus {
        allServices.first { $0.id == serviceID }?.status ?? .notFound
    }

    public func displaySource(for serviceID: ServiceID) -> String? {
        guard let source = detectionStatus(for: serviceID).source else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if source.hasPrefix(home) {
            return "~" + source.dropFirst(home.count)
        }
        return source
    }

    public func hasCustomExecutable(for serviceID: ServiceID) -> Bool {
        guard let key = configSpec(for: serviceID)?.executablePathKey else { return false }
        let path = configStore.string(forKey: key) ?? ""
        return !path.isEmpty
    }

    public func hasCustomSupplementalFile(for serviceID: ServiceID) -> Bool {
        guard let key = configSpec(for: serviceID)?.supplementalFile?.defaultsKey else { return false }
        let path = configStore.string(forKey: key) ?? ""
        return !path.isEmpty
    }

    public var monitoredServiceIDs: Set<ServiceID> {
        let enabledSet = Set(enabledServices.map(\.id))
        if menuBarConfig.usesAutoSlot {
            return enabledSet
        }
        var ids = Set(menuBarConfig.fixedServiceIDs)
        if let activeServiceID {
            ids.insert(activeServiceID)
        }
        return ids.intersection(enabledSet)
    }

    public func resolvedMenuBarServiceIDs(now: Date? = nil) -> [ServiceID] {
        let activityByService = states.compactMapValues(\.lastActivityAt)
        return MenuBarSlotResolver.resolve(
            config: menuBarConfig,
            enabledServiceIDs: enabledServices.map(\.id),
            activeServiceID: activeServiceID,
            activityByService: activityByService,
            now: now ?? self.now()
        )
    }

    // MARK: - Discovery & Switching

    private func performInitialDiscovery() {
        allServices = registry.detectAll()
        let available = enabledServices
        if available.isEmpty {
            activeServiceID = nil
            return
        }
        if let savedRaw = configStore.string(forKey: Self.activeServiceDefaultsKey),
           available.contains(where: { $0.id.rawValue == savedRaw }) {
            activeServiceID = ServiceID(savedRaw)
        } else {
            activeServiceID = available.first?.id
        }
    }

    public func rescanServices() {
        guard !stopping else { return }
        let previousActive = activeServiceID
        allServices = registry.detectAll()
        let available = enabledServices

        let nextActive: ServiceID?
        if let previousActive, available.contains(where: { $0.id == previousActive }) {
            nextActive = previousActive
        } else if let savedRaw = configStore.string(forKey: Self.activeServiceDefaultsKey),
                  available.contains(where: { $0.id.rawValue == savedRaw }) {
            nextActive = ServiceID(savedRaw)
        } else {
            nextActive = available.first?.id
        }

        if nextActive != previousActive {
            setActiveService(nextActive, persist: false)
        } else {
            reconcileMonitoring(forceRefreshNew: false)
            if nextActive != nil {
                refresh(force: true)
            }
        }
    }

    public func setServiceEnabled(_ serviceID: ServiceID, enabled: Bool) {
        guard !stopping else { return }
        let currentlyEnabled = !disabledServiceIDs.contains(serviceID)
        guard currentlyEnabled != enabled else { return }

        if enabled {
            disabledServiceIDs.remove(serviceID)
        } else {
            disabledServiceIDs.insert(serviceID)
        }
        configStore.setStringArray(
            disabledServiceIDs.map(\.rawValue).sorted(),
            forKey: Self.disabledServicesDefaultsKey
        )

        if !enabled, activeServiceID == serviceID {
            let nextActive = enabledServices.first?.id
            setActiveService(nextActive, persist: false)
        } else if enabled, activeServiceID == nil,
                  enabledServices.contains(where: { $0.id == serviceID }) {
            setActiveService(serviceID, persist: true)
        } else {
            reconcileMonitoring(forceRefreshNew: false)
        }
    }

    public func selectService(_ serviceID: ServiceID) {
        guard !stopping else { return }
        guard serviceID != activeServiceID else { return }
        guard enabledServices.contains(where: { $0.id == serviceID }) else { return }
        setActiveService(serviceID, persist: true)
    }

    private func setActiveService(_ newID: ServiceID?, persist: Bool) {
        let oldID = activeServiceID
        activeServiceID = newID
        if persist, let newID {
            configStore.setString(newID.rawValue, forKey: Self.activeServiceDefaultsKey)
        }

        reconcileMonitoring(forceRefreshNew: false)

        if let oldID, oldID != newID, monitoredServiceIDs.contains(oldID) {
            reschedule(serviceID: oldID, force: true)
        }

        if let newID {
            ensureActiveService(newID)
        }
    }

    private func ensureActiveService(_ serviceID: ServiceID) {
        consecutiveFailures[serviceID] = 0
        guard let state = states[serviceID], !state.refreshing else { return }

        if state.snapshot != nil,
           state.error == nil,
           let lastSuccess = state.lastSuccess,
           now().timeIntervalSince(lastSuccess) < 2 {
            reschedule(serviceID: serviceID, force: true)
        } else {
            refresh(serviceID: serviceID, force: true)
        }
    }

    // MARK: - Menu Bar Configuration

    public func setMenuBarConfig(_ config: MenuBarDisplayConfig) {
        menuBarConfig = config
        config.save(to: configStore)
        reconcileMonitoring(forceRefreshNew: true)
    }

    // MARK: - Monitoring Reconciliation

    public func reconcileMonitoring(forceRefreshNew: Bool = false) {
        guard !stopping else { return }
        let target = monitoredServiceIDs
        let previous = monitoredIDs
        let removed = previous.subtracting(target)
        let added = target.subtracting(previous)
        monitoredIDs = target

        for serviceID in removed {
            removeMonitoring(for: serviceID)
        }

        for serviceID in orderedServiceIDs(in: target) {
            guard let state = states[serviceID] else { continue }
            if forceRefreshNew && added.contains(serviceID) {
                if state.refreshing {
                    resetServiceForRefresh(serviceID)
                }
                refresh(serviceID: serviceID, force: true)
            } else if state.snapshot == nil {
                if !state.refreshing {
                    refresh(serviceID: serviceID, force: true)
                }
            } else if !state.refreshing && !scheduledServiceIDs.contains(serviceID) {
                reschedule(serviceID: serviceID, force: false)
            }
        }
    }

    private func removeMonitoring(for serviceID: ServiceID) {
        refreshGenerations[serviceID] = UUID()
        schedulers[serviceID]?.cancel()
        schedulers[serviceID] = nil
        scheduledServiceIDs.remove(serviceID)
        refreshTasks[serviceID]?.cancel()
        refreshTasks[serviceID] = nil
        states[serviceID]?.cancelRefresh()
        registry.provider(for: serviceID)?.shutdown()
        consecutiveFailures[serviceID] = 0
        lastAttempts[serviceID] = -Double.infinity
    }

    // MARK: - Refreshing & Lifecycle

    public func refresh(force: Bool = false) {
        guard let serviceID = activeServiceID else { return }
        refresh(serviceID: serviceID, force: force)
    }

    public func refresh(serviceID: ServiceID, force: Bool = false) {
        guard !stopping else { return }
        guard monitoredServiceIDs.contains(serviceID),
              let provider = registry.provider(for: serviceID),
              let state = states[serviceID] else {
            return
        }
        // Ignore accidental duplicate triggers (wake + popover opening together).
        if !force, ProcessInfo.processInfo.systemUptime - (lastAttempts[serviceID] ?? -Double.infinity) < 2 {
            return
        }
        guard state.begin() else { return }

        lastAttempts[serviceID] = ProcessInfo.processInfo.systemUptime
        schedulers[serviceID]?.cancel()
        scheduledServiceIDs.remove(serviceID)

        let generation = UUID()
        refreshGenerations[serviceID] = generation
        let task = Task { [weak self] in
            do {
                let snapshot = try await provider.fetchUsage()
                guard let self,
                      !self.stopping,
                      self.refreshGenerations[serviceID] == generation,
                      self.monitoredServiceIDs.contains(serviceID) else { return }
                self.consecutiveFailures[serviceID] = 0
                state.succeed(snapshot, now: self.now())
                let delay = self.isOpenInterval(for: serviceID)
                    ? RefreshPolicy.openInterval
                    : RefreshPolicy.idleInterval
                self.scheduleNext(for: serviceID, after: delay)
                if self.refreshGenerations[serviceID] == generation {
                    self.refreshTasks[serviceID] = nil
                }
            } catch {
                guard let self,
                      !self.stopping,
                      self.refreshGenerations[serviceID] == generation,
                      self.monitoredServiceIDs.contains(serviceID) else { return }
                let failures = (self.consecutiveFailures[serviceID] ?? 0) + 1
                self.consecutiveFailures[serviceID] = failures
                let delay = RefreshPolicy.retryDelay(error: error, failures: failures)
                state.fail(error, retryAt: self.now().addingTimeInterval(delay))
                self.scheduleNext(for: serviceID, after: delay)
                if self.refreshGenerations[serviceID] == generation {
                    self.refreshTasks[serviceID] = nil
                }
            }
        }
        refreshTasks[serviceID] = task
    }

    public func refreshAllMonitored(force: Bool = false) {
        guard !stopping else { return }
        for serviceID in orderedServiceIDs(in: monitoredServiceIDs) {
            refresh(serviceID: serviceID, force: force)
        }
    }

    public func resumeEnvironment() {
        guard !stopping else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime - lastResume >= 2 else { return }
        lastResume = uptime

        allServices = registry.detectAll()
        let previousActive = activeServiceID
        let available = enabledServices
        let nextActive: ServiceID?
        if let previousActive, available.contains(where: { $0.id == previousActive }) {
            nextActive = previousActive
        } else if let savedRaw = configStore.string(forKey: Self.activeServiceDefaultsKey),
                  available.contains(where: { $0.id.rawValue == savedRaw }) {
            nextActive = ServiceID(savedRaw)
        } else {
            nextActive = available.first?.id
        }
        activeServiceID = nextActive

        let target = monitoredServiceIDs
        let removed = monitoredIDs.subtracting(target)
        monitoredIDs = target
        for serviceID in removed {
            removeMonitoring(for: serviceID)
        }

        for serviceID in orderedServiceIDs(in: target) {
            resetServiceForRefresh(serviceID)
            refresh(serviceID: serviceID, force: true)
        }
    }

    public func popoverDidShow() {
        popoverIsOpen = true
        if activeServiceID == nil {
            rescanServices()
            return
        }
        guard !stopping else { return }
        refresh()
        if let serviceID = activeServiceID,
           let state = states[serviceID],
           !state.refreshing {
            reschedule(serviceID: serviceID, force: true)
        }
    }

    public func popoverDidClose() {
        popoverIsOpen = false
        guard !stopping,
              let serviceID = activeServiceID,
              let state = states[serviceID],
              !state.refreshing else { return }
        reschedule(serviceID: serviceID, force: true)
    }

    // MARK: - Provider Configuration Mutations

    public func setCustomExecutablePath(_ path: String?, for serviceID: ServiceID) {
        guard let key = configSpec(for: serviceID)?.executablePathKey else { return }
        configStore.setString(path, forKey: key)
        applyProviderConfigurationChange(for: serviceID)
    }

    public func setSupplementalFilePath(_ path: String?, for serviceID: ServiceID) {
        guard let key = configSpec(for: serviceID)?.supplementalFile?.defaultsKey else { return }
        configStore.setString(path, forKey: key)
        applyProviderConfigurationChange(for: serviceID)
    }

    public func hasAPIKey(for serviceID: ServiceID) -> Bool {
        guard let key = configSpec(for: serviceID)?.apiKeyConfig?.secretKey,
              let raw = secretStore.string(forKey: key) else {
            return false
        }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func saveAPIKey(_ apiKey: String?, for serviceID: ServiceID) throws {
        guard let key = configSpec(for: serviceID)?.apiKeyConfig?.secretKey else { return }
        let normalized: String?
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            normalized = trimmed.isEmpty ? nil : trimmed
        } else {
            normalized = nil
        }
        try secretStore.setString(normalized, forKey: key)
        applyProviderConfigurationChange(for: serviceID)
    }

    public func stop() {
        stopping = true
        for scheduler in schedulers.values {
            scheduler.cancel()
        }
        schedulers.removeAll()
        scheduledServiceIDs.removeAll()
        refreshGenerations.removeAll()
        for task in refreshTasks.values {
            task.cancel()
        }
        refreshTasks.removeAll()
        states.values.forEach {
            $0.clearRetry()
            $0.cancelRefresh()
        }
        registry.shutdownAll()
    }

    // MARK: - Internal Helpers

    private func replaceActiveProvider() {
        guard let serviceID = activeServiceID else { return }
        resetServiceForRefresh(serviceID)
        refresh(serviceID: serviceID, force: true)
    }

    private func resetServiceForRefresh(_ serviceID: ServiceID) {
        refreshGenerations[serviceID] = UUID()
        schedulers[serviceID]?.cancel()
        scheduledServiceIDs.remove(serviceID)
        refreshTasks[serviceID]?.cancel()
        refreshTasks[serviceID] = nil
        registry.provider(for: serviceID)?.resetClient()
        states[serviceID]?.cancelRefresh()
        consecutiveFailures[serviceID] = 0
        lastAttempts[serviceID] = -Double.infinity
    }

    private func applyProviderConfigurationChange(for serviceID: ServiceID) {
        allServices = registry.detectAll()
        if detectedServices.contains(where: { $0.id == serviceID }) {
            if disabledServiceIDs.contains(serviceID) {
                disabledServiceIDs.remove(serviceID)
                configStore.setStringArray(
                    disabledServiceIDs.map(\.rawValue).sorted(),
                    forKey: Self.disabledServicesDefaultsKey
                )
            }
            if activeServiceID == serviceID {
                replaceActiveProvider()
                reconcileMonitoring(forceRefreshNew: false)
            } else {
                setActiveService(serviceID, persist: true)
            }
        } else if activeServiceID == serviceID {
            let next = enabledServices.first?.id
            setActiveService(next, persist: false)
        } else {
            reconcileMonitoring(forceRefreshNew: false)
        }
    }

    private func reschedule(serviceID: ServiceID, force: Bool) {
        guard !stopping,
              monitoredServiceIDs.contains(serviceID),
              let state = states[serviceID],
              !state.refreshing else { return }
        if !force && scheduledServiceIDs.contains(serviceID) { return }
        let delay = RefreshPolicy.delay(
            open: isOpenInterval(for: serviceID),
            lastSuccess: state.lastSuccess,
            retryAt: state.retryAt,
            now: now()
        )
        scheduleNext(for: serviceID, after: delay)
    }

    private func scheduleNext(for serviceID: ServiceID, after delay: TimeInterval) {
        guard !stopping,
              monitoredServiceIDs.contains(serviceID),
              let state = states[serviceID],
              !state.refreshing else { return }
        scheduledServiceIDs.insert(serviceID)
        scheduler(for: serviceID).schedule(after: delay) { [weak self] in
            guard let self, !self.stopping else { return }
            self.scheduledServiceIDs.remove(serviceID)
            self.refresh(serviceID: serviceID, force: true)
        }
    }

    private func scheduler(for serviceID: ServiceID) -> RefreshScheduler {
        if let existing = schedulers[serviceID] {
            return existing
        }
        let scheduler = RefreshScheduler(testHandler: schedulerTestHandler)
        schedulers[serviceID] = scheduler
        return scheduler
    }

    private func isOpenInterval(for serviceID: ServiceID) -> Bool {
        popoverIsOpen && serviceID == activeServiceID
    }

    private func orderedServiceIDs(in set: Set<ServiceID>) -> [ServiceID] {
        let canonical = registry.providers.map(\.descriptor.id)
        var ordered = canonical.filter { set.contains($0) }
        let included = Set(ordered)
        ordered.append(contentsOf: set.subtracting(included).sorted { $0.rawValue < $1.rawValue })
        return ordered
    }
}
