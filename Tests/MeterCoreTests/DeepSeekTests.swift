import Foundation
import Testing
@testable import MeterCore

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(request)
    }
}

private func httpResponse(
    status: Int,
    url: URL = URL(string: "https://api.deepseek.com/user/balance")!
) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
    )!
}

struct DeepSeekUsageTests {
    let origin = Date(timeIntervalSince1970: 1_764_000_000)

    private let mixedJSON = """
    {
      "is_available": true,
      "balance_infos": [
        {
          "currency": "USD",
          "total_balance": "5.00",
          "granted_balance": "1.00",
          "topped_up_balance": "4.00"
        },
        {
          "currency": "CNY",
          "total_balance": "110.00",
          "granted_balance": "10.00",
          "topped_up_balance": "100.00"
        }
      ]
    }
    """

    @Test func descriptorAndPolicyMetadata() {
        #expect(ServiceID.deepseek == ServiceID("deepseek"))
        let descriptor = ServiceDescriptor.deepseek
        #expect(descriptor.id == .deepseek)
        #expect(descriptor.name == "DeepSeek")
        #expect(descriptor.shortName == "DeepSeek")
        #expect(descriptor.defaultSubtitle == "DeepSeek API balance")
        #expect(descriptor.docsURL.absoluteString == "https://platform.deepseek.com/api_keys")
        #expect(descriptor.loginCommand == nil)
        #expect(descriptor.executableName == "")
        #expect(descriptor.headlinePolicy == .balance)
        #expect(descriptor.requirementLabel == "DeepSeek API key")
    }

    @Test func decodesBalanceInfosAndPrefersCNYWhenBothCNYAndUSDPositive() throws {
        let usage = try DeepSeekUsage.decode(Data(mixedJSON.utf8))
        #expect(usage.isAvailable)
        #expect(usage.balanceInfos.count == 2)
        #expect(usage.balanceInfos[0].currency == "USD")
        #expect(usage.balanceInfos[0].totalBalance == 5)
        #expect(usage.balanceInfos[0].toppedUpBalance == 4)
        #expect(usage.balanceInfos[0].grantedBalance == 1)
        #expect(usage.balanceInfos[1].currency == "CNY")
        #expect(usage.balanceInfos[1].totalBalance == 110)
        #expect(usage.primaryBalance?.currency == "CNY")
    }

    @Test func primaryCurrencySelectionFallsBackToFirstPositiveThenFirstEntry() throws {
        let usdOnly = """
        {"is_available": true, "balance_infos": [
          {"currency":"CNY","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"},
          {"currency":"USD","total_balance":"3.50","granted_balance":"0.00","topped_up_balance":"3.50"}
        ]}
        """
        #expect(try DeepSeekUsage.decode(Data(usdOnly.utf8)).primaryBalance?.currency == "USD")

        let firstPositive = """
        {"is_available": true, "balance_infos": [
          {"currency":"EUR","total_balance":"2.25","granted_balance":"0.00","topped_up_balance":"2.25"},
          {"currency":"USD","total_balance":"9.00","granted_balance":"0.00","topped_up_balance":"9.00"}
        ]}
        """
        #expect(try DeepSeekUsage.decode(Data(firstPositive.utf8)).primaryBalance?.currency == "EUR")

        let cnyWithoutUSD = """
        {"is_available": true, "balance_infos": [
          {"currency":"EUR","total_balance":"2.25","granted_balance":"0.00","topped_up_balance":"2.25"},
          {"currency":"CNY","total_balance":"9.00","granted_balance":"0.00","topped_up_balance":"9.00"}
        ]}
        """
        #expect(try DeepSeekUsage.decode(Data(cnyWithoutUSD.utf8)).primaryBalance?.currency == "EUR")

        let cnyWithZeroUSD = """
        {"is_available": true, "balance_infos": [
          {"currency":"EUR","total_balance":"2.25","granted_balance":"0.00","topped_up_balance":"2.25"},
          {"currency":"CNY","total_balance":"9.00","granted_balance":"0.00","topped_up_balance":"9.00"},
          {"currency":"USD","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"}
        ]}
        """
        #expect(try DeepSeekUsage.decode(Data(cnyWithZeroUSD.utf8)).primaryBalance?.currency == "EUR")

        let allZero = """
        {"is_available": false, "balance_infos": [
          {"currency":"USD","total_balance":0,"granted_balance":0,"topped_up_balance":0},
          {"currency":"CNY","total_balance":0,"granted_balance":0,"topped_up_balance":0}
        ]}
        """
        let zeroUsage = try DeepSeekUsage.decode(Data(allZero.utf8))
        #expect(zeroUsage.primaryBalance?.currency == "USD")
        #expect(!zeroUsage.isAvailable)
    }

    @Test func formatsCurrenciesCleanly() {
        #expect(DeepSeekUsage.formatAmount(10.00, currency: "CNY") == "¥10.00")
        #expect(DeepSeekUsage.formatAmount(10.00, currency: "USD") == "$10.00")
        #expect(DeepSeekUsage.formatAmount(10.00, currency: "EUR") == "10.00 EUR")
        #expect(DeepSeekUsage.formatAmount(0, currency: "usd") == "$0.00")
        #expect(DeepSeekUsage.formatAmount(12.346, currency: "JPY") == "12.35 JPY")

        let info = DeepSeekUsage.BalanceInfo(
            currency: "CNY",
            totalBalance: 10,
            grantedBalance: 2,
            toppedUpBalance: 8
        )
        #expect(info.formattedTotal == "¥10.00")
        #expect(info.formattedGranted == "¥2.00")
        #expect(info.formattedToppedUp == "¥8.00")
    }

    @Test func toSnapshotBuildsHeadlinePrimaryAndCollapsibleAdditionalSections() throws {
        let usage = try DeepSeekUsage.decode(Data(mixedJSON.utf8))
        let snapshot = usage.toSnapshot(fetchedAt: origin)
        #expect(snapshot.serviceID == .deepseek)
        #expect(snapshot.fetchedAt == origin)

        let headline = try #require(snapshot.headline)
        #expect(headline.title == "Balance (CNY)")
        #expect(headline.remainingPercent == nil)
        #expect(headline.numericValue == 110)
        #expect(headline.valueDisplay == "¥110.00")
        #expect(headline.subtitle == "API balance available")
        #expect(headline.nearestResetAt == nil)
        #expect(headline.sectionID == "deepseek-balance-cny")
        #expect(headline.itemID == "deepseek-cny-total")
        #expect(headline.isActiveFocus == false)
        #expect(headline.isAvailable)

        #expect(snapshot.sections.count == 2)
        let primary = snapshot.sections[0]
        #expect(primary.id == "deepseek-balance-cny")
        #expect(primary.title == "Balance (CNY)")
        #expect(!primary.isCollapsible)
        #expect(primary.isExpandedByDefault)
        #expect(primary.items.map(\.title) == ["Total balance", "Topped-up", "Granted"])
        #expect(primary.items.map(\.valueDisplay) == ["¥110.00", "¥100.00", "¥10.00"])
        #expect(primary.items.map(\.numericValue) == [110, nil, nil])
        #expect(primary.items.allSatisfy { $0.remainingPercent == nil })
        #expect(primary.items[0].numericValue == 110)

        let secondary = snapshot.sections[1]
        #expect(secondary.id == "deepseek-balance-usd")
        #expect(secondary.title == "Balance (USD)")
        #expect(secondary.isCollapsible)
        #expect(!secondary.isExpandedByDefault)
        #expect(secondary.items.map(\.title) == ["Total balance", "Topped-up", "Granted"])
        #expect(secondary.items.map(\.valueDisplay) == ["$5.00", "$4.00", "$1.00"])
        #expect(snapshot.badges.isEmpty)
    }

    @Test func unavailableBalanceAddsWarningBadgeAndSubtitle() throws {
        let json = """
        {"is_available": false, "balance_infos": [
          {"currency":"CNY","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"}
        ]}
        """
        let snapshot = try DeepSeekUsage.decode(Data(json.utf8)).toSnapshot(fetchedAt: origin)
        #expect(snapshot.headline?.subtitle == "Insufficient balance")
        #expect(snapshot.headline?.valueDisplay == "¥0.00")
        #expect(snapshot.headline?.numericValue == 0)
        #expect(snapshot.sections.count == 1)
        #expect(snapshot.badges.count == 1)
        #expect(snapshot.badges[0].symbol == "exclamationmark.triangle")
        #expect(!snapshot.badges[0].text.isEmpty)
    }

    @Test func headlinePolicyBalanceSelectsRequestedMetricCandidate() {
        let item = QuotaItem(
            id: "deepseek-usd-total",
            title: "Balance (USD)",
            remainingPercent: nil,
            numericValue: 10,
            valueDisplay: "$10.00"
        )
        let candidate = HeadlineCandidate(item: item, sectionID: "deepseek-balance-usd")
        let selected = HeadlinePolicy.balance.select([candidate])
        #expect(selected?.item.id == "deepseek-usd-total")
        let metric = selected?.metric
        #expect(metric?.title == "Balance (USD)")
        #expect(metric?.numericValue == 10)
        #expect(metric?.remainingPercent == nil)

        let disabledItem = QuotaItem(
            id: "disabled",
            title: "Disabled",
            remainingPercent: nil,
            numericValue: 10,
            isDisabled: true
        )
        #expect(HeadlinePolicy.balance.select([HeadlineCandidate(item: disabledItem, sectionID: "s")]) == nil)
    }

    @Test func rejectsMalformedPayloads() {
        for bad in [
            "",
            "not json",
            "[]",
            "{}",
            #"{"is_available":true}"#,
            #"{"is_available":true,"balance_infos":[]}"#,
            #"{"is_available":true,"balance_infos":[{"currency":""}]}"#,
        ] {
            do {
                _ = try DeepSeekUsage.decode(Data(bad.utf8))
                Issue.record("Expected malformed error for payload: \(bad)")
            } catch let error as ProviderError {
                #expect(error.category == .parse)
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }
}

struct DeepSeekProviderTests {
    let origin = Date(timeIntervalSince1970: 1_764_000_000)
    let successJSON = """
    {"is_available": true, "balance_infos": [
      {"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}
    ]}
    """

    @Test @MainActor func providerConfigSpecDescribesAPIKeySetup() {
        let provider = DeepSeekProvider(secretStore: InMemorySecretStore())
        #expect(provider.configSpec.executablePathKey == nil)
        #expect(provider.configSpec.supplementalFile == nil)
        #expect(provider.configSpec.apiKeyConfig == APIKeyConfig(
            secretKey: "deepseekAPIKey",
            envVarName: "DEEPSEEK_API_KEY",
            placeholder: "sk-...",
            helpText: "Stored securely in macOS Keychain"
        ))
    }

    @Test @MainActor func detectPrefersKeychainThenEnvironmentThenNotFound() {
        let keychain = InMemorySecretStore(secrets: ["deepseekAPIKey": "sk-keychain"])
        let both = DeepSeekProvider(
            secretStore: keychain,
            environment: { ["DEEPSEEK_API_KEY": "sk-env"] }
        )
        #expect(both.detect() == .detected(source: "API Key (Keychain)"))

        let envOnly = DeepSeekProvider(
            secretStore: InMemorySecretStore(),
            environment: { ["DEEPSEEK_API_KEY": "sk-env"] }
        )
        #expect(envOnly.detect() == .detected(source: "DEEPSEEK_API_KEY"))

        let blankStore = InMemorySecretStore(secrets: ["deepseekAPIKey": "   "])
        let envFallback = DeepSeekProvider(
            secretStore: blankStore,
            environment: { ["DEEPSEEK_API_KEY": "sk-env"] }
        )
        #expect(envFallback.detect() == .detected(source: "DEEPSEEK_API_KEY"))

        let none = DeepSeekProvider(
            secretStore: InMemorySecretStore(),
            environment: { [:] }
        )
        #expect(none.detect() == .notFound)
    }

    @Test @MainActor func fetchUsageSendsAuthorizedRequestAndDecodesSnapshot() async throws {
        let store = InMemorySecretStore(secrets: ["deepseekAPIKey": "sk-test"])
        let recorder = RequestRecorder()
        let data = Data(successJSON.utf8)
        let provider = DeepSeekProvider(
            secretStore: store,
            environment: { [:] },
            fetchData: { request in
                recorder.record(request)
                return (data, httpResponse(status: 200))
            },
            timeout: 12,
            now: { self.origin }
        )

        let snapshot = try await provider.fetchUsage()
        #expect(snapshot.serviceID == .deepseek)
        #expect(snapshot.fetchedAt == origin)
        #expect(snapshot.headline?.valueDisplay == "¥110.00")
        #expect(recorder.requests.count == 1)
        let request = try #require(recorder.requests.first)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/user/balance")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.timeoutInterval == 12)
        #expect(store.string(forKey: "deepseekAPIKey") == "sk-test")
    }

    @Test @MainActor func fetchUsageUsesEnvironmentKeyWhenKeychainEmpty() async throws {
        let recorder = RequestRecorder()
        let data = Data(successJSON.utf8)
        let provider = DeepSeekProvider(
            secretStore: InMemorySecretStore(),
            environment: { ["DEEPSEEK_API_KEY": "sk-env"] },
            fetchData: { request in
                recorder.record(request)
                return (data, httpResponse(status: 200))
            }
        )
        _ = try await provider.fetchUsage()
        #expect(recorder.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-env")
    }

    @Test @MainActor func missingAPIKeyThrowsSetupErrorWithRecovery() async {
        let recorder = RequestRecorder()
        let provider = DeepSeekProvider(
            secretStore: InMemorySecretStore(),
            environment: { [:] },
            fetchData: { request in
                recorder.record(request)
                return (Data(), httpResponse(status: 200))
            }
        )
        do {
            _ = try await provider.fetchUsage()
            Issue.record("Expected missingAPIKey error")
        } catch let error as ProviderError {
            #expect(error.category == .setup)
            #expect(error.title == "DeepSeek API key not set")
            #expect(error.symbol == "key")
            #expect(error.recovery == .configureAPIKey)
            #expect(error.message.contains("Settings"))
            #expect(error.message.contains("DEEPSEEK_API_KEY"))
            #expect(recorder.requests.isEmpty)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let factory = ProviderError.missingAPIKey(serviceName: "DeepSeek", envVarName: "DEEPSEEK_API_KEY")
        #expect(factory.category == .setup)
        #expect(factory.recovery == .configureAPIKey)
    }

    @Test @MainActor func mapsHTTPStatusCodesToProviderErrors() async {
        let store = InMemorySecretStore(secrets: ["deepseekAPIKey": "sk-test"])

        for status in [401, 403] {
            let provider = DeepSeekProvider(
                secretStore: store,
                environment: { [:] },
                fetchData: { _ in (Data(), httpResponse(status: status)) }
            )
            do {
                _ = try await provider.fetchUsage()
                Issue.record("Expected invalid API key error for HTTP \(status)")
            } catch let error as ProviderError {
                #expect(error.category == .auth)
                #expect(error.title == "Invalid API key")
                #expect(error.recovery == .configureAPIKey)
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }

        let cases: [(Int, String)] = [
            (402, "DeepSeek account balance unavailable or billing issue."),
            (429, "DeepSeek API rate limited. Retrying shortly."),
        ]
        for (status, detail) in cases {
            let provider = DeepSeekProvider(
                secretStore: store,
                environment: { [:] },
                fetchData: { _ in (Data(), httpResponse(status: status)) }
            )
            do {
                _ = try await provider.fetchUsage()
                Issue.record("Expected serviceUnavailable for HTTP \(status)")
            } catch let error as ProviderError {
                #expect(error.category == .connection)
                #expect(error.title == "Usage unavailable")
                #expect(error.message == detail)
                #expect(error.recovery == .retryOnly)
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }

        let invalidFactory = ProviderError.invalidAPIKey(serviceName: "DeepSeek", detail: "Custom detail")
        #expect(invalidFactory.category == .auth)
        #expect(invalidFactory.title == "Invalid API key")
        #expect(invalidFactory.message == "Custom detail")
        #expect(invalidFactory.recovery == .configureAPIKey)
    }

    @Test @MainActor func mapsTimeoutNetworkAndMalformedResponses() async {
        let store = InMemorySecretStore(secrets: ["deepseekAPIKey": "sk-test"])

        let timeoutProvider = DeepSeekProvider(
            secretStore: store,
            environment: { [:] },
            fetchData: { _ in throw URLError(.timedOut) }
        )
        do {
            _ = try await timeoutProvider.fetchUsage()
            Issue.record("Expected timeout")
        } catch let error as ProviderError {
            #expect(error == ProviderError.timeout(serviceName: "DeepSeek"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let networkProvider = DeepSeekProvider(
            secretStore: store,
            environment: { [:] },
            fetchData: { _ in throw URLError(.notConnectedToInternet) }
        )
        do {
            _ = try await networkProvider.fetchUsage()
            Issue.record("Expected network error")
        } catch let error as ProviderError {
            #expect(error.category == .connection)
            #expect(error.recovery == .retryOnly)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let malformedProvider = DeepSeekProvider(
            secretStore: store,
            environment: { [:] },
            fetchData: { _ in (Data("not-json".utf8), httpResponse(status: 200)) }
        )
        do {
            _ = try await malformedProvider.fetchUsage()
            Issue.record("Expected malformed error")
        } catch let error as ProviderError {
            #expect(error.category == .parse)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test @MainActor func defaultRegistryIncludesDeepSeekWithInjectedSecretStore() {
        let store = InMemorySecretStore(secrets: ["deepseekAPIKey": "sk-registry"])
        let registry = ServiceRegistry.defaultRegistry(
            configStore: InMemoryConfigStore(),
            secretStore: store
        )
        #expect(registry.providers.compactMap(\.descriptor.id) == [.codex, .antigravity, .copilot, .deepseek])
        #expect(registry.provider(for: .deepseek) is DeepSeekProvider)
        #expect(registry.provider(for: .deepseek)?.descriptor == .deepseek)
    }
}

struct SecretStoreTests {
    @Test func inMemorySecretStoreReadsWritesAndDeletes() throws {
        let store = InMemorySecretStore()
        #expect(store.string(forKey: "missing") == nil)
        try store.setString("secret-1", forKey: "key")
        #expect(store.string(forKey: "key") == "secret-1")
        try store.setString("secret-2", forKey: "key")
        #expect(store.string(forKey: "key") == "secret-2")
        try store.setString(nil, forKey: "key")
        #expect(store.string(forKey: "key") == nil)

        let seeded = InMemorySecretStore(secrets: ["a": "1", "b": "2"])
        #expect(seeded.string(forKey: "a") == "1")
        #expect(seeded.string(forKey: "b") == "2")
    }
}
