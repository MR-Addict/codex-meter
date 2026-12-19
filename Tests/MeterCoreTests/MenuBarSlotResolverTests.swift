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

    @Test func singleAutoKeepsBusyServiceThenFollowsConsumption() {
        let enabled: [ServiceID] = [.codex, .antigravity, .copilot]
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .auto)
        let recent = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [.copilot],
            activityByService: [
                .codex: origin.addingTimeInterval(10),
                .antigravity: origin.addingTimeInterval(20),
            ], now: origin.addingTimeInterval(20)
        )
        #expect(recent == [.antigravity])

        let tie = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [],
            activityByService: [
                .codex: origin.addingTimeInterval(20),
                .copilot: origin.addingTimeInterval(20),
            ], now: origin.addingTimeInterval(20)
        )
        #expect(tie == [.codex])

        let activity: [ServiceID: Date] = [.copilot: origin, .codex: origin.addingTimeInterval(60)]
        for (seconds, expected) in [(179.0, ServiceID.copilot), (180.0, ServiceID.codex)] {
            let result = MenuBarSlotResolver.resolve(
                config: config, enabledServiceIDs: enabled, previous: [.copilot],
                activityByService: activity, now: origin.addingTimeInterval(seconds)
            )
            #expect(result == [expected])
        }

        let noActiveNoActiveService = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [],
            activityByService: [:], now: origin
        )
        #expect(noActiveNoActiveService == [.codex])

        let activeServiceDisabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.antigravity, .copilot],
            previous: [.codex],
            activityByService: [.codex: origin], now: origin
        )
        #expect(activeServiceDisabled == [.antigravity])
    }

    @Test func singleFixedSlotHonorsEnabledServicesAndIgnoresActivity() {
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .service(.antigravity))
        let resolved = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .antigravity, .copilot],
            previous: [.copilot],
            activityByService: [.codex: origin], now: origin
        )
        #expect(resolved == [.antigravity])

        let disabledFixed = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .copilot],
            previous: [.codex],
            activityByService: [.codex: origin], now: origin
        )
        #expect(disabledFixed.isEmpty)
    }

    @Test func dualAutoResolvesTwoDistinctServicesInSlotOrder() {
        let config = MenuBarDisplayConfig(mode: .dual, primarySlot: .auto, secondarySlot: .auto)
        let enabled: [ServiceID] = [.codex, .antigravity, .copilot]

        let twoActive = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [.codex, .antigravity],
            activityByService: [
                .codex: origin.addingTimeInterval(10),
                .antigravity: origin.addingTimeInterval(20),
            ], now: origin.addingTimeInterval(20)
        )
        #expect(twoActive == [.codex, .antigravity])

        let oneActive = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [.antigravity, .copilot],
            activityByService: [.codex: origin, .copilot: origin.addingTimeInterval(-45)], now: origin
        )
        #expect(oneActive == [.codex, .copilot])

        let oneActiveNoActiveService = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: enabled,
            previous: [],
            activityByService: [.codex: origin], now: origin
        )
        #expect(oneActiveNoActiveService == [.codex, .antigravity])

        let onlyOneEnabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex],
            previous: [.codex],
            activityByService: [:], now: origin
        )
        #expect(onlyOneEnabled == [.codex])

        let noneEnabled = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [],
            previous: [],
            activityByService: [:], now: origin
        )
        #expect(noneEnabled.isEmpty)
    }

    @Test func dualFixedAndAutoSlotsPreserveOrderAndAvoidDuplicates() {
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
            previous: [.codex],
            activityByService: active, now: origin.addingTimeInterval(20)
        )
        #expect(resolvedFixedSecond == [.antigravity, .codex])

        let fixedSecondOnlyCodex = MenuBarSlotResolver.resolve(
            config: fixedSecond,
            enabledServiceIDs: [.codex],
            previous: [.codex],
            activityByService: active, now: origin.addingTimeInterval(20)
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
            previous: [.codex],
            activityByService: active, now: origin.addingTimeInterval(20)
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
            previous: [],
            activityByService: [:], now: origin
        )
        #expect(resolvedDuplicate == [.codex])
    }

    @Test func expiredActivityDoesNotDisplaceLastDisplayedService() {
        let config = MenuBarDisplayConfig(mode: .single, primarySlot: .auto)
        let resolved = MenuBarSlotResolver.resolve(
            config: config,
            enabledServiceIDs: [.codex, .antigravity],
            previous: [.antigravity],
            activityByService: [.codex: origin.addingTimeInterval(-3600)], now: origin
        )
        #expect(resolved == [.antigravity])
    }
}
