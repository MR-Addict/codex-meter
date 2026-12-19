import Foundation
import Combine

/// Per-service snapshot and fetch lifecycle state.
@MainActor public final class ServiceState: ObservableObject {
    public let descriptor: ServiceDescriptor
    @Published public private(set) var snapshot: UsageSnapshot?
    @Published public private(set) var lastSuccess: Date?
    public private(set) var nextReset: Date?
    @Published public private(set) var error: String?
    @Published public private(set) var failure: ProviderError?
    @Published public private(set) var refreshing = false
    @Published public private(set) var retryAt: Date?
    private var activeGroupID: String?
    @Published public private(set) var lastActivityAt: Date?

    public init(descriptor: ServiceDescriptor) {
        self.descriptor = descriptor
    }

    public var isStale: Bool {
        error != nil && snapshot != nil
    }

    public var effectiveHeadline: HeadlineMetric? {
        guard let activeGroupID, let snapshot,
              activeGroupID != snapshot.headline?.sectionID,
              let group = snapshot.sections.first(where: { $0.id == activeGroupID }),
              let item = group.summaryItem else { return snapshot?.headline }
        return HeadlineCandidate(item: item, sectionID: group.id, groupTitle: group.title).metric
    }

    public func isRecentlyActive(at now: Date) -> Bool {
        guard let lastActivityAt else { return false }
        return now.timeIntervalSince(lastActivityAt) < 5 * 60
    }

    public var exhaustedWeekly: QuotaItem? {
        guard let sectionID = effectiveHeadline?.sectionID else { return nil }
        return snapshot?.sections.first { $0.id == sectionID }?.exhaustedWeekly
    }

    public var menuBarValue: String {
        guard let headline = effectiveHeadline, headline.isAvailable else { return "—" }
        return headline.valueDisplay + (exhaustedWeekly == nil ? "" : " ⚠︎")
    }

    public var quotaDescription: String {
        guard let headline = effectiveHeadline else { return "Usage unavailable" }
        let warning = exhaustedWeekly == nil ? "" : " · Weekly limit reached"
        return "\(headline.title) · \(headline.valueDisplay)" + warning
    }

    public var title: String {
        "\(descriptor.name) \(menuBarValue)\(isStale ? " ⚠︎" : "")"
    }

    public func begin() -> Bool {
        guard !refreshing else { return false }
        refreshing = true
        retryAt = nil
        return true
    }

    public func cancelRefresh() {
        refreshing = false
    }

    public func clearRetry() {
        retryAt = nil
    }

    public func succeed(_ value: UsageSnapshot, now: Date = Date()) {
        if let section = UsageActivityTracker.consumedSection(previous: snapshot, current: value) {
            lastActivityAt = now
            if descriptor.id == .antigravity { activeGroupID = section }
        } else if let activeGroupID, !value.sections.contains(where: { $0.id == activeGroupID && $0.summaryItem != nil }) {
            self.activeGroupID = nil
        }

        snapshot = value
        nextReset = value.sections.flatMap(\.items).compactMap { item in
            item.isDisabled ? nil : item.resetPolicy.date
        }.filter { $0 > now }.min()
        lastSuccess = now
        error = nil
        failure = nil
        retryAt = nil
        refreshing = false
    }

    public func fail(_ failure: Error, retryAt: Date? = nil) {
        self.failure = failure as? ProviderError
        self.error = failure.localizedDescription
        self.retryAt = retryAt
        refreshing = false
    }
}
