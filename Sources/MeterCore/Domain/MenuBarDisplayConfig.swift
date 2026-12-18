import Foundation

public enum MenuBarDisplayMode: String, Codable, Equatable, Sendable {
    case single
    case dual
}

public enum MenuBarSlotTarget: RawRepresentable, Equatable, Hashable, Sendable {
    case auto
    case service(ServiceID)

    public var rawValue: String {
        switch self {
        case .auto:
            return "auto"
        case .service(let id):
            return "service:\(id.rawValue)"
        }
    }

    public init?(rawValue: String) {
        if rawValue == "auto" {
            self = .auto
            return
        }
        let prefix = "service:"
        guard rawValue.hasPrefix(prefix) else { return nil }
        let id = String(rawValue.dropFirst(prefix.count))
        guard !id.isEmpty else { return nil }
        self = .service(ServiceID(id))
    }
}

public struct MenuBarDisplayConfig: Equatable, Sendable {
    public static let modeKey = "menuBarDisplayMode"
    public static let primarySlotKey = "menuBarPrimarySlot"
    public static let secondarySlotKey = "menuBarSecondarySlot"

    public var mode: MenuBarDisplayMode
    public var primarySlot: MenuBarSlotTarget
    public var secondarySlot: MenuBarSlotTarget

    public init(
        mode: MenuBarDisplayMode = .single,
        primarySlot: MenuBarSlotTarget = .auto,
        secondarySlot: MenuBarSlotTarget = .auto
    ) {
        self.mode = mode
        self.primarySlot = primarySlot
        self.secondarySlot = secondarySlot
    }

    public var usesAutoSlot: Bool {
        primarySlot == .auto || (mode == .dual && secondarySlot == .auto)
    }

    public var fixedServiceIDs: [ServiceID] {
        var ids: [ServiceID] = []
        if case .service(let id) = primarySlot, !ids.contains(id) {
            ids.append(id)
        }
        if mode == .dual, case .service(let id) = secondarySlot, !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    public static func load(from store: any ProviderConfigStore) -> MenuBarDisplayConfig {
        let mode = store.string(forKey: modeKey)
            .flatMap(MenuBarDisplayMode.init(rawValue:)) ?? .single
        let primary = store.string(forKey: primarySlotKey)
            .flatMap(MenuBarSlotTarget.init(rawValue:)) ?? .auto
        let secondary = store.string(forKey: secondarySlotKey)
            .flatMap(MenuBarSlotTarget.init(rawValue:)) ?? .auto
        return MenuBarDisplayConfig(mode: mode, primarySlot: primary, secondarySlot: secondary)
    }

    public func save(to store: any ProviderConfigStore) {
        store.setString(mode.rawValue, forKey: Self.modeKey)
        store.setString(primarySlot.rawValue, forKey: Self.primarySlotKey)
        store.setString(secondarySlot.rawValue, forKey: Self.secondarySlotKey)
    }
}

public enum MenuBarSlotResolver {
    public static func resolve(
        config: MenuBarDisplayConfig,
        enabledServiceIDs: [ServiceID],
        activeServiceID: ServiceID?,
        activityByService: [ServiceID: Date],
        now: Date,
        activeTimeout: TimeInterval = UsageActivityTracker.activeFocusTimeout
    ) -> [ServiceID] {
        let enabledSet = Set(enabledServiceIDs)
        let slots = config.mode == .dual
            ? [config.primarySlot, config.secondarySlot]
            : [config.primarySlot]
        var assignments = [ServiceID?](repeating: nil, count: slots.count)
        var claimed = Set<ServiceID>()

        // Fixed slots claim their services first.
        for (index, target) in slots.enumerated() {
            guard case .service(let id) = target,
                  enabledSet.contains(id),
                  claimed.insert(id).inserted else {
                continue
            }
            assignments[index] = id
        }

        // Active services sorted by most recent activity, with canonical order as tie-breaker.
        let activeCandidates = enabledServiceIDs
            .enumerated()
            .filter { _, id in
                guard !claimed.contains(id),
                      let date = activityByService[id] else { return false }
                return now >= date && now.timeIntervalSince(date) < activeTimeout
            }
            .sorted { lhs, rhs in
                let leftDate = activityByService[lhs.element]!
                let rightDate = activityByService[rhs.element]!
                if leftDate != rightDate { return leftDate > rightDate }
                if lhs.offset != rhs.offset { return lhs.offset < rhs.offset }
                return lhs.element.rawValue < rhs.element.rawValue
            }
            .map(\.element)

        for (index, target) in slots.enumerated() {
            guard target == .auto, assignments[index] == nil else { continue }

            if let active = activeCandidates.first(where: { !claimed.contains($0) }) {
                assignments[index] = active
                claimed.insert(active)
                continue
            }

            let fallback: ServiceID?
            if let activeServiceID,
               enabledSet.contains(activeServiceID),
               !claimed.contains(activeServiceID) {
                fallback = activeServiceID
            } else {
                fallback = enabledServiceIDs.first { !claimed.contains($0) }
            }

            if let fallback {
                assignments[index] = fallback
                claimed.insert(fallback)
            }
        }

        return assignments.compactMap { $0 }
    }
}
