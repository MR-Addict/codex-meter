import Foundation
import Combine

/// Pure, AppKit-free coordinator managing multi-service discovery, active selection,
/// per-service state caching, refresh cadence, retry backoff, and provider configuration.
@MainActor public final class ServiceCoordinator: ObservableObject {
    @Published public private(set) var allServices: [DetectedService] = []
    @Published public private(set) var disabledServiceIDs: Set<ServiceID> = []
    @Published public private(set) var activeServiceID: ServiceID?
    @Published public private(set) var menuBarConfig: MenuBarDisplayConfig
    @Published public private(set) var resolvedMenuBarServiceIDs: [ServiceID] = []

    public let registry: ServiceRegistry
    public let configStore: any ProviderConfigStore

    private let schedulerTestHandler: RefreshScheduler.TestHandler?
    private let now: () -> Date
    private var states: [ServiceID: ServiceState] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var schedulers: [ServiceID: RefreshScheduler] = [:]
    private var refreshTasks: [ServiceID: Task<Void, Never>] = [:]
    private var consecutiveFailures: [ServiceID: Int] = [:]
    private var lastAttempts: [ServiceID: TimeInterval] = [:]
    private var refreshGenerations: [ServiceID: UUID] = [:]
    private var monitoredIDs = Set<ServiceID>()
    private var lastResume = -Double.infinity
    private var stopping = false
    private var popoverIsOpen = false

    private static let displayedServicesKey = "menuBarDisplayedServices"
    public static let disabledServicesDefaultsKey = "disabledServiceIDs"

    public init(
        registry: ServiceRegistry? = nil,
        configStore: any ProviderConfigStore = UserDefaultsConfigStore(),
        startAutomatically: Bool = true,
        now: @escaping () -> Date = Date.init,
        scheduler: RefreshScheduler.TestHandler? = nil
    ) {
        self.configStore = configStore
        self.registry = registry ?? .defaultRegistry(
            configStore: configStore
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

        allServices = self.registry.detectAll()
        resolvedMenuBarServiceIDs = (configStore.stringArray(forKey: Self.displayedServicesKey) ?? []).map { ServiceID($0) }
        updateMenuBar()
        activeServiceID = resolvedMenuBarServiceIDs.first ?? enabledServices.first?.id
        monitoredIDs = monitoredServiceIDs

        if startAutomatically {
            reconcileMonitoring()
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
        Set(enabledServices.map(\.id))
    }

    private func refreshInterval(for id: ServiceID) -> TimeInterval {
        if popoverIsOpen && id == activeServiceID { return RefreshPolicy.openInterval }
        if menuBarConfig.usesAutoSlot || resolvedMenuBarServiceIDs.contains(id) { return RefreshPolicy.idleInterval }
        return RefreshPolicy.backgroundInterval
    }

    public func isOverdue(_ id: ServiceID, at date: Date) -> Bool {
        guard let state = states[id], state.lastSuccess != nil else { return false }
        return RefreshPolicy.delay(interval: refreshInterval(for: id), lastSuccess: state.lastSuccess,
                                   retryAt: nil, resetAt: state.nextReset, now: date) == 0
    }

    public func isRecentlyActive(_ id: ServiceID) -> Bool {
        states[id]?.isRecentlyActive(at: now()) ?? false
    }

    private func updateMenuBar() {
        let ids = MenuBarSlotResolver.resolve(
            config: menuBarConfig,
            enabledServiceIDs: enabledServices.map(\.id),
            previous: resolvedMenuBarServiceIDs,
            activityByService: states.compactMapValues(\.lastActivityAt),
            now: now()
        )
        guard ids != resolvedMenuBarServiceIDs else { return }
        resolvedMenuBarServiceIDs = ids
        configStore.setStringArray(ids.map(\.rawValue), forKey: Self.displayedServicesKey)
    }

    // MARK: - Discovery & Switching

    public func rescanServices() {
        guard !stopping else { return }
        let previousActive = activeServiceID
        allServices = registry.detectAll()
        let available = enabledServices

        let nextActive: ServiceID?
        if let previousActive, available.contains(where: { $0.id == previousActive }) {
            nextActive = previousActive
        } else {
            nextActive = available.first?.id
        }

        if nextActive != previousActive {
            setActiveService(nextActive)
        } else {
            reconcileMonitoring()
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
            if menuBarConfig.primarySlot == .service(serviceID) { menuBarConfig.primarySlot = .auto }
            if menuBarConfig.secondarySlot == .service(serviceID) { menuBarConfig.secondarySlot = .auto }
            menuBarConfig.save(to: configStore)
        }
        configStore.setStringArray(
            disabledServiceIDs.map(\.rawValue).sorted(),
            forKey: Self.disabledServicesDefaultsKey
        )

        if !enabled, activeServiceID == serviceID {
            let nextActive = enabledServices.first?.id
            setActiveService(nextActive)
        } else if enabled, activeServiceID == nil,
                  enabledServices.contains(where: { $0.id == serviceID }) {
            setActiveService(serviceID)
        } else {
            reconcileMonitoring()
        }
    }

    public func selectService(_ serviceID: ServiceID) {
        guard !stopping else { return }
        guard serviceID != activeServiceID else { return }
        guard enabledServices.contains(where: { $0.id == serviceID }) else { return }
        setActiveService(serviceID)
    }

    private func setActiveService(_ newID: ServiceID?) {
        activeServiceID = newID
        reconcileMonitoring()
    }

    // MARK: - Menu Bar Configuration

    public func setMenuBarConfig(_ config: MenuBarDisplayConfig) {
        menuBarConfig = config
        config.save(to: configStore)
        reconcileMonitoring()
    }

    // MARK: - Monitoring Reconciliation

    private func reconcileMonitoring() {
        guard !stopping else { return }
        updateMenuBar()
        let target = monitoredServiceIDs
        let previous = monitoredIDs
        let removed = previous.subtracting(target)
        monitoredIDs = target

        for serviceID in removed {
            removeMonitoring(for: serviceID)
        }

        for serviceID in orderedServiceIDs(in: target) {
            reschedule(serviceID: serviceID)
        }
    }

    private func removeMonitoring(for serviceID: ServiceID) {
        refreshGenerations[serviceID] = UUID()
        schedulers[serviceID]?.cancel()
        schedulers[serviceID] = nil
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
                let completed = self.now()
                state.succeed(snapshot, now: completed)
                self.updateMenuBar()
                self.reschedule(serviceID: serviceID, at: completed)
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
        } else {
            nextActive = available.first?.id
        }
        activeServiceID = nextActive
        for serviceID in monitoredServiceIDs where states[serviceID]?.refreshing == true {
            resetServiceForRefresh(serviceID)
            refresh(serviceID: serviceID, force: true)
        }
        reconcileMonitoring()
    }

    public func popoverDidShow(slot: Int = 0) {
        popoverIsOpen = true
        if resolvedMenuBarServiceIDs.indices.contains(slot), resolvedMenuBarServiceIDs[slot] != activeServiceID {
            selectService(resolvedMenuBarServiceIDs[slot])
            return
        }
        if activeServiceID == nil {
            rescanServices()
            return
        }
        if let activeServiceID { reschedule(serviceID: activeServiceID) }
    }

    public func popoverDidClose() {
        popoverIsOpen = false
        guard !stopping, let serviceID = activeServiceID else { return }
        if !menuBarConfig.usesAutoSlot, !resolvedMenuBarServiceIDs.contains(serviceID),
           let pinned = resolvedMenuBarServiceIDs.first {
            activeServiceID = pinned
        }
        reschedule(serviceID: serviceID)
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
        guard let key = configSpec(for: serviceID)?.apiKeyConfig?.defaultsKey,
              let raw = configStore.string(forKey: key) else {
            return false
        }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func saveAPIKey(_ apiKey: String?, for serviceID: ServiceID) {
        guard let key = configSpec(for: serviceID)?.apiKeyConfig?.defaultsKey else { return }
        let normalized: String?
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            normalized = trimmed.isEmpty ? nil : trimmed
        } else {
            normalized = nil
        }
        configStore.setString(normalized, forKey: key)
        applyProviderConfigurationChange(for: serviceID)
    }

    public func stop() {
        stopping = true
        for scheduler in schedulers.values {
            scheduler.cancel()
        }
        schedulers.removeAll()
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

    private func resetServiceForRefresh(_ serviceID: ServiceID) {
        refreshGenerations[serviceID] = UUID()
        schedulers[serviceID]?.cancel()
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
            activeServiceID = serviceID
            resetServiceForRefresh(serviceID)
            refresh(serviceID: serviceID, force: true)
        } else if activeServiceID == serviceID {
            activeServiceID = enabledServices.first?.id
        }
        reconcileMonitoring()
    }

    private func reschedule(serviceID: ServiceID, at date: Date? = nil) {
        guard !stopping,
              monitoredServiceIDs.contains(serviceID),
              let state = states[serviceID],
              !state.refreshing else { return }
        let delay = RefreshPolicy.delay(
            interval: refreshInterval(for: serviceID),
            lastSuccess: state.lastSuccess,
            retryAt: state.retryAt,
            resetAt: state.nextReset,
            now: date ?? now()
        )
        if delay == 0 {
            refresh(serviceID: serviceID, force: true)
        } else {
            scheduleNext(for: serviceID, after: delay)
        }
    }

    private func scheduleNext(for serviceID: ServiceID, after delay: TimeInterval) {
        guard !stopping,
              monitoredServiceIDs.contains(serviceID),
              let state = states[serviceID],
              !state.refreshing else { return }
        scheduler(for: serviceID).schedule(after: delay) { [weak self] in
            guard let self, !self.stopping else { return }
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

    private func orderedServiceIDs(in set: Set<ServiceID>) -> [ServiceID] {
        let canonical = registry.providers.map(\.descriptor.id)
        var ordered = canonical.filter { set.contains($0) }
        let included = Set(ordered)
        ordered.append(contentsOf: set.subtracting(included).sorted { $0.rawValue < $1.rawValue })
        return ordered
    }
}
