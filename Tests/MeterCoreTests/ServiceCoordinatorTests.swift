import Foundation
import Testing
@testable import MeterCore

struct ServiceCoordinatorTests {
    let origin = Date(timeIntervalSince1970: 1_700_000_000)

    private func quotaSnapshot(
        serviceID: ServiceID,
        remaining: Int,
        now: Date
    ) -> UsageSnapshot {
        UsageSnapshot(
            serviceID: serviceID,
            fetchedAt: now,
            headline: HeadlineMetric(
                title: "5-hour",
                remainingPercent: remaining,
                sectionID: "sec",
                itemID: "5h"
            ),
            sections: [
                QuotaSection(id: "sec", title: "Gemini", items: [
                    QuotaItem(id: "5h", title: "5-hour", remainingPercent: remaining),
                ]),
            ]
        )
    }

    @Test @MainActor func zeroServicesDetectedAndRescanAutoSelects() async throws {
        let codex = ControlledTestProvider(descriptor: .codex, detected: false)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: false)
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy]),
            configStore: InMemoryConfigStore(),
            startAutomatically: false,
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { coordinator.stop() }

        #expect(coordinator.detectedServices.isEmpty)
        #expect(coordinator.activeServiceID == nil)
        coordinator.refresh()
        #expect(codex.fetchCount == 0)
        #expect(agy.fetchCount == 0)
        #expect(scheduled.isEmpty)

        agy.detected = true
        coordinator.rescanServices()
        #expect(coordinator.detectedServices.map(\.id) == [.antigravity])
        #expect(coordinator.activeServiceID == .antigravity)
        try await waitUntil { agy.fetchCount == 1 }
        agy.resolveNext(remaining: 88)
        try await waitUntil { coordinator.activeState?.refreshing == false }
        #expect(coordinator.activeState?.snapshot?.remainingPercent == 88)
    }

    @Test @MainActor func switchingServicesRetainsAutoMonitoredPreviousAndIsolatesSnapshots() async throws {
        let codex = ControlledTestProvider(descriptor: .codex, detected: true)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: true)
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let store = InMemoryConfigStore()
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy]),
            configStore: store,
            startAutomatically: false,
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { coordinator.stop() }

        coordinator.refresh()
        try await waitUntil { codex.fetchCount == 1 }
        codex.resolveNext(remaining: 91)
        try await waitUntil { coordinator.state(for: .codex)?.refreshing == false }

        coordinator.refresh(force: true)
        try await waitUntil { codex.fetchCount == 2 }
        coordinator.selectService(.antigravity)

        #expect(coordinator.activeServiceID == .antigravity)
        #expect(coordinator.resolvedMenuBarServiceIDs == [.codex])
        #expect(codex.shutdownCount == 0)
        #expect(coordinator.state(for: .codex)?.refreshing == true)
        #expect(coordinator.state(for: .codex)?.snapshot?.remainingPercent == 91)
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity]))

        codex.resolveNext(remaining: 88)
        try await waitUntil { coordinator.state(for: .codex)?.refreshing == false }
        #expect(coordinator.state(for: .codex)?.snapshot?.remainingPercent == 88)

        try await waitUntil { agy.fetchCount == 1 }
        agy.resolveNext(remaining: 74)
        try await waitUntil { coordinator.state(for: .antigravity)?.refreshing == false }
        #expect(coordinator.activeState?.snapshot?.remainingPercent == 74)
        #expect(scheduled.last?.0 == 60)
    }

    @Test @MainActor func cachedTabsUseVisiblePinnedAndBackgroundCadences() async throws {
        let codex = ControlledTestProvider(descriptor: .codex)
        let agy = ControlledTestProvider(descriptor: .antigravity)
        var date = origin
        var delays: [TimeInterval] = []
        let store = InMemoryConfigStore()
        MenuBarDisplayConfig(primarySlot: .service(.codex)).save(to: store)
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy]), configStore: store,
            now: { date }, scheduler: { delay, _ in delays.append(delay) }
        )
        defer { coordinator.stop() }
        try await waitUntil { codex.fetchCount == 1 && agy.fetchCount == 1 }
        codex.resolveNext(remaining: 80)
        agy.resolveNext(remaining: 70)
        try await waitUntil { delays.count == 2 }
        #expect(delays.sorted() == [60, 180])

        date = origin.addingTimeInterval(15)
        coordinator.resumeEnvironment()
        coordinator.popoverDidShow()
        coordinator.selectService(.antigravity)
        #expect(delays.last == 15)
        #expect(coordinator.activeState?.refreshing == false)
        #expect(coordinator.activeState?.menuBarValue == "70%")
        coordinator.popoverDidClose()
        #expect(delays.last == 165)
        date = origin.addingTimeInterval(31)
        coordinator.popoverDidShow()
        coordinator.selectService(.antigravity)
        coordinator.refresh(force: true)
        try await waitUntil { codex.fetchCount == 2 && agy.fetchCount == 2 }
        #expect(coordinator.activeState?.menuBarValue == "70%")
        #expect(coordinator.isOverdue(.antigravity, at: date))
        codex.resolveNext(remaining: 79)
        agy.resolveNext(remaining: 69)
        try await waitUntil { coordinator.activeState?.refreshing == false }
        #expect(!coordinator.isOverdue(.antigravity, at: date))
        coordinator.refresh(force: true)
        try await waitUntil { agy.fetchCount == 3 }
        #expect(codex.fetchCount == 2)
    }

    @Test @MainActor func fixedSingleConfigOpensPinnedServiceAndKeepsItDuringBrowsing() {
        let codex = ControlledTestProvider(descriptor: .codex, detected: true)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: true)
        let copilot = ControlledTestProvider(descriptor: .copilot, detected: true)
        let store = InMemoryConfigStore()
        MenuBarDisplayConfig(
            mode: .single,
            primarySlot: .service(.copilot)
        ).save(to: store)
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy, copilot]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        #expect(coordinator.activeServiceID == .copilot)
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity, .copilot]))

        coordinator.selectService(.antigravity)
        #expect(coordinator.activeServiceID == .antigravity)
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity, .copilot]))
        #expect(coordinator.resolvedMenuBarServiceIDs == [.copilot])
        coordinator.popoverDidClose()
        #expect(coordinator.activeServiceID == .copilot)
        #expect(agy.shutdownCount == 0)
        #expect(copilot.shutdownCount == 0)
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity, .copilot]))
        copilot.detected = false
        coordinator.rescanServices()
        #expect(coordinator.menuBarConfig.primarySlot == .service(.copilot))
        #expect(coordinator.resolvedMenuBarServiceIDs.isEmpty)
        copilot.detected = true
        coordinator.rescanServices()
        coordinator.popoverDidShow()
        #expect(coordinator.activeServiceID == .copilot)
        coordinator.setServiceEnabled(.copilot, enabled: false)
        #expect(coordinator.menuBarConfig.primarySlot == .auto)
        #expect(coordinator.resolvedMenuBarServiceIDs == [.codex])
    }

    @Test @MainActor func autoAndDualConfigsMonitorAllEnabledServicesInBackground() async throws {
        let codex = ControlledTestProvider(descriptor: .codex, detected: true)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: true)
        var scheduled: [(TimeInterval, @MainActor () -> Void)] = []
        let fixedNow = origin
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy]),
            configStore: InMemoryConfigStore(),
            startAutomatically: true,
            now: { fixedNow },
            scheduler: { scheduled.append(($0, $1)) }
        )
        defer { coordinator.stop() }

        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity]))
        try await waitUntil { codex.fetchCount == 1 && agy.fetchCount == 1 }
        codex.resolveNext(with: quotaSnapshot(serviceID: .codex, remaining: 80, now: origin))
        agy.resolveNext(with: quotaSnapshot(serviceID: .antigravity, remaining: 70, now: origin))
        try await waitUntil {
            coordinator.state(for: .codex)?.snapshot != nil
                && coordinator.state(for: .antigravity)?.snapshot != nil
        }
        #expect(coordinator.state(for: .codex)?.snapshot?.remainingPercent == 80)
        #expect(coordinator.state(for: .antigravity)?.snapshot?.remainingPercent == 70)
        #expect(scheduled.contains(where: { $0.0 == RefreshPolicy.idleInterval }))

        coordinator.setMenuBarConfig(MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .auto
        ))
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity]))
        #expect(coordinator.resolvedMenuBarServiceIDs == [.codex, .antigravity])
    }

    @Test @MainActor func backgroundConsumptionSwitchesAutoMenuBarAndPersistsUntilAnotherServiceConsumes() async throws {
        let codex = ControlledTestProvider(descriptor: .codex, detected: true)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: true)
        var currentNow = origin
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy]),
            configStore: InMemoryConfigStore(),
            startAutomatically: true,
            now: { currentNow },
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        try await waitUntil { codex.fetchCount == 1 && agy.fetchCount == 1 }
        codex.resolveNext(with: quotaSnapshot(serviceID: .codex, remaining: 90, now: origin))
        agy.resolveNext(with: quotaSnapshot(serviceID: .antigravity, remaining: 80, now: origin))
        try await waitUntil {
            coordinator.state(for: .codex)?.refreshing == false
                && coordinator.state(for: .antigravity)?.refreshing == false
        }
        #expect(coordinator.resolvedMenuBarServiceIDs == [.codex])

        currentNow = origin.addingTimeInterval(60)
        coordinator.refreshAllMonitored(force: true)
        try await waitUntil { codex.fetchCount == 2 && agy.fetchCount == 2 }
        codex.resolveNext(with: quotaSnapshot(serviceID: .codex, remaining: 90, now: currentNow))
        agy.resolveNext(with: quotaSnapshot(serviceID: .antigravity, remaining: 60, now: currentNow))
        try await waitUntil {
            coordinator.state(for: .codex)?.refreshing == false
                && coordinator.state(for: .antigravity)?.refreshing == false
        }

        #expect(coordinator.state(for: .antigravity)?.lastActivityAt == currentNow)
        #expect(coordinator.isRecentlyActive(.antigravity))
        #expect(coordinator.resolvedMenuBarServiceIDs == [.antigravity])

        // Auto menu bar focus persists across long idle periods.
        let muchLater = currentNow.addingTimeInterval(3600)
        currentNow = muchLater
        #expect(coordinator.resolvedMenuBarServiceIDs == [.antigravity])
        #expect(!coordinator.isRecentlyActive(.antigravity))

        // Another service consuming quota takes over the auto slot.
        coordinator.refreshAllMonitored(force: true)
        try await waitUntil { codex.fetchCount == 3 && agy.fetchCount == 3 }
        codex.resolveNext(with: quotaSnapshot(serviceID: .codex, remaining: 40, now: muchLater))
        agy.resolveNext(with: quotaSnapshot(serviceID: .antigravity, remaining: 60, now: muchLater))
        try await waitUntil {
            coordinator.state(for: .codex)?.refreshing == false
                && coordinator.state(for: .antigravity)?.refreshing == false
        }
        #expect(coordinator.state(for: .codex)?.lastActivityAt == muchLater)
        #expect(coordinator.resolvedMenuBarServiceIDs == [.codex])
    }

    @Test @MainActor func togglingServicesPersistsStateSwitchesActiveAndHandlesAllDisabled() async throws {
        let codex = ControlledTestProvider(descriptor: .codex, detected: true)
        let agy = ControlledTestProvider(descriptor: .antigravity, detected: true)
        let copilot = ControlledTestProvider(descriptor: .copilot, detected: true)
        let store = InMemoryConfigStore()
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex, agy, copilot]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        coordinator.setServiceEnabled(.codex, enabled: false)
        #expect(!coordinator.isServiceEnabled(.codex))
        #expect(codex.shutdownCount == 1)
        #expect(coordinator.activeServiceID == .antigravity)
        #expect(store.stringArray(forKey: ServiceCoordinator.disabledServicesDefaultsKey) == ["codex"])

        coordinator.selectService(.codex)
        #expect(coordinator.activeServiceID == .antigravity)

        coordinator.setServiceEnabled(.antigravity, enabled: false)
        coordinator.setServiceEnabled(.copilot, enabled: false)
        #expect(coordinator.activeServiceID == nil)
        #expect(coordinator.enabledServices.isEmpty)
        #expect(coordinator.detectedServices.count == 3)

        coordinator.setServiceEnabled(.copilot, enabled: true)
        #expect(coordinator.activeServiceID == .copilot)
        try await waitUntil { copilot.fetchCount >= 2 }

        let reloaded = ServiceCoordinator(
            registry: ServiceRegistry(providers: [
                ControlledTestProvider(descriptor: .codex, detected: true),
                ControlledTestProvider(descriptor: .antigravity, detected: true),
                ControlledTestProvider(descriptor: .copilot, detected: true),
            ]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { reloaded.stop() }
        #expect(!reloaded.isServiceEnabled(.codex))
        #expect(!reloaded.isServiceEnabled(.antigravity))
        #expect(reloaded.isServiceEnabled(.copilot))
        #expect(reloaded.activeServiceID == .copilot)
    }

    @Test @MainActor func saveAPIKeyDetectsAndMonitorsDeepSeek() async throws {
        let store = InMemoryConfigStore()
        let fixedNow = origin
        let balanceURL = DeepSeekProvider.balanceURL
        let provider = DeepSeekProvider(
            configStore: store,
            environment: { [:] },
            fetchData: { _ in
                let response = HTTPURLResponse(
                    url: balanceURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                let body = """
                {"is_available": true, "balance_infos": [
                  {"currency":"USD","total_balance":"12.50","granted_balance":"2.50","topped_up_balance":"10.00"}
                ]}
                """
                return (Data(body.utf8), response)
            },
            now: { fixedNow }
        )
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [provider]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        #expect(!coordinator.hasAPIKey(for: .deepseek))
        #expect(coordinator.detectionStatus(for: .deepseek) == .notFound)
        #expect(coordinator.activeServiceID == nil)
        #expect(coordinator.monitoredServiceIDs.isEmpty)

        coordinator.saveAPIKey("  sk-test-key \n", for: .deepseek)
        #expect(store.string(forKey: "deepseekAPIKey") == "sk-test-key")
        #expect(coordinator.hasAPIKey(for: .deepseek))
        #expect(coordinator.detectionStatus(for: .deepseek) == .detected(source: "API Key (Settings)"))
        #expect(coordinator.activeServiceID == .deepseek)
        #expect(coordinator.monitoredServiceIDs == Set([.deepseek]))

        try await waitUntil { coordinator.state(for: .deepseek)?.snapshot != nil }
        #expect(coordinator.state(for: .deepseek)?.snapshot?.headline?.valueDisplay == "$12.50")
        #expect(coordinator.state(for: .deepseek)?.menuBarValue == "$12.50")

        coordinator.saveAPIKey("   ", for: .deepseek)
        #expect(store.string(forKey: "deepseekAPIKey") == nil)
        #expect(!coordinator.hasAPIKey(for: .deepseek))
        #expect(coordinator.detectionStatus(for: .deepseek) == .notFound)
        #expect(coordinator.activeServiceID == nil)
        #expect(coordinator.monitoredServiceIDs.isEmpty)
    }

    @Test @MainActor func menuBarConfigPersistsAcrossCoordinatorReloads() {
        let store = InMemoryConfigStore()
        let config = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .service(.antigravity)
        )
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [
                ControlledTestProvider(descriptor: .codex, detected: true),
                ControlledTestProvider(descriptor: .antigravity, detected: true),
                ControlledTestProvider(descriptor: .copilot, detected: true),
            ]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        coordinator.setMenuBarConfig(config)
        #expect(coordinator.menuBarConfig == config)
        #expect(store.string(forKey: MenuBarDisplayConfig.modeKey) == "dual")
        #expect(store.string(forKey: MenuBarDisplayConfig.primarySlotKey) == "service:codex")
        #expect(store.string(forKey: MenuBarDisplayConfig.secondarySlotKey) == "service:antigravity")
        #expect(coordinator.monitoredServiceIDs == Set([.codex, .antigravity, .copilot]))

        let reloaded = ServiceCoordinator(
            registry: ServiceRegistry(providers: [
                ControlledTestProvider(descriptor: .codex, detected: true),
                ControlledTestProvider(descriptor: .antigravity, detected: true),
                ControlledTestProvider(descriptor: .copilot, detected: true),
            ]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { reloaded.stop() }

        #expect(reloaded.menuBarConfig == config)
        #expect(reloaded.monitoredServiceIDs == Set([.codex, .antigravity, .copilot]))
        #expect(reloaded.resolvedMenuBarServiceIDs == [.codex, .antigravity])
    }

    @Test @MainActor func sharedConfigStoreSynchronizesCustomExecutableBetweenCoordinatorAndProvider() {
        let store = InMemoryConfigStore()
        let codex = CodexProvider(configStore: store)
        let coordinator = ServiceCoordinator(
            registry: ServiceRegistry(providers: [codex]),
            configStore: store,
            startAutomatically: false,
            scheduler: { _, _ in }
        )
        defer { coordinator.stop() }

        // Point Codex to `/bin/sh` (always executable on macOS) via the coordinator's shared store.
        coordinator.setCustomExecutablePath("/bin/sh", for: .codex)
        #expect(coordinator.hasCustomExecutable(for: .codex))
        #expect(codex.detect() == .detected(source: "/bin/sh"))
        #expect(coordinator.detectionStatus(for: .codex) == .detected(source: "/bin/sh"))

        // Pointing to a nonexistent path clears detection immediately.
        coordinator.setCustomExecutablePath("/nonexistent/codex-bin", for: .codex)
        #expect(codex.detect() == .notFound)
        #expect(coordinator.detectionStatus(for: .codex) == .notFound)

        coordinator.setCustomExecutablePath(nil, for: .codex)
        #expect(!coordinator.hasCustomExecutable(for: .codex))
    }
}
