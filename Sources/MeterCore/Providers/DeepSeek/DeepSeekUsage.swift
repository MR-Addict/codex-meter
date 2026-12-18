import Foundation

/// Parsed DeepSeek account balance payload from `GET /user/balance`.
public struct DeepSeekUsage: Equatable, Sendable {
    public struct BalanceInfo: Equatable, Sendable {
        public let currency: String
        public let totalBalance: Double
        public let grantedBalance: Double
        public let toppedUpBalance: Double

        public init(
            currency: String,
            totalBalance: Double,
            grantedBalance: Double,
            toppedUpBalance: Double
        ) {
            self.currency = currency
            self.totalBalance = totalBalance
            self.grantedBalance = grantedBalance
            self.toppedUpBalance = toppedUpBalance
        }

        public var formattedTotal: String {
            DeepSeekUsage.formatAmount(totalBalance, currency: currency)
        }

        public var formattedToppedUp: String {
            DeepSeekUsage.formatAmount(toppedUpBalance, currency: currency)
        }

        public var formattedGranted: String {
            DeepSeekUsage.formatAmount(grantedBalance, currency: currency)
        }
    }

    public let isAvailable: Bool
    public let balanceInfos: [BalanceInfo]

    public init(isAvailable: Bool, balanceInfos: [BalanceInfo]) {
        self.isAvailable = isAvailable
        self.balanceInfos = balanceInfos
    }

    /// Primary currency: first positive balance, preferring CNY when both CNY and USD are positive,
    /// falling back to the first reported entry when all balances are zero.
    public var primaryBalance: BalanceInfo? {
        let hasPositiveCNY = balanceInfos.contains {
            $0.currency.uppercased() == "CNY" && $0.totalBalance > 0
        }
        let hasPositiveUSD = balanceInfos.contains {
            $0.currency.uppercased() == "USD" && $0.totalBalance > 0
        }
        if hasPositiveCNY, hasPositiveUSD,
           let cny = balanceInfos.first(where: { $0.currency.uppercased() == "CNY" && $0.totalBalance > 0 }) {
            return cny
        }
        return balanceInfos.first(where: { $0.totalBalance > 0 }) ?? balanceInfos.first
    }

    public static func formatAmount(_ amount: Double, currency: String) -> String {
        let formatted = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            amount
        )
        switch currency.uppercased() {
        case "CNY":
            return "¥\(formatted)"
        case "USD":
            return "$\(formatted)"
        default:
            return "\(formatted) \(currency)"
        }
    }

    public func toSnapshot(fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let primary = primaryBalance else {
            return UsageSnapshot(
                serviceID: .deepseek,
                fetchedAt: fetchedAt,
                headline: nil,
                sections: [],
                badges: isAvailable ? [] : [
                    UsageBadge(
                        id: "deepseek-balance-warning",
                        symbol: "exclamationmark.triangle",
                        text: "Insufficient balance"
                    ),
                ]
            )
        }

        let primaryCurrency = primary.currency.lowercased()
        let primarySectionID = "deepseek-balance-\(primaryCurrency)"
        let headline = HeadlineMetric(
            title: "Balance (\(primary.currency))",
            remainingPercent: nil,
            numericValue: primary.totalBalance,
            valueDisplay: primary.formattedTotal,
            subtitle: isAvailable ? "API balance available" : "Insufficient balance",
            sectionID: primarySectionID,
            itemID: "deepseek-\(primaryCurrency)-total"
        )

        var sections: [QuotaSection] = [
            QuotaSection(
                id: primarySectionID,
                title: "Balance (\(primary.currency))",
                items: items(for: primary),
                isCollapsible: false,
                isExpandedByDefault: true
            ),
        ]

        var additionalInfos = balanceInfos
        if let primaryIndex = additionalInfos.firstIndex(of: primary) {
            additionalInfos.remove(at: primaryIndex)
        }
        for info in additionalInfos {
            let currency = info.currency.lowercased()
            sections.append(
                QuotaSection(
                    id: "deepseek-balance-\(currency)",
                    title: "Balance (\(info.currency))",
                    items: items(for: info),
                    isCollapsible: true,
                    isExpandedByDefault: false
                )
            )
        }

        var badges: [UsageBadge] = []
        if !isAvailable {
            badges.append(
                UsageBadge(
                    id: "deepseek-balance-warning",
                    symbol: "exclamationmark.triangle",
                    text: "Insufficient balance"
                )
            )
        }

        return UsageSnapshot(
            serviceID: .deepseek,
            fetchedAt: fetchedAt,
            headline: headline,
            sections: sections,
            badges: badges
        )
    }

    private func items(for info: BalanceInfo) -> [QuotaItem] {
        let currency = info.currency.lowercased()
        return [
            QuotaItem(
                id: "deepseek-\(currency)-total",
                title: "Total balance",
                remainingPercent: nil,
                numericValue: info.totalBalance,
                valueDisplay: info.formattedTotal
            ),
            QuotaItem(
                id: "deepseek-\(currency)-topped-up",
                title: "Topped-up",
                remainingPercent: nil,
                numericValue: nil,
                valueDisplay: info.formattedToppedUp
            ),
            QuotaItem(
                id: "deepseek-\(currency)-granted",
                title: "Granted",
                remainingPercent: nil,
                numericValue: nil,
                valueDisplay: info.formattedGranted
            ),
        ]
    }

    // MARK: - Decoding

    public static func decode(_ data: Data) throws -> DeepSeekUsage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawInfos = root["balance_infos"] as? [[String: Any]] else {
            throw ProviderError.malformed(serviceName: ServiceDescriptor.deepseek.name)
        }

        let isAvailable = (root["is_available"] as? Bool) ?? false
        var infos: [BalanceInfo] = []
        for raw in rawInfos {
            guard let currency = (raw["currency"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !currency.isEmpty else {
                continue
            }
            let total = JSONParsing.doubleValue(raw["total_balance"]) ?? 0
            let granted = JSONParsing.doubleValue(raw["granted_balance"]) ?? 0
            let toppedUp = JSONParsing.doubleValue(raw["topped_up_balance"]) ?? 0
            infos.append(
                BalanceInfo(
                    currency: currency,
                    totalBalance: total,
                    grantedBalance: granted,
                    toppedUpBalance: toppedUp
                )
            )
        }

        guard !infos.isEmpty else {
            throw ProviderError.malformed(serviceName: ServiceDescriptor.deepseek.name)
        }
        return DeepSeekUsage(isAvailable: isAvailable, balanceInfos: infos)
    }
}
