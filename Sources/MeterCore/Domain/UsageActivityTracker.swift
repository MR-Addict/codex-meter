import Foundation

/// A detected consumption event for a quota item, used as a temporary auto-focus target.
public struct UsageActivityChange: Equatable, Sendable {
    public let sectionID: String
    public let itemID: String
    public let detectedAt: Date

    public init(sectionID: String, itemID: String, detectedAt: Date) {
        self.sectionID = sectionID
        self.itemID = itemID
        self.detectedAt = detectedAt
    }

    public func isActive(
        at now: Date,
        timeout: TimeInterval = UsageActivityTracker.activeFocusTimeout
    ) -> Bool {
        now >= detectedAt && now.timeIntervalSince(detectedAt) < timeout
    }
}

/// Detects consumption between snapshots and builds an automatic, expiring focus headline.
///
/// Focus is derived purely from observed quota/balance decreases; there is no user-facing toggle.
public enum UsageActivityTracker {
    public static let activeFocusTimeout: TimeInterval = 15 * 60

    private struct ConsumptionDrop {
        let item: QuotaItem
        let sectionID: String
        let amount: Double
        let order: Int
    }

    /// Compares `current` against `previous` and returns the most relevant consumption event.
    ///
    /// A `nil` previous snapshot establishes the baseline and never reports activity. Increases
    /// (such as a quota reset or a balance top-up) are ignored.
    public static func detectConsumption(
        previous: UsageSnapshot?,
        current: UsageSnapshot,
        now: Date
    ) -> UsageActivityChange? {
        guard let previous else { return nil }

        var previousItemsByID: [String: QuotaItem] = [:]
        for section in previous.sections {
            for item in section.items where previousItemsByID[item.id] == nil {
                previousItemsByID[item.id] = item
            }
        }

        var drops: [ConsumptionDrop] = []
        var order = 0
        for section in current.sections {
            for item in section.items {
                defer { order += 1 }
                guard !item.isDisabled,
                      let currentValue = item.numericValue,
                      let previousItem = previousItemsByID[item.id],
                      let previousValue = previousItem.numericValue else {
                    continue
                }
                let drop = previousValue - currentValue
                guard drop > 1e-6 else { continue }
                drops.append(
                    ConsumptionDrop(
                        item: item,
                        sectionID: section.id,
                        amount: drop,
                        order: order
                    )
                )
            }
        }

        guard let selected = selectDrop(from: drops) else { return nil }
        return UsageActivityChange(
            sectionID: selected.sectionID,
            itemID: selected.item.id,
            detectedAt: now
        )
    }

    /// Builds a temporary focus headline for an active consumption event.
    public static func makeActiveHeadline(
        from snapshot: UsageSnapshot,
        focus: UsageActivityChange,
        now: Date,
        timeout: TimeInterval = UsageActivityTracker.activeFocusTimeout
    ) -> HeadlineMetric? {
        guard focus.isActive(at: now, timeout: timeout) else { return nil }
        guard let section = snapshot.sections.first(where: { $0.id == focus.sectionID }),
              let item = section.items.first(where: { $0.id == focus.itemID }),
              !item.isDisabled,
              item.remainingPercent != nil || item.numericValue != nil else {
            return nil
        }

        if let base = snapshot.headline,
           base.sectionID == focus.sectionID,
           base.itemID == focus.itemID,
           base.isAvailable {
            return HeadlineMetric(
                title: base.title,
                remainingPercent: base.remainingPercent,
                numericValue: base.numericValue,
                valueDisplay: base.valueDisplay,
                nearestResetAt: base.nearestResetAt,
                subtitle: base.subtitle,
                sectionID: base.sectionID,
                itemID: base.itemID,
                isAvailable: base.isAvailable,
                isActiveFocus: true
            )
        }

        return HeadlineMetric(
            title: combinedTitle(sectionTitle: section.title, itemTitle: item.title),
            remainingPercent: item.remainingPercent,
            numericValue: item.numericValue,
            valueDisplay: item.valueDisplay,
            nearestResetAt: item.resetPolicy.date,
            subtitle: item.resetPolicy == .unavailable ? item.resetPolicy.formattedText() : nil,
            sectionID: section.id,
            itemID: item.id,
            isActiveFocus: true
        )
    }

    // MARK: - Selection

    private static func selectDrop(from drops: [ConsumptionDrop]) -> ConsumptionDrop? {
        if let exhaustedWeekly = best(
            in: drops.filter { $0.item.remainingPercent == 0 && matchesWeekly($0.item) }
        ) {
            return exhaustedWeekly
        }
        if let fiveHour = best(in: drops.filter { matchesFiveHour($0.item) }) {
            return fiveHour
        }
        return best(in: drops)
    }

    private static func best(in drops: [ConsumptionDrop]) -> ConsumptionDrop? {
        drops.min { lhs, rhs in
            if abs(lhs.amount - rhs.amount) > 1e-9 {
                return lhs.amount > rhs.amount
            }
            return lhs.order < rhs.order
        }
    }

    private static func matchesWeekly(_ item: QuotaItem) -> Bool {
        let haystack = "\(item.title) \(item.id)".lowercased()
        return haystack.contains("weekly") || haystack.contains("week")
    }

    private static func matchesFiveHour(_ item: QuotaItem) -> Bool {
        let haystack = "\(item.title) \(item.id)".lowercased()
        return haystack.contains("5-hour")
            || haystack.contains("5 hour")
            || haystack.contains("5h")
    }

    // MARK: - Titles

    private static func combinedTitle(sectionTitle: String?, itemTitle: String) -> String {
        guard let raw = sectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return itemTitle
        }
        let groupLower = raw.lowercased()
        let itemLower = itemTitle.lowercased()
        if groupLower == itemLower
            || itemLower.hasPrefix(groupLower + " ")
            || itemLower.hasPrefix(groupLower + "·")
            || itemLower.hasPrefix(groupLower + "-") {
            return itemTitle
        }
        return "\(raw) · \(itemTitle)"
    }
}
