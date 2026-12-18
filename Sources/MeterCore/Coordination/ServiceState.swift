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

    public var effectiveHeadline: HeadlineMetric? {
        if let snapshot,
           let activeFocus,
           let focused = UsageActivityTracker.makeActiveHeadline(
               from: snapshot,
               focus: activeFocus
           ) {
            return focused
        }
        return snapshot?.headline
    }

    public var isRecentlyActive: Bool { lastActivityAt != nil }

    public var menuBarValue: String {
        guard let headline = effectiveHeadline, headline.isAvailable else { return "—" }
        return headline.valueDisplay
    }

    public var quotaDescription: String {
        guard let headline = effectiveHeadline else { return "Usage unavailable" }
        return "\(headline.title) · \(headline.valueDisplay)"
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
                  UsageActivityTracker.makeActiveHeadline(
                      from: value,
                      focus: existing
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
