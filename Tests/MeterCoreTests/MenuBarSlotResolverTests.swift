import Foundation
import Testing
@testable import MeterCore

struct MenuBarSlotResolverTests {
    let origin = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func slotTargetRawValueRoundTripAndInvalidInputs() {
        #expect(MenuBarSlotTarget.auto.rawValue == "auto")
        #expect(MenuBarSlotTarget.service(.codex).rawValue == "service:codex")
        #expect(MenuBarSlotTarget(rawValue: "auto") == .auto)
        #expect(MenuBarSlotTarget(rawValue: "service:antigravity") == .service(.antigravity))
        #expect(MenuBarSlotTarget(rawValue: "service:") == nil)
        #expect(MenuBarSlotTarget(rawValue: "codex") == nil)
        #expect(MenuBarSlotTarget(rawValue: "") == nil)
    }

    @Test func configDefaultsAndDerivedProperties() {
        let defaults = MenuBarDisplayConfig()
        #expect(defaults.mode == .single)
        #expect(defaults.primarySlot == .auto)
        #expect(defaults.secondarySlot == .auto)
        #expect(defaults.usesAutoSlot)
        #expect(defaults.fixedServiceIDs.isEmpty)

        let singleFixed = MenuBarDisplayConfig(
            mode: .single,
            primarySlot: .service(.codex),
            secondarySlot: .auto
        )
        #expect(!singleFixed.usesAutoSlot)
        #expect(singleFixed.fixedServiceIDs == [.codex])

        let dualAuto = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .auto
        )
        #expect(dualAuto.usesAutoSlot)

        let dualFixed = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .service(.antigravity)
        )
        #expect(!dualFixed.usesAutoSlot)
        #expect(dualFixed.fixedServiceIDs == [.codex, .antigravity])

        let duplicateFixed = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .service(.codex)
        )
        #expect(duplicateFixed.fixedServiceIDs == [.codex])
    }

    @Test func configPersistsAndLoadsFromProviderConfigStore() {
        let store = InMemoryConfigStore()
        let loadedDefaults = MenuBarDisplayConfig.load(from: store)
        #expect(loadedDefaults == MenuBarDisplayConfig())

        let config = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .auto
        )
        config.save(to: store)
        #expect(store.string(forKey: "menuBarDisplayMode") == "dual")
        #expect(store.string(forKey: "menuBarPrimarySlot") == "service:codex")
        #expect(store.string(forKey: "menuBarSecondarySlot") == "auto")
        #expect(MenuBarDisplayConfig.load(from: store) == config)

        let invalidStore = InMemoryConfigStore(strings: [
            "menuBarDisplayMode": "triple",
            "menuBarPrimarySlot": "service:",
            "menuBarSecondarySlot": "unknown",
        ])
        #expect(MenuBarDisplayConfig.load(from: invalidStore) == MenuBarDisplayConfig())
    }

    @Test func singleAutoPicksMostRecentActiveServiceThenFallsBack() {
        let enabled: [ServiceID] = [.codex, .antigravity, .copilot]
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .auto)
        let now = origin.addingTimeInterval(30)

        let recent = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [
                .codex: origin.addingTimeInterval(10),
                .antigravity: origin.addingTimeInterval(20),
            ],
            now: now
        )
        #expect(recent == [.antigravity])

        let tie = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [
                .codex: origin.addingTimeInterval(20),
                .copilot: origin.addingTimeInterval(20),
            ],
            now: now
        )
        #expect(tie == [.codex])

        let timedOut = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [.codex: origin.addingTimeInterval(-870)],
            now: now
        )
        #expect(timedOut == [.copilot])

        let futureActivity = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: origin.addingTimeInterval(10)
        )
        #expect(futureActivity == [.copilot])

        let noActiveNoActiveService = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: nil,
            activityByService: [:],
            now: now
        )
        #expect(noActiveNoActiveService == [.codex])

        let activeServiceDisabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.antigravity, .copilot],
            activeServiceID: .codex,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: now
        )
        #expect(activeServiceDisabled == [.antigravity])
    }

    @Test func singleFixedSlotHonorsEnabledServicesAndIgnoresActivity() {
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .service(.antigravity))
        let resolved = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .antigravity, .copilot],
            activeServiceID: .copilot,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: origin.addingTimeInterval(30)
        )
        #expect(resolved == [.antigravity])

        let disabledFixed = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .copilot],
            activeServiceID: .codex,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: origin.addingTimeInterval(30)
        )
        #expect(disabledFixed.isEmpty)
    }

    @Test func dualAutoResolvesTwoDistinctServicesInSlotOrder() {
        let config = MenuBarDisplayConfig(mode: .dual, primarySlot: .auto, secondarySlot: .auto)
        let enabled: [ServiceID] = [.codex, .antigravity, .copilot]
        let now = origin.addingTimeInterval(30)

        let twoActive = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [
                .codex: origin.addingTimeInterval(10),
                .antigravity: origin.addingTimeInterval(20),
            ],
            now: now
        )
        #expect(twoActive == [.antigravity, .codex])

        let oneActive = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: .copilot,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: now
        )
        #expect(oneActive == [.codex, .copilot])

        let oneActiveNoActiveService = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            activeServiceID: nil,
            activityByService: [.codex: origin.addingTimeInterval(20)],
            now: now
        )
        #expect(oneActiveNoActiveService == [.codex, .antigravity])

        let onlyOneEnabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex],
            activeServiceID: .codex,
            activityByService: [:],
            now: now
        )
        #expect(onlyOneEnabled == [.codex])

        let noneEnabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [],
            activeServiceID: nil,
            activityByService: [:],
            now: now
        )
        #expect(noneEnabled.isEmpty)
    }

    @Test func dualFixedAndAutoSlotsPreserveOrderAndAvoidDuplicates() {
        let now = origin.addingTimeInterval(30)
        let active: [ServiceID: Date] = [
            .codex: origin.addingTimeInterval(20),
            .antigravity: origin.addingTimeInterval(10),
        ]

        let fixedSecond = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .auto,
            secondarySlot: .service(.codex)
        )
        let resolvedFixedSecond = MenuBarSlotResolver.resolve(
            config: fixedSecond,
            enabledServiceIDs: [.codex, .antigravity],
            activeServiceID: .codex,
            activityByService: active,
            now: now
        )
        #expect(resolvedFixedSecond == [.antigravity, .codex])

        let fixedSecondOnlyCodex = MenuBarSlotResolver.resolve(
            config: fixedSecond,
            enabledServiceIDs: [.codex],
            activeServiceID: .codex,
            activityByService: active,
            now: now
        )
        #expect(fixedSecondOnlyCodex == [.codex])

        let fixedFirst = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .auto
        )
        let resolvedFixedFirst = MenuBarSlotResolver.resolve(
            config: fixedFirst,
            enabledServiceIDs: [.codex, .antigravity],
            activeServiceID: .codex,
            activityByService: active,
            now: now
        )
        #expect(resolvedFixedFirst == [.codex, .antigravity])

        let duplicateFixed = MenuBarDisplayConfig(
            mode: .dual,
            primarySlot: .service(.codex),
            secondarySlot: .service(.codex)
        )
        let resolvedDuplicate = MenuBarSlotResolver.resolve(
            config: duplicateFixed,
            enabledServiceIDs: [.codex, .antigravity],
            activeServiceID: nil,
            activityByService: [:],
            now: now
        )
        #expect(resolvedDuplicate == [.codex])
    }

    @Test func customActiveTimeoutIsRespected() {
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .auto)
        let now = origin.addingTimeInterval(120)
        let resolved = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .antigravity],
            activeServiceID: .antigravity,
            activityByService: [.codex: origin.addingTimeInterval(30)],
            now: now,
            activeTimeout: 60
        )
        // codex activity is 90s old, exceeding the custom 60s timeout.
        #expect(resolved == [.antigravity])
    }
}
