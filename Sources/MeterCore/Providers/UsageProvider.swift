import Foundation

/// Optional supplemental file configuration exposed in Settings (e.g., Antigravity's statusLine JSON).
public struct SupplementalFileConfig: Equatable, Sendable {
    public let defaultsKey: String
    public let buttonTitle: String
    public let clearButtonTitle: String
    public let panelTitle: String
    public let defaultRelativeDirectory: String?
    public let unreadableErrorMessage: String

    public init(
        defaultsKey: String,
        buttonTitle: String,
        clearButtonTitle: String,
        panelTitle: String,
        defaultRelativeDirectory: String? = nil,
        unreadableErrorMessage: String
    ) {
        self.defaultsKey = defaultsKey
        self.buttonTitle = buttonTitle
        self.clearButtonTitle = clearButtonTitle
        self.panelTitle = panelTitle
        self.defaultRelativeDirectory = defaultRelativeDirectory
        self.unreadableErrorMessage = unreadableErrorMessage
    }
}

/// Optional API key configuration exposed in Settings (e.g., DeepSeek).
public struct APIKeyConfig: Equatable, Sendable {
    public let defaultsKey: String
    public let envVarName: String
    public let placeholder: String
    public let helpText: String

    public init(
        defaultsKey: String,
        envVarName: String,
        placeholder: String,
        helpText: String
    ) {
        self.defaultsKey = defaultsKey
        self.envVarName = envVarName
        self.placeholder = placeholder
        self.helpText = helpText
    }
}

/// Declarative configuration schema for a provider.
public struct ProviderConfigSpec: Equatable, Sendable {
    public let executablePathKey: String?
    public let supplementalFile: SupplementalFileConfig?
    public let apiKeyConfig: APIKeyConfig?

    public init(
        executablePathKey: String?,
        supplementalFile: SupplementalFileConfig? = nil,
        apiKeyConfig: APIKeyConfig? = nil
    ) {
        self.executablePathKey = executablePathKey
        self.supplementalFile = supplementalFile
        self.apiKeyConfig = apiKeyConfig
    }
}

/// Pluggable AI service provider contract.
@MainActor public protocol UsageProvider: AnyObject {
    var descriptor: ServiceDescriptor { get }
    var configSpec: ProviderConfigSpec { get }
    func detect() -> DetectionStatus
    func fetchUsage() async throws -> UsageSnapshot
    func shutdown()
    func resetClient()
}
