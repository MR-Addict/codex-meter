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
        previous: [ServiceID],
        activityByService: [ServiceID: Date],
        now: Date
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

        // Keep a busy tool in place while background refreshes arrive out of order.
        let recent = activityByService.filter { now.timeIntervalSince($0.value) < 30 * 60 }
        let retained = previous.filter { id in
            guard let date = recent[id] else { return false }
            return now.timeIntervalSince(date) < 3 * 60
        }
        let ranked = enabledServiceIDs.filter { recent[$0] != nil }.sorted {
            (recent[$0] ?? .distantPast) > (recent[$1] ?? .distantPast)
        }
        let autoSlots = slots.indices.filter { slots[$0] == .auto }
        var selected: [ServiceID] = []
        let idle = previous.sorted {
            (activityByService[$0] ?? .distantPast) > (activityByService[$1] ?? .distantPast)
        }
        for id in retained + ranked + idle + enabledServiceIDs {
            if selected.count == autoSlots.count { break }
            if enabledSet.contains(id), claimed.insert(id).inserted { selected.append(id) }
        }
        // Replacing one service must not move the other to the opposite side.
        for index in autoSlots where previous.indices.contains(index) {
            if let position = selected.firstIndex(of: previous[index]) {
                assignments[index] = selected.remove(at: position)
            }
        }
        for index in autoSlots where assignments[index] == nil && !selected.isEmpty {
            assignments[index] = selected.removeFirst()
        }

        return assignments.compactMap { $0 }
    }
}
