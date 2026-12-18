import Foundation
import Testing
@testable import MeterCore

struct UsageActivityTrackerTests {
    let origin = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(
        serviceID: ServiceID = .antigravity,
        sections: [QuotaSection]
    ) -> UsageSnapshot {
        UsageSnapshot(serviceID: serviceID, fetchedAt: origin, headline: nil, sections: sections)
    }

    private func item(
        _ id: String,
        title: String,
        remaining: Int?,
        numeric: Double? = nil,
        reset: ResetDisplayPolicy = .none,
        disabled: Bool = false
    ) -> QuotaItem {
        QuotaItem(
            id: id,
            title: title,
            remainingPercent: remaining,
            numericValue: numeric,
            resetPolicy: reset,
            isDisabled: disabled
        )
    }

    @Test func coldStartEstablishesBaselineWithoutActivity() {
        let current = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("5h", title: "5-hour", remaining: 70),
            ]),
        ])
        #expect(UsageActivityTracker.detectConsumption(previous: nil, current: current, now: origin) == nil)
    }

    @Test func detectsConsumptionEvent() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("5h", title: "5-hour", remaining: 80),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("5h", title: "5-hour", remaining: 70),
            ]),
        ])
        let detectedAt = origin.addingTimeInterval(60)
        let change = UsageActivityTracker.detectConsumption(previous: previous, current: current, now: detectedAt)
        #expect(change == UsageActivityChange(sectionID: "sec", itemID: "5h", detectedAt: detectedAt))
    }

    @Test func ignoresIncreasesSmallNoiseDisabledItemsAndMissingBaselines() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", items: [
                item("reset", title: "5-hour", remaining: 50),
                item("noise", title: "Weekly", remaining: 80),
                item("disabled", title: "Weekly", remaining: 90),
                item("gone", title: "Old", remaining: 80),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", items: [
                item("reset", title: "5-hour", remaining: 90), // quota reset / increase
                item("noise", title: "Weekly", remaining: 80, numeric: 79.9999995), // within 1e-6
                item("disabled", title: "Weekly", remaining: 10, disabled: true),
                item("new", title: "New", remaining: 60),
            ]),
        ])
        #expect(UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin) == nil)
    }

    @Test func numericBalancesSupportConsumption() {
        let previous = snapshot(serviceID: .deepseek, sections: [
            QuotaSection(id: "deepseek-balance-usd", title: "Balance (USD)", items: [
                item("total", title: "Total balance", remaining: nil, numeric: 12.50),
            ]),
        ])
        let current = snapshot(serviceID: .deepseek, sections: [
            QuotaSection(id: "deepseek-balance-usd", title: "Balance (USD)", items: [
                item("total", title: "Total balance", remaining: nil, numeric: 10.00),
            ]),
        ])
        let change = UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin)
        #expect(change?.sectionID == "deepseek-balance-usd")
        #expect(change?.itemID == "total")
    }

    @Test func prefersExhaustedWeeklyOverFiveHourAndOtherDrops() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("5h", title: "5-hour", remaining: 100),
                item("weekly", title: "Weekly", remaining: 10),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("5h", title: "5-hour", remaining: 20),
                item("weekly", title: "Weekly", remaining: 0),
            ]),
        ])
        let change = UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin)
        #expect(change?.sectionID == "sec")
        #expect(change?.itemID == "weekly")
    }

    @Test func prefersFiveHourOverNonExhaustedWeeklyAndLargerOtherDrop() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("weekly", title: "Weekly", remaining: 80),
                item("5h", title: "5-hour", remaining: 100),
                item("other", title: "Model quota", remaining: 100),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", title: "Gemini", items: [
                item("weekly", title: "Weekly", remaining: 50),
                item("5h", title: "5-hour", remaining: 95),
                item("other", title: "Model quota", remaining: 10),
            ]),
        ])
        let change = UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin)
        #expect(change?.itemID == "5h")
    }

    @Test func fallsBackToLargestDropThenSectionOrder() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", title: "Group", items: [
                item("small", title: "Small", remaining: 80),
                item("large", title: "Large", remaining: 90),
            ]),
            QuotaSection(id: "sec2", title: "Other", items: [
                item("tie", title: "Tie", remaining: 60),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", title: "Group", items: [
                item("small", title: "Small", remaining: 75),
                item("large", title: "Large", remaining: 50),
            ]),
            QuotaSection(id: "sec2", title: "Other", items: [
                item("tie", title: "Tie", remaining: 40),
            ]),
        ])
        #expect(
            UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin)?.itemID == "large"
        )

        let tiedCurrent = snapshot(sections: [
            QuotaSection(id: "sec", title: "Group", items: [
                item("small", title: "Small", remaining: 70),
                item("large", title: "Large", remaining: 80),
            ]),
        ])
        #expect(
            UsageActivityTracker.detectConsumption(previous: previous, current: tiedCurrent, now: origin)?.itemID == "small"
        )
    }

    @Test func matchesWindowByIDWhenTitleIsGeneric() {
        let previous = snapshot(sections: [
            QuotaSection(id: "sec", items: [
                item("gemini-weekly", title: "Limit", remaining: 10),
                item("gemini-5h", title: "Limit", remaining: 100),
            ]),
        ])
        let current = snapshot(sections: [
            QuotaSection(id: "sec", items: [
                item("gemini-weekly", title: "Limit", remaining: 0),
                item("gemini-5h", title: "Limit", remaining: 20),
            ]),
        ])
        #expect(
            UsageActivityTracker.detectConsumption(previous: previous, current: current, now: origin)?.itemID
                == "gemini-weekly"
        )
    }

    @Test func makeActiveHeadlineCombinesGroupAndItemTitle() throws {
        let resetAt = origin.addingTimeInterval(3600)
        let snapshot = snapshot(sections: [
            QuotaSection(id: "agy-gemini", title: "Gemini", items: [
                item("agy-gemini-5h", title: "5-hour", remaining: 70, reset: .at(resetAt)),
            ]),
        ])
        let focus = UsageActivityChange(
            sectionID: "agy-gemini",
            itemID: "agy-gemini-5h",
            detectedAt: origin
        )
        let headline = try #require(
            UsageActivityTracker.makeActiveHeadline(from: snapshot, focus: focus)
        )
        #expect(headline.title == "Gemini · 5-hour")
        #expect(headline.remainingPercent == 70)
        #expect(headline.numericValue == 70)
        #expect(headline.valueDisplay == "70%")
        #expect(headline.nearestResetAt == resetAt)
        #expect(headline.subtitle == nil)
        #expect(headline.sectionID == "agy-gemini")
        #expect(headline.itemID == "agy-gemini-5h")
        #expect(headline.isActiveFocus)
        #expect(headline.isAvailable)
    }

    @Test func makeActiveHeadlineUsesCleanTitleAndUnavailableSubtitle() throws {
        let reset = ResetDisplayPolicy.unavailable
        let redundant = snapshot(sections: [
            QuotaSection(id: "sec", title: "Weekly", items: [
                item("weekly", title: "Weekly", remaining: 40, reset: reset),
            ]),
        ])
        let focus = UsageActivityChange(sectionID: "sec", itemID: "weekly", detectedAt: origin)
        let headline = try #require(
            UsageActivityTracker.makeActiveHeadline(from: redundant, focus: focus)
        )
        #expect(headline.title == "Weekly")
        #expect(headline.subtitle == "Reset time unavailable")
        #expect(headline.nearestResetAt == nil)

        let untitled = snapshot(sections: [
            QuotaSection(id: "sec", items: [
                item("item", title: "5-hour", remaining: 55),
            ]),
        ])
        let untitledFocus = UsageActivityChange(sectionID: "sec", itemID: "item", detectedAt: origin)
        #expect(
            UsageActivityTracker.makeActiveHeadline(from: untitled, focus: untitledFocus)?.title
                == "5-hour"
        )
    }

    @Test func makeActiveHeadlineForBalanceItemAndInvalidFocusCases() throws {
        let snapshot = snapshot(serviceID: .deepseek, sections: [
            QuotaSection(id: "deepseek-balance-usd", title: "Balance (USD)", items: [
                item("deepseek-usd-total", title: "Total balance", remaining: nil, numeric: 12.50),
                item("disabled", title: "Disabled", remaining: 50, disabled: true),
                item("empty", title: "Empty", remaining: nil),
            ]),
        ])
        let focus = UsageActivityChange(
            sectionID: "deepseek-balance-usd",
            itemID: "deepseek-usd-total",
            detectedAt: origin
        )
        let headline = try #require(
            UsageActivityTracker.makeActiveHeadline(from: snapshot, focus: focus)
        )
        #expect(headline.title == "Balance (USD) · Total balance")
        #expect(headline.remainingPercent == nil)
        #expect(headline.numericValue == 12.50)
        #expect(headline.isActiveFocus)

        // Missing section
        #expect(
            UsageActivityTracker.makeActiveHeadline(
                from: snapshot,
                focus: .init(sectionID: "missing", itemID: "deepseek-usd-total", detectedAt: origin)
            ) == nil
        )
        // Missing item
        #expect(
            UsageActivityTracker.makeActiveHeadline(
                from: snapshot,
                focus: .init(sectionID: "deepseek-balance-usd", itemID: "missing", detectedAt: origin)
            ) == nil
        )
        // Disabled item
        #expect(
            UsageActivityTracker.makeActiveHeadline(
                from: snapshot,
                focus: .init(sectionID: "deepseek-balance-usd", itemID: "disabled", detectedAt: origin)
            ) == nil
        )
        // Item without percent or numeric value
        #expect(
            UsageActivityTracker.makeActiveHeadline(
                from: snapshot,
                focus: .init(sectionID: "deepseek-balance-usd", itemID: "empty", detectedAt: origin)
            ) == nil
        )
    }

    @Test func makeActiveHeadlinePreservesMatchingAvailableBaseHeadline() throws {
        let usage = try DeepSeekUsage.decode(Data("""
        {"is_available": true, "balance_infos": [
          {"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}
        ]}
        """.utf8))
        let snapshot = usage.toSnapshot(fetchedAt: origin)
        let focus = UsageActivityChange(
            sectionID: "deepseek-balance-cny",
            itemID: "deepseek-cny-total",
            detectedAt: origin
        )
        let headline = try #require(
            UsageActivityTracker.makeActiveHeadline(from: snapshot, focus: focus)
        )
        #expect(headline.title == "Balance (CNY)")
        #expect(headline.subtitle == "API balance available")
        #expect(headline.numericValue == 110)
        #expect(headline.valueDisplay == "¥110.00")
        #expect(headline.sectionID == "deepseek-balance-cny")
        #expect(headline.itemID == "deepseek-cny-total")
        #expect(headline.isActiveFocus)
        #expect(headline.isAvailable)
    }

    @Test @MainActor func serviceStateKeepsActiveFocusUntilConsumptionChangesOrItemUnavailable() throws {
        let base = UsageSnapshot(
            serviceID: .antigravity,
            fetchedAt: origin,
            headline: HeadlineMetric(
                title: "Gemini · 5-hour",
                remainingPercent: 80,
                sectionID: "agy-gemini",
                itemID: "agy-gemini-5h"
            ),
            sections: [
                QuotaSection(id: "agy-gemini", title: "Gemini", items: [
                    item("agy-gemini-5h", title: "5-hour", remaining: 80),
                ]),
            ]
        )
        let state = ServiceState(descriptor: .antigravity)
        state.succeed(base, now: origin)
        #expect(state.activeFocus == nil)
        #expect(state.lastActivityAt == nil)
        #expect(!state.isRecentlyActive)
        #expect(state.effectiveHeadline?.isActiveFocus == false)

        let detectedAt = origin.addingTimeInterval(60)
        let dropped = UsageSnapshot(
            serviceID: .antigravity,
            fetchedAt: detectedAt,
            headline: HeadlineMetric(
                title: "Gemini · 5-hour",
                remainingPercent: 70,
                sectionID: "agy-gemini",
                itemID: "agy-gemini-5h"
            ),
            sections: [
                QuotaSection(id: "agy-gemini", title: "Gemini", items: [
                    item("agy-gemini-5h", title: "5-hour", remaining: 70),
                ]),
            ]
        )
        state.succeed(dropped, now: detectedAt)

        let expectedFocus = UsageActivityChange(
            sectionID: "agy-gemini",
            itemID: "agy-gemini-5h",
            detectedAt: detectedAt
        )
        #expect(state.activeFocus == expectedFocus)
        #expect(state.lastActivityAt == detectedAt)
        #expect(state.isRecentlyActive)
        let focused = try #require(state.effectiveHeadline)
        #expect(focused.title == "Gemini · 5-hour")
        #expect(focused.remainingPercent == 70)
        #expect(focused.isActiveFocus)
        #expect(state.menuBarValue == "70%")
        #expect(state.quotaDescription == "Gemini · 5-hour · 70%")

        // Focus persists across long idle periods when no new consumption is detected.
        let muchLater = detectedAt.addingTimeInterval(3600)
        state.succeed(dropped, now: muchLater)
        #expect(state.activeFocus == expectedFocus)
        #expect(state.lastActivityAt == detectedAt)
        #expect(state.isRecentlyActive)
        let stillFocused = try #require(state.effectiveHeadline)
        #expect(stillFocused.isActiveFocus)
        #expect(stillFocused.remainingPercent == 70)
        #expect(state.menuBarValue == "70%")

        // New consumption on the same item updates the focus event.
        let laterConsumption = detectedAt.addingTimeInterval(3660)
        let droppedAgain = UsageSnapshot(
            serviceID: .antigravity,
            fetchedAt: laterConsumption,
            headline: HeadlineMetric(
                title: "Gemini · 5-hour",
                remainingPercent: 50,
                sectionID: "agy-gemini",
                itemID: "agy-gemini-5h"
            ),
            sections: [
                QuotaSection(id: "agy-gemini", title: "Gemini", items: [
                    item("agy-gemini-5h", title: "5-hour", remaining: 50),
                ]),
            ]
        )
        state.succeed(droppedAgain, now: laterConsumption)
        #expect(state.activeFocus == UsageActivityChange(
            sectionID: "agy-gemini",
            itemID: "agy-gemini-5h",
            detectedAt: laterConsumption
        ))
        #expect(state.lastActivityAt == laterConsumption)
        #expect(state.effectiveHeadline?.remainingPercent == 50)
        #expect(state.effectiveHeadline?.isActiveFocus == true)

        // Disabling the focused item clears focus.
        let disabled = UsageSnapshot(
            serviceID: .antigravity,
            fetchedAt: laterConsumption.addingTimeInterval(60),
            headline: HeadlineMetric(
                title: "Gemini · 5-hour",
                remainingPercent: 50,
                sectionID: "agy-gemini",
                itemID: "agy-gemini-5h"
            ),
            sections: [
                QuotaSection(id: "agy-gemini", title: "Gemini", items: [
                    item("agy-gemini-5h", title: "5-hour", remaining: 50, disabled: true),
                ]),
            ]
        )
        state.succeed(disabled, now: laterConsumption.addingTimeInterval(60))
        #expect(state.activeFocus == nil)
        #expect(state.lastActivityAt == laterConsumption)
        #expect(state.isRecentlyActive)
        #expect(state.effectiveHeadline?.isActiveFocus == false)

        // Removing the focused item also clears focus.
        let stateForRemoval = ServiceState(descriptor: .antigravity)
        stateForRemoval.succeed(base, now: origin)
        stateForRemoval.succeed(dropped, now: detectedAt)
        #expect(stateForRemoval.activeFocus != nil)
        let removed = UsageSnapshot(
            serviceID: .antigravity,
            fetchedAt: detectedAt.addingTimeInterval(60),
            headline: nil,
            sections: []
        )
        stateForRemoval.succeed(removed, now: detectedAt.addingTimeInterval(60))
        #expect(stateForRemoval.activeFocus == nil)
        #expect(stateForRemoval.effectiveHeadline == nil)
    }

    @Test func headlineMetricAndQuotaItemDeriveNumericValuesAndAvailability() {
        let derived = HeadlineMetric(title: "Remaining", remainingPercent: 82)
        #expect(derived.numericValue == 82)
        #expect(derived.isAvailable)
        #expect(derived.isActiveFocus == false)

        let explicit = HeadlineMetric(
            title: "Balance (USD)",
            remainingPercent: nil,
            numericValue: 10.5,
            valueDisplay: "$10.50"
        )
        #expect(explicit.numericValue == 10.5)
        #expect(explicit.isAvailable)

        let unavailable = HeadlineMetric(title: "Primary quota", remainingPercent: nil)
        #expect(unavailable.numericValue == nil)
        #expect(!unavailable.isAvailable)

        let forcedUnavailable = HeadlineMetric(title: "Remaining", remainingPercent: 50, isAvailable: false)
        #expect(!forcedUnavailable.isAvailable)

        let itemDerived = QuotaItem(id: "a", title: "A", remainingPercent: 40)
        #expect(itemDerived.numericValue == 40)
        let itemExplicit = QuotaItem(id: "b", title: "B", remainingPercent: nil, numericValue: 9.25)
        #expect(itemExplicit.numericValue == 9.25)
    }
}
