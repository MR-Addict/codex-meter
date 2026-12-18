import Foundation
import Combine

/// Per-service snapshot and fetch lifecycle state.
@MainActor public final class ServiceState: ObservableObject {
    public let descriptor: ServiceDescriptor
    @Published public private(set) var snapshot: UsageSnapshot?
    @Published public private(set) var lastSuccess: Date?
    @Published public private(set) var error: String?
    @Published public private(set) var failure: ProviderError?
    @Published public private(set) var refreshing = false
    @Published public private(set) var retryAt: Date?
    @Published public private(set) var activeFocus: UsageActivityChange?
    @Published public private(set) var lastActivityAt: Date?

    public init(descriptor: ServiceDescriptor) {
        self.descriptor = descriptor
    }

    public var isStale: Bool {
        error != nil && snapshot != nil
    }

    public func effectiveHeadline(
        now: Date = Date(),
        timeout: TimeInterval = UsageActivityTracker.activeFocusTimeout
    ) -> HeadlineMetric? {
        if let snapshot,
           let activeFocus,
           let focused = UsageActivityTracker.makeActiveHeadline(
               from: snapshot,
               focus: activeFocus,
               now: now,
               timeout: timeout
           ) {
            return focused
        }
        return snapshot?.headline
    }

    public func isRecentlyActive(
        now: Date = Date(),
        timeout: TimeInterval = UsageActivityTracker.activeFocusTimeout
    ) -> Bool {
        guard let lastActivityAt else { return false }
        return now >= lastActivityAt && now.timeIntervalSince(lastActivityAt) < timeout
    }

    public func menuBarValue(now: Date = Date()) -> String {
        guard let headline = effectiveHeadline(now: now), headline.isAvailable else { return "—" }
        return headline.valueDisplay
    }

    public var menuBarValue: String {
        menuBarValue(now: Date())
    }

    public func quotaDescription(now: Date = Date()) -> String {
        guard let headline = effectiveHeadline(now: now) else { return "Usage unavailable" }
        return "\(headline.title) · \(headline.valueDisplay)"
    }

    public var quotaDescription: String {
        quotaDescription(now: Date())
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
        if let change = UsageActivityTracker.detectConsumption(
            previous: snapshot,
            current: value,
            now: now
        ) {
            activeFocus = change
            lastActivityAt = change.detectedAt
        } else if let existing = activeFocus,
                  !existing.isActive(at: now)
                    || UsageActivityTracker.makeActiveHeadline(
                        from: value,
                        focus: existing,
                        now: now
                    ) == nil {
            activeFocus = nil
        }

        snapshot = value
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
