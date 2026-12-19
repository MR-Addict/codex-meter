import Foundation

/// Declared by each service alongside its descriptor.
public enum HeadlinePolicy: Hashable, Sendable {
    case windows(preferredGroup: String)
    case allowances(finite: [String], fallback: String)
    case balance

    func select(_ candidates: [HeadlineCandidate]) -> HeadlineCandidate? {
        let eligible = candidates.filter {
            !$0.item.isDisabled && ($0.item.remainingPercent != nil || $0.item.numericValue != nil || $0.unlimited)
        }
        switch self {
        case .windows(let preferredGroup):
            guard let first = eligible.first(where: { $0.groupKey == preferredGroup }) ?? eligible.first else {
                return nil
            }
            let group = eligible.filter { $0.sectionID == first.sectionID }
            return group.min { $0.item.window.rawValue < $1.item.window.rawValue }
        case .allowances(let finite, let fallback):
            for key in finite {
                if let match = eligible.first(where: { $0.allowance == key && !$0.unlimited }) {
                    return match
                }
            }
            return eligible.first { $0.allowance == fallback }
        case .balance:
            return eligible.first {
                $0.item.numericValue != nil || $0.item.remainingPercent != nil
            }
        }
    }
}

public enum QuotaWindow: Int, Sendable {
    case fiveHour, weekly, other
}

struct HeadlineCandidate {
    let item: QuotaItem
    let sectionID: String
    var groupKey: String?
    var groupTitle: String?
    var allowance: String?
    var unlimited = false

    var metric: HeadlineMetric {
        HeadlineMetric(
            title: [groupTitle, item.title].compactMap { $0 }.joined(separator: " · "),
            remainingPercent: unlimited ? 100 : item.remainingPercent,
            numericValue: item.numericValue,
            valueDisplay: item.valueDisplay,
            nearestResetAt: item.resetPolicy.date,
            subtitle: item.resetPolicy == .unavailable ? item.resetPolicy.formattedText() : nil,
            sectionID: sectionID,
            itemID: item.id
        )
    }
}
