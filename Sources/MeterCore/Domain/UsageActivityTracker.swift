import Foundation

enum UsageActivityTracker {
    /// Consumption identifies the service and group. The group's display policy chooses the metric.
    static func consumedSection(previous: UsageSnapshot?, current: UsageSnapshot) -> String? {
        guard let previous else { return nil }
        var best: (section: String, window: QuotaWindow, drop: Double)?
        for section in current.sections {
            guard let old = previous.sections.first(where: { $0.id == section.id }) else { continue }
            for item in section.items where !item.isDisabled {
                guard let value = item.numericValue,
                      let prior = old.items.first(where: { $0.id == item.id && !$0.isDisabled && $0.window == item.window }),
                      let baseline = prior.numericValue else { continue }
                let drop = baseline - value
                guard drop > 1e-6 else { continue }
                if let best {
                    if best.window.rawValue < item.window.rawValue { continue }
                    if best.window == item.window && best.drop >= drop { continue }
                }
                best = (section.id, item.window, drop)
            }
        }
        return best?.section
    }
}
