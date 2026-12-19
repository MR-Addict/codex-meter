import Foundation
import Testing
import MeterCore
@testable import AIMeter

@MainActor private final class ControlledTransport: RPCTransport {
    var onData: ((Data) -> Void)?
    var onExit: (() -> Void)?
    var methods: [String] = []
    var pending: [String: Int] = [:]
    var stopped = false

    func start() throws {}
    func stop() { stopped = true }
    func write(_ data: Data) throws {
        let message = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let method = message["method"] as! String
        methods.append(method)
        if let id = message["id"] as? Int { pending[method] = id }
    }
    func reply(_ method: String, _ result: [String: Any]) throws {
        let pendingID = pending.removeValue(forKey: method)
        let id = try #require(pendingID)
        var data = try JSONSerialization.data(withJSONObject: ["id": id, "result": result])
        data.append(10)
        onData?(data)
    }
    func complete(usedPercent: Double = 25) async throws {
        try await waitUntil { self.pending["initialize"] != nil }
        try reply("initialize", [:])
        try await waitUntil { self.pending["account/read"] != nil }
        try reply("account/read", ["account": ["type": "chatgpt"]])
        try await waitUntil { self.pending["account/rateLimits/read"] != nil }
        try reply("account/rateLimits/read", ["rateLimits": ["primary": ["usedPercent": usedPercent]]])
    }
}

@MainActor private final class ControlledProvider: UsageProvider {
    let descriptor: ServiceDescriptor
    let configSpec: ProviderConfigSpec
    var detected: Bool
    var fetchCount = 0
    var shutdownCount = 0
    var pendingContinuations: [CheckedContinuation<UsageSnapshot, Error>] = []
    var immediateResult: Result<UsageSnapshot, Error>?

    init(
        descriptor: ServiceDescriptor,
        detected: Bool = true,
        supplementalFile: SupplementalFileConfig? = nil,
        apiKeyConfig: APIKeyConfig? = nil,
        executablePathKey: String? = nil
    ) {
        self.descriptor = descriptor
        let resolvedExecutableKey: String?
        if apiKeyConfig != nil {
            resolvedExecutableKey = executablePathKey
        } else {
            resolvedExecutableKey = executablePathKey ?? "\(descriptor.id.rawValue)Path"
        }
        self.configSpec = ProviderConfigSpec(
            executablePathKey: resolvedExecutableKey,
            supplementalFile: supplementalFile,
            apiKeyConfig: apiKeyConfig
        )
        self.detected = detected
    }

    func detect() -> DetectionStatus {
        detected ? .detected(source: "/mock/\(descriptor.executableName)") : .notFound
    }

    func fetchUsage() async throws -> UsageSnapshot {
        fetchCount += 1
        if let immediateResult {
            return try immediateResult.get()
        }
        return try await withCheckedThrowingContinuation { cont in
            pendingContinuations.append(cont)
        }
    }

    func resolveNext(remaining: Int) {
        resolveNext(with: UsageSnapshot(
            serviceID: descriptor.id,
            headline: HeadlineMetric(title: "Remaining", remainingPercent: remaining),
            sections: []
        ))
    }

    func resolveNext(with snapshot: UsageSnapshot) {
        guard !pendingContinuations.isEmpty else { return }
        let cont = pendingContinuations.removeFirst()
        cont.resume(returning: snapshot)
    }

    func shutdown() {
        shutdownCount += 1
        let pending = pendingContinuations
        pendingContinuations.removeAll()
        pending.forEach { $0.resume(throwing: CancellationError()) }
    }

    func resetClient() {
        shutdown()
    }
}

@MainActor private final class MockPlatformActions: PlatformActions {
    var chosenFileURL: URL?
    var executablePaths: Set<String> = []
    var readablePaths: Set<String> = []
    var copiedTexts: [String] = []
    var loginStatus: LoginItemStatus = .disabled
    var lastFilePanelTitle: String?
    var terminated = false

    func chooseFile(title: String, initialDirectory: URL?) -> URL? {
        lastFilePanelTitle = title
        return chosenFileURL
    }

    func isExecutableFile(atPath path: String) -> Bool {
        executablePaths.contains(path)
    }

    func isReadableFile(atPath path: String) -> Bool {
        readablePaths.contains(path)
    }

    func copyToClipboard(_ text: String) {
        copiedTexts.append(text)
    }

    func loginItemStatus() -> LoginItemStatus {
        loginStatus
    }

    func setLoginItemEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        loginStatus = enabled ? .enabled : .disabled
        return loginStatus
    }

    func observeSystemEvents(
        onWake: @escaping @MainActor () -> Void,
        onAppActive: @escaping @MainActor () -> Void,
        onTerminate: @escaping @MainActor () -> Void
    ) -> [NSObjectProtocol] {
        []
    }

    func removeSystemObservers(_ observers: [NSObjectProtocol]) {}

    func terminateApp() {
        terminated = true
    }
}

struct MeterModelTests {
    @Test @MainActor func manualGroupExpansionKeepsLayoutUntilPopoverCloses() throws {
        let model = MeterModel(registry: ServiceRegistry(providers: [ControlledProvider(descriptor: .antigravity)]),
                               configStore: InMemoryConfigStore(), platform: MockPlatformActions(), startAutomatically: false)
        defer { model.stop() }
        let state = try #require(model.activeState)
        func group(_ id: String, remaining: Int) -> QuotaSection {
            QuotaSection(id: id, items: [QuotaItem(id: id, title: "5-hour", remainingPercent: remaining)],
                         isCollapsible: id != "gemini", isExpandedByDefault: id == "gemini")
        }
        let base = HeadlineMetric(title: "Gemini", remainingPercent: 90, sectionID: "gemini", itemID: "gemini")
        let gemini = group("gemini", remaining: 90)
        let other = group("other", remaining: 70)
        state.succeed(UsageSnapshot(serviceID: .antigravity, headline: base, sections: [gemini, other]))
        model.toggleSection(other.id)
        let updated = UsageSnapshot(serviceID: .antigravity, headline: base, sections: [gemini, group("other", remaining: 60)])
        state.succeed(updated)
        #expect(state.effectiveHeadline?.sectionID == "other")
        #expect(model.primaryGroupID(for: updated, headline: state.effectiveHeadline) == "gemini")
        #expect(model.isSectionExpanded(other))
        model.popoverDidClose()
        #expect(model.primaryGroupID(for: updated, headline: state.effectiveHeadline) == "other")
        #expect(!model.isSectionExpanded(gemini))
    }

    @Test @MainActor func overlapCloseAndObsoleteTimer() async throws {
        let pipe = ControlledTransport()
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let provider = CodexProvider(
            locateExecutable: { "/opt/homebrew/bin/codex" },
            makeClient: { CodexRPCClient { pipe } }
        )
        let model = MeterModel(
            registry: ServiceRegistry(providers: [provider]),
            configStore: InMemoryConfigStore(),
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { model.stop() }

        #expect(model.activeServiceID == .codex)
        model.refresh()
        model.popoverDidShow()
        model.popoverDidClose()
        #expect(scheduled.isEmpty) // no competing timer while loading

        try await pipe.complete()
        try await waitUntil { model.activeState?.refreshing == false }
        #expect(scheduled.last?.0 == 60)
        let oldFire = try #require(scheduled.last?.1)

        model.popoverDidShow() // reuse the recent snapshot and switch to the visible cadence
        #expect((scheduled.last?.0 ?? 100) <= 30)
        let count = pipe.methods.count
        oldFire()
        await Task.yield()
        #expect(pipe.methods.count == count)

        model.stop()
        scheduled.last?.1()
        #expect(model.activeState?.refreshing == false)
    }

    @Test @MainActor func wakeReplacesPendingClientAndCoalescesNotifications() async throws {
        var pipes: [ControlledTransport] = []
        let provider = CodexProvider(
            locateExecutable: { "/opt/homebrew/bin/codex" },
            makeClient: {
                CodexRPCClient {
                    let pipe = ControlledTransport()
                    pipes.append(pipe)
                    return pipe
                }
            }
        )
        let model = MeterModel(
            registry: ServiceRegistry(providers: [provider]),
            configStore: InMemoryConfigStore(),
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { model.stop() }

        model.refresh()
        try await waitUntil { !pipes.isEmpty }
        model.resumeEnvironment()
        model.resumeEnvironment()
        try await waitUntil { pipes.count >= 2 }
        #expect(pipes[0].stopped)
        try await pipes[1].complete()
        try await waitUntil { model.activeState?.refreshing == false }
        #expect(pipes.count == 2)
        #expect(model.activeState?.snapshot?.remainingPercent == 75)
        #expect(model.activeState?.error == nil)
    }

    @Test @MainActor func failedRetryIsNotLostOnClose() async throws {
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let provider = CodexProvider(
            locateExecutable: { "/opt/homebrew/bin/codex" },
            makeClient: {
                CodexRPCClient {
                    throw ProviderError.authRequired(serviceName: "Codex", command: "codex login")
                }
            }
        )
        let model = MeterModel(
            registry: ServiceRegistry(providers: [provider]),
            configStore: InMemoryConfigStore(),
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { model.stop() }

        model.refresh()
        try await waitUntil { model.activeState?.refreshing == false }
        #expect(scheduled.last?.0 == 120)
        let retryAt = model.activeState?.retryAt
        #expect(retryAt != nil)
        model.popoverDidClose()
        model.popoverDidShow()
        #expect(model.activeState?.retryAt == retryAt)
        #expect((scheduled.last?.0 ?? 0) > 119)

        model.stop()
        scheduled.last?.1()
        #expect(model.activeState?.refreshing == false)
        #expect(model.activeState?.retryAt == nil)
    }

    @Test @MainActor func threeServicesCoexistAndSwitchToCopilot() async throws {
        let codex = ControlledProvider(descriptor: .codex, detected: true)
        let agy = ControlledProvider(descriptor: .antigravity, detected: true)
        let copilot = ControlledProvider(descriptor: .copilot, detected: true)
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let store = InMemoryConfigStore()
        let model = MeterModel(
            registry: ServiceRegistry(providers: [codex, agy, copilot]),
            configStore: store,
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { model.stop() }

        #expect(model.detectedServices.map(\.id) == [.codex, .antigravity, .copilot])
        #expect(model.activeServiceID == .codex)

        model.selectService(.copilot)
        #expect(model.activeServiceID == .copilot)
        #expect(model.resolvedMenuBarServiceIDs == [.codex])
        try await waitUntil { copilot.fetchCount == 1 }
        copilot.resolveNext(remaining: 82)
        try await waitUntil { model.state(for: .copilot)?.refreshing == false }
        #expect(model.activeState?.title == "Copilot 82%")
        #expect(scheduled.last?.0 == 60)
    }

    @Test @MainActor func platformActionsHandleExecutableValidationClipboardAndSectionDefaults() {
        let codex = ControlledProvider(descriptor: .codex, detected: true)
        let store = InMemoryConfigStore()
        let platform = MockPlatformActions()
        let model = MeterModel(
            registry: ServiceRegistry(providers: [codex]),
            configStore: store,
            platform: platform,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { model.stop() }

        // Choosing a non-executable sets preferenceError and does not persist.
        platform.chosenFileURL = URL(fileURLWithPath: "/tmp/not-exec")
        model.chooseExecutable(for: .codex)
        #expect(model.preferenceError != nil)
        #expect(!model.hasCustomExecutable(for: .codex))

        // Choosing a valid executable clears error and persists into shared config store.
        platform.executablePaths.insert("/usr/local/bin/codex")
        platform.chosenFileURL = URL(fileURLWithPath: "/usr/local/bin/codex")
        model.chooseExecutable(for: .codex)
        #expect(model.preferenceError == nil)
        #expect(model.hasCustomExecutable(for: .codex))
        #expect(store.string(forKey: "codexPath") == "/usr/local/bin/codex")

        // Clipboard helper copies via PlatformActions.
        model.copyLoginCommand("codex login")
        #expect(platform.copiedTexts == ["codex login"])
        #expect(model.copiedLoginCommand == "codex login")

        // Section expansion respects `isExpandedByDefault`.
        let collapsedSection = QuotaSection(id: "sec-collapsed", items: [], isCollapsible: true, isExpandedByDefault: false)
        let expandedSection = QuotaSection(id: "sec-expanded", items: [], isCollapsible: true, isExpandedByDefault: true)
        #expect(!model.isSectionExpanded(collapsedSection))
        #expect(model.isSectionExpanded(expandedSection))
        model.toggleSection("sec-collapsed")
        model.toggleSection("sec-expanded")
        #expect(model.isSectionExpanded(collapsedSection))
        #expect(!model.isSectionExpanded(expandedSection))

        // Login item & quit delegate cleanly.
        model.setLogin(true)
        #expect(model.loginEnabled)
        model.quit()
        #expect(platform.terminated)
    }

    @Test @MainActor func settingsExpandOneServiceAndDiscardUnsavedKeyOnExit() {
        let model = MeterModel(
            registry: ServiceRegistry(providers: [ControlledProvider(descriptor: .codex)]),
            configStore: InMemoryConfigStore(), platform: MockPlatformActions(), startAutomatically: false
        )
        defer { model.stop() }
        model.setMenuBarDisplayMode(.dual)
        #expect(model.menuBarConfig.mode == .single)
        model.editingAPIKeyServiceID = .deepseek
        model.showingSettings = true
        #expect(model.expandedServiceID == .deepseek)
        model.apiKeyDraft = "unsaved"
        model.toggleServiceSettings(.codex)
        #expect(model.expandedServiceID == .codex)
        #expect(model.apiKeyDraft.isEmpty)
        #expect(model.editingAPIKeyServiceID == nil)
        model.toggleServiceSettings(.codex)
        #expect(model.expandedServiceID == nil)
        model.apiKeyDraft = "unsaved"
        model.showingSettings = false
        #expect(model.apiKeyDraft.isEmpty)
    }

    @Test @MainActor func menuBarConfigurationModesAndSlotSwapping() {
        let codex = ControlledProvider(descriptor: .codex, detected: true)
        let agy = ControlledProvider(descriptor: .antigravity, detected: true)
        let copilot = ControlledProvider(descriptor: .copilot, detected: true)
        let store = InMemoryConfigStore()
        let model = MeterModel(
            registry: ServiceRegistry(providers: [codex, agy, copilot]),
            configStore: store,
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { model.stop() }

        #expect(model.menuBarConfig == MenuBarDisplayConfig())

        model.setMenuBarDisplayMode(.dual)
        #expect(model.menuBarConfig.mode == .dual)
        #expect(store.string(forKey: MenuBarDisplayConfig.modeKey) == "dual")

        model.setPrimaryMenuBarSlot(.service(.codex))
        model.setSecondaryMenuBarSlot(.service(.antigravity))
        #expect(model.menuBarConfig.primarySlot == .service(.codex))
        #expect(model.menuBarConfig.secondarySlot == .service(.antigravity))

        // Picking the secondary's service in the primary slot swaps fixed slots.
        model.setPrimaryMenuBarSlot(.service(.antigravity))
        #expect(model.menuBarConfig.primarySlot == .service(.antigravity))
        #expect(model.menuBarConfig.secondarySlot == .service(.codex))

        // Picking the primary's service in the secondary slot swaps them back.
        model.setSecondaryMenuBarSlot(.service(.antigravity))
        #expect(model.menuBarConfig.primarySlot == .service(.codex))
        #expect(model.menuBarConfig.secondarySlot == .service(.antigravity))

        model.setMenuBarDisplayMode(.single)
        #expect(model.menuBarConfig.mode == .single)
        #expect(store.string(forKey: MenuBarDisplayConfig.modeKey) == "single")

        // Duplicate persisted slots are normalized when switching back to dual.
        model.setMenuBarConfig(MenuBarDisplayConfig(
            mode: .single,
            primarySlot: .service(.copilot),
            secondarySlot: .service(.copilot)
        ))
        model.setMenuBarDisplayMode(.dual)
        #expect(model.menuBarConfig.primarySlot == .service(.copilot))
        #expect(model.menuBarConfig.secondarySlot == .auto)
    }

    @Test @MainActor func apiKeySaveAndClear() {
        let store = InMemoryConfigStore()
        let keyConfig = APIKeyConfig(
            defaultsKey: "deepseekAPIKey",
            envVarName: "DEEPSEEK_API_KEY",
            placeholder: "sk-...",
            helpText: "Saved in local app settings"
        )
        let provider = ControlledProvider(
            descriptor: .deepseek,
            detected: true,
            apiKeyConfig: keyConfig
        )
        let model = MeterModel(
            registry: ServiceRegistry(providers: [provider]),
            configStore: store,
            platform: MockPlatformActions(),
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { model.stop() }

        #expect(!model.hasAPIKey(for: .deepseek))
        #expect(model.editingAPIKeyServiceID == nil)

        model.saveAPIKey("  sk-test-key \n", for: .deepseek)
        #expect(model.preferenceError == nil)
        #expect(store.string(forKey: "deepseekAPIKey") == "sk-test-key")
        #expect(model.hasAPIKey(for: .deepseek))

        model.saveAPIKey("   ", for: .deepseek)
        #expect(model.preferenceError == nil)
        #expect(!model.hasAPIKey(for: .deepseek))
        #expect(store.string(forKey: "deepseekAPIKey") == nil)
    }

    @Test @MainActor func resolvedMenuBarServiceIDsReflectActivityAndDualConfig() async throws {
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        var currentNow = origin
        let codex = ControlledProvider(descriptor: .codex, detected: true)
        let agy = ControlledProvider(descriptor: .antigravity, detected: true)
        let copilot = ControlledProvider(descriptor: .copilot, detected: true)
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy, copilot]),
            configStore: InMemoryConfigStore(),
            startAutomatically: true,
            now: { currentNow },
            scheduler: { _, _ in }
        )
        let model = MeterModel(
            coordinator: coordinator,
            platform: MockPlatformActions(),
            startAutomatically: false
        )
        defer { model.stop() }

        try await waitUntil {
            codex.fetchCount == 1 && agy.fetchCount == 1 && copilot.fetchCount == 1
        }
        codex.resolveNext(with: quotaSnapshot(.codex, remaining: 90, at: origin))
        agy.resolveNext(with: quotaSnapshot(.antigravity, remaining: 80, at: origin))
        copilot.resolveNext(with: quotaSnapshot(.copilot, remaining: 70, at: origin))
        try await waitUntil {
            model.state(for: .codex)?.refreshing == false
                && model.state(for: .antigravity)?.refreshing == false
                && model.state(for: .copilot)?.refreshing == false
        }

        #expect(model.activeServiceID == .codex)
        #expect(model.resolvedMenuBarServiceIDs == [.codex])

        model.setPrimaryMenuBarSlot(.service(.copilot))
        #expect(model.resolvedMenuBarServiceIDs == [.copilot])

        model.setMenuBarConfig(MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .auto,
            secondarySlot: .auto
        ))
        #expect(model.resolvedMenuBarServiceIDs == [.copilot, .codex])

        currentNow = origin.addingTimeInterval(60)
        coordinator.refreshAllMonitored(force: true)
        try await waitUntil {
            codex.fetchCount == 2 && agy.fetchCount == 2 && copilot.fetchCount == 2
        }
        codex.resolveNext(with: quotaSnapshot(.codex, remaining: 90, at: currentNow))
        agy.resolveNext(with: quotaSnapshot(.antigravity, remaining: 60, at: currentNow))
        copilot.resolveNext(with: quotaSnapshot(.copilot, remaining: 70, at: currentNow))
        try await waitUntil {
            model.state(for: .codex)?.refreshing == false
                && model.state(for: .antigravity)?.refreshing == false
                && model.state(for: .copilot)?.refreshing == false
        }

        #expect(model.isServiceRecentlyActive(.antigravity))
        #expect(!model.isServiceRecentlyActive(.codex))
        #expect(model.resolvedMenuBarServiceIDs == [.copilot, .antigravity])

        // Auto menu bar selection persists across long idle periods.
        currentNow = currentNow.addingTimeInterval(3600)
        #expect(!model.isServiceRecentlyActive(.antigravity))
        #expect(!model.isServiceRecentlyActive(.codex))
        #expect(model.resolvedMenuBarServiceIDs == [.copilot, .antigravity])

        // Another service consuming quota takes over the auto selection.
        coordinator.refreshAllMonitored(force: true)
        try await waitUntil {
            codex.fetchCount == 3 && agy.fetchCount == 3 && copilot.fetchCount == 3
        }
        codex.resolveNext(with: quotaSnapshot(.codex, remaining: 40, at: currentNow))
        agy.resolveNext(with: quotaSnapshot(.antigravity, remaining: 60, at: currentNow))
        copilot.resolveNext(with: quotaSnapshot(.copilot, remaining: 70, at: currentNow))
        try await waitUntil {
            model.state(for: .codex)?.refreshing == false
                && model.state(for: .antigravity)?.refreshing == false
                && model.state(for: .copilot)?.refreshing == false
        }
        #expect(model.isServiceRecentlyActive(.codex))
        #expect(!model.isServiceRecentlyActive(.antigravity))
        #expect(model.resolvedMenuBarServiceIDs == [.codex, .antigravity])
        model.popoverDidShow(slot: 0)
        #expect(model.activeServiceID == .codex)
        model.popoverDidClose()
        model.popoverDidShow(slot: 1)
        #expect(model.activeServiceID == .antigravity)
    }

    @Test func launchAtLoginAgentWritesAndRemovesPlist() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-meter-launch-agent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cleanupCalls = 0
        let agent = LaunchAtLoginAgent(
            label: "local.ai-meter.test",
            launchAgentsDirectory: tempDir,
            appBundlePath: { "/Users/test/Applications/AI Meter.app" },
            legacyCleanup: { cleanupCalls += 1 }
        )

        #expect(agent.status() == .disabled)
        let enabledStatus = try agent.setEnabled(true)
        #expect(enabledStatus == .enabled)
        #expect(agent.status() == .enabled)
        #expect(cleanupCalls == 1)

        let data = try Data(contentsOf: agent.plistURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == "local.ai-meter.test")
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["LimitLoadToSessionType"] as? String == "Aqua")
        #expect(plist["ProgramArguments"] as? [String] == ["/usr/bin/open", "-a", "/Users/test/Applications/AI Meter.app"])

        let disabledStatus = try agent.setEnabled(false)
        #expect(disabledStatus == .disabled)
        #expect(agent.status() == .disabled)
        #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        #expect(cleanupCalls == 2)
    }
}

private func quotaSnapshot(_ serviceID: ServiceID, remaining: Int, at date: Date) -> UsageSnapshot {
    UsageSnapshot(
        serviceID: serviceID,
        fetchedAt: date,
        headline: HeadlineMetric(
            title: "5-hour",
            remainingPercent: remaining,
            sectionID: "sec",
            itemID: "5h"
        ),
        sections: [
            QuotaSection(id: "sec", title: "Quota", items: [
                QuotaItem(id: "5h", title: "5-hour", remainingPercent: remaining),
            ]),
        ]
    )
}

private struct WaitTimeout: Error {}
@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    throw WaitTimeout()
}
