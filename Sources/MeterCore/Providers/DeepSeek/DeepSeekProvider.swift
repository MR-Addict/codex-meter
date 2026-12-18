import Foundation

public extension ServiceID {
    static let deepseek = ServiceID("deepseek")
}

public extension ServiceDescriptor {
    static let deepseek = ServiceDescriptor(
        id: .deepseek,
        name: "DeepSeek",
        shortName: "DeepSeek",
        defaultSubtitle: "DeepSeek API balance",
        docsURL: URL(string: "https://platform.deepseek.com/api_keys")!,
        loginCommand: nil,
        executableName: "",
        headlinePolicy: .balance,
        requirementLabel: "DeepSeek API key"
    )
}

/// DeepSeek balance provider backed by `GET https://api.deepseek.com/user/balance`.
@MainActor public final class DeepSeekProvider: UsageProvider {
    public static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!

    public let descriptor = ServiceDescriptor.deepseek
    public let configSpec = ProviderConfigSpec(
        executablePathKey: nil,
        apiKeyConfig: APIKeyConfig(
            defaultsKey: "deepseekAPIKey",
            envVarName: "DEEPSEEK_API_KEY",
            placeholder: "sk-...",
            helpText: "Saved in local app settings"
        )
    )

    private let configStore: any ProviderConfigStore
    private let environment: @Sendable () -> [String: String]
    private let fetchData: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let timeout: TimeInterval
    private let now: () -> Date

    public init(
        configStore: any ProviderConfigStore = UserDefaultsConfigStore(),
        environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        fetchData: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(for: $0)
        },
        timeout: TimeInterval = 15,
        now: @escaping () -> Date = Date.init
    ) {
        self.configStore = configStore
        self.environment = environment
        self.fetchData = fetchData
        self.timeout = timeout
        self.now = now
    }

    private var apiKeyConfig: APIKeyConfig? {
        configSpec.apiKeyConfig
    }

    public func detect() -> DetectionStatus {
        if storedAPIKey() != nil {
            return .detected(source: "API Key (Settings)")
        }
        if environmentAPIKey() != nil {
            return .detected(source: apiKeyConfig?.envVarName ?? "DEEPSEEK_API_KEY")
        }
        return .notFound
    }

    public func fetchUsage() async throws -> UsageSnapshot {
        try Task.checkCancellation()

        let envVarName = apiKeyConfig?.envVarName ?? "DEEPSEEK_API_KEY"
        guard let apiKey = storedAPIKey() ?? environmentAPIKey() else {
            throw ProviderError.missingAPIKey(
                serviceName: descriptor.name,
                envVarName: envVarName
            )
        }

        var request = URLRequest(url: Self.balanceURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await fetchData(request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.malformed(serviceName: descriptor.name)
            }

            switch http.statusCode {
            case 200...299:
                let usage = try DeepSeekUsage.decode(data)
                return usage.toSnapshot(fetchedAt: now())
            case 401, 403:
                throw ProviderError.invalidAPIKey(serviceName: descriptor.name)
            case 402:
                throw ProviderError.serviceUnavailable(
                    serviceName: descriptor.name,
                    detail: "DeepSeek account balance unavailable or billing issue."
                )
            case 429:
                throw ProviderError.serviceUnavailable(
                    serviceName: descriptor.name,
                    detail: "DeepSeek API rate limited. Retrying shortly."
                )
            default:
                throw ProviderError.serviceUnavailable(
                    serviceName: descriptor.name,
                    detail: "DeepSeek API returned an unexpected response (HTTP \(http.statusCode))."
                )
            }
        } catch let error as ProviderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw ProviderError.timeout(serviceName: descriptor.name)
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch is URLError {
            throw ProviderError.serviceUnavailable(
                serviceName: descriptor.name,
                detail: "Could not reach DeepSeek API. Check your connection and refresh."
            )
        } catch {
            throw ProviderError.serviceUnavailable(serviceName: descriptor.name)
        }
    }

    public func shutdown() {}

    public func resetClient() {}

    // MARK: - API Key Resolution

    private func storedAPIKey() -> String? {
        let key = apiKeyConfig?.defaultsKey ?? "deepseekAPIKey"
        return normalized(configStore.string(forKey: key))
    }

    private func environmentAPIKey() -> String? {
        let envVarName = apiKeyConfig?.envVarName ?? "DEEPSEEK_API_KEY"
        return normalized(environment()[envVarName])
    }

    private func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
