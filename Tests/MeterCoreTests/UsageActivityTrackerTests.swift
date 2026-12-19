import Foundation
import Testing
@testable import MeterCore

struct UsageActivityTrackerTests {
    let origin = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(_ sections: [QuotaSection]) -> UsageSnapshot {
        UsageSnapshot(serviceID: .antigravity, fetchedAt: origin, headline: nil, sections: sections)
    }

    @Test func ignoresColdStartResetsNoiseAndMissingOrDisabledReadings() {
        let old = snapshot([QuotaSection(id: "sec", items: [
            QuotaItem(id: "reset", title: "5-hour", remainingPercent: 40),
            QuotaItem(id: "noise", title: "Weekly", remainingPercent: 80),
            QuotaItem(id: "disabled", title: "Other", remainingPercent: 90),
            QuotaItem(id: "missing", title: "Other", remainingPercent: nil),
        ])])
        let new = snapshot([QuotaSection(id: "sec", items: [
            QuotaItem(id: "reset", title: "5-hour", remainingPercent: 100),
            QuotaItem(id: "noise", title: "Weekly", remainingPercent: 80, numericValue: 79.9999995),
            QuotaItem(id: "disabled", title: "Other", remainingPercent: 10, isDisabled: true),
            QuotaItem(id: "missing", title: "Other", remainingPercent: 20),
            QuotaItem(id: "new", title: "Other", remainingPercent: 0),
        ])])
        #expect(UsageActivityTracker.consumedSection(previous: nil, current: old) == nil)
        #expect(UsageActivityTracker.consumedSection(previous: old, current: new) == nil)
    }

    @Test func simultaneousDropsPreferFiveHourThenLargestDropAndStableOrder() {
        func groups(_ values: [Int]) -> UsageSnapshot {
            snapshot(values.enumerated().map { index, value in
                QuotaSection(id: "group-\(index)", items: [
                    QuotaItem(id: "limit", title: "Limit", remainingPercent: value,
                              window: index == 0 ? .weekly : .fiveHour),
                ])
            })
        }
        let baseline = groups([100, 100, 100])
        #expect(UsageActivityTracker.consumedSection(previous: baseline, current: groups([0, 95, 80])) == "group-2")
        #expect(UsageActivityTracker.consumedSection(previous: baseline, current: groups([0, 95, 95])) == "group-1")
    }

    @Test @MainActor func weeklyOnlyChangeSelectsGroupAndKeepsItsFiveHourReading() throws {
        func usage(_ weekly: Int, disabled: Bool = false) throws -> UsageSnapshot {
            let json = """
            {"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_percent":90}]},
                       {"name":"Claude and GPT models","buckets":[
                        {"window":"weekly","remaining_percent":\(weekly),"reset_in_seconds":86400},
                        {"window":"5h","remaining_percent":45,"reset_in_seconds":3600,"disabled":\(disabled)}]}]}
            """
            return try AntigravityUsage.decode(Data(json.utf8), now: origin).toSnapshot()
        }
        let state = ServiceState(descriptor: .antigravity)
        state.succeed(try usage(35), now: origin)
        #expect(state.menuBarValue == "90%")
        #expect(state.lastActivityAt == nil)
        let next = try usage(30)
        state.succeed(next, now: origin)
        #expect(state.effectiveHeadline?.title == "Claude & GPT · 5-hour")
        #expect(state.effectiveHeadline?.nearestResetAt == origin.addingTimeInterval(3600))
        #expect(state.menuBarValue == "45%")
        #expect(next.sections[1].summaryItem?.valueDisplay == "45%")
        #expect(state.isRecentlyActive(at: origin.addingTimeInterval(299)))
        #expect(!state.isRecentlyActive(at: origin.addingTimeInterval(300)))
        state.succeed(next, now: origin.addingTimeInterval(3600))
        #expect(state.menuBarValue == "45%")
        state.succeed(try usage(0))
        #expect(state.menuBarValue == "45% ⚠︎")
        #expect(state.exhaustedWeekly?.resetPolicy.date == origin.addingTimeInterval(86400))
        state.succeed(try usage(100, disabled: true))
        #expect(state.menuBarValue == "100%")
        #expect(state.effectiveHeadline?.title == "Claude & GPT · Weekly")
        state.succeed(snapshot([]))
        #expect(state.effectiveHeadline == nil)
        state.succeed(next)
        #expect(state.menuBarValue == "90%")
    }

    @Test @MainActor func codexWeeklyDropNeverOverridesFiveHour() throws {
        let state = ServiceState(descriptor: .codex)
        for used in [10, 20, 100] {
            let json = """
            {"rateLimits":{"primary":{"usedPercent":32,"windowDurationMins":300},
                           "secondary":{"usedPercent":\(used),"windowDurationMins":10080}}}
            """
            state.succeed(try CodexUsage.decode(Data(json.utf8)).toSnapshot(), now: origin)
            #expect(state.effectiveHeadline?.valueDisplay == "68%")
            #expect(state.menuBarValue == (used == 100 ? "68% ⚠︎" : "68%"))
        }
        #expect(state.lastActivityAt == origin)
    }

    @Test @MainActor func secondaryUsageKeepsProviderHeadline() throws {
        let copilot = ServiceState(descriptor: .copilot)
        for remaining in [100, 20] {
            let json = """
            {"quota_snapshots":{"chat":{"percent_remaining":80},"completions":{"percent_remaining":\(remaining)}}}
            """
            copilot.succeed(try CopilotUsage.decode(Data(json.utf8)).toSnapshot(), now: origin)
        }
        #expect(copilot.lastActivityAt == origin)
        #expect(copilot.menuBarValue == "80%")

        let balance = ServiceState(descriptor: .deepseek)
        for dollars in [12.5, 10.0] {
            let usage = DeepSeekUsage(isAvailable: true, balanceInfos: [
                .init(currency: "CNY", totalBalance: 110, grantedBalance: 10, toppedUpBalance: 100),
                .init(currency: "USD", totalBalance: dollars, grantedBalance: 0, toppedUpBalance: dollars),
            ])
            balance.succeed(usage.toSnapshot(), now: origin)
        }
        #expect(balance.lastActivityAt == origin)
        #expect(balance.menuBarValue == "¥110.00")
        #expect(balance.effectiveHeadline?.subtitle == "API balance available")
    }

    @Test func headlineMetricAndQuotaItemDeriveNumericValuesAndAvailability() {
        let derived = HeadlineMetric(title: "Remaining", remainingPercent: 82)
        #expect(derived.numericValue == 82)
        #expect(derived.isAvailable)
        let explicit = HeadlineMetric(title: "Balance (USD)", remainingPercent: nil, numericValue: 10.5)
        #expect(explicit.numericValue == 10.5)
        #expect(explicit.isAvailable)
        #expect(!HeadlineMetric(title: "Quota", remainingPercent: nil).isAvailable)
        #expect(!HeadlineMetric(title: "Quota", remainingPercent: 50, isAvailable: false).isAvailable)
        #expect(QuotaItem(id: "a", title: "A", remainingPercent: 40).numericValue == 40)
        #expect(QuotaItem(id: "b", title: "B", remainingPercent: nil, numericValue: 9.25).numericValue == 9.25)
    }
}
