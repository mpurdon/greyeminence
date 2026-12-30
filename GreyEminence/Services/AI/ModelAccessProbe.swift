import Foundation

/// Whether an AWS account can invoke a model, found by invoking it.
///
/// Reading the profile isn't enough: credentials can load perfectly and still
/// belong to a role that may not touch the model, or point at a region that
/// doesn't carry it. Listing such a profile as a choice only moves the
/// failure to the first real request.
enum ModelAccess: Equatable, Sendable {
    case callable
    /// Won't work until something outside this app changes.
    case unavailable(String)
    /// The check itself didn't get an answer: offline, throttled, an error
    /// that isn't about access. Not grounds for hiding the account.
    case unknown(String)

    var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }

    /// Why it can't be used, or why that isn't known. Nil when callable.
    var reason: String? {
        switch self {
        case .callable: nil
        case .unavailable(let reason), .unknown(let reason): reason
        }
    }

    /// Read a Bedrock HTTP answer as an access verdict.
    static func classify(status: Int, body: String, region: String) -> ModelAccess {
        let text = body.lowercased()
        switch status {
        case 200...299:
            return .callable
        case 401, 403:
            // Rejected keys and a refused action share a status code, but one
            // is fixed by signing in and the other isn't.
            if text.contains("security token") || text.contains("expired") {
                return .unavailable("sign-in expired")
            }
            if text.contains("service control policy") {
                return .unavailable("blocked by an organization policy")
            }
            return .unavailable("role isn't allowed to call it")
        case 400 where text.contains("model identifier is invalid"):
            return .unavailable("not offered in \(region)")
        case 400 where text.contains("on-demand throughput"):
            return .unavailable("needs an inference profile")
        case 404:
            return .unavailable("model not enabled")
        case 429:
            return .unknown("rate limited")
        default:
            // Bedrock's own words: a model that refuses the app's request
            // settings is reachable, and only the message says what's wrong.
            let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            let message = json.flatMap { $0["message"] as? String }
            return .unknown(message.map { "\($0.prefix(140))" } ?? "HTTP \(status)")
        }
    }

    static func classify(_ error: Error) -> ModelAccess {
        guard let error = error as? AWSCredentialError else {
            return .unknown(error.localizedDescription)
        }
        return switch error {
        case .ssoTokenExpired: .unavailable("sign-in expired")
        case .ssoTokenNotFound: .unavailable("not signed in")
        case .ssoFetchFailed: .unknown("sign-in check failed")
        case .profileNotFound, .missingCredentials, .credentialsFileNotFound, .configFileNotFound:
            .unavailable("no credentials")
        case .credentialProcessBlocked, .credentialProcessFailed:
            .unavailable("credential helper failed")
        }
    }
}

/// The smallest real request for one model.
struct ModelAccessProbe: Sendable {
    /// Identifies what is being asked, so answers for one model are never
    /// shown against another.
    let key: String
    let modelName: String
    let modelID: @Sendable (ResolvedAIAccount) -> String
    /// Takes the thinking mode, which embedding models have no use for.
    let body: @Sendable (ThinkingMode) throws -> Data

    /// Nil for a method that doesn't run on AWS.
    static func embedding(_ provider: EmbeddingProvider) -> ModelAccessProbe? {
        let foundation: @Sendable (String) -> String
        let body: @Sendable (ThinkingMode) throws -> Data
        switch provider {
        case .titan:
            foundation = { _ in TitanEmbeddingService.modelID }
            body = { _ in try JSONSerialization.data(withJSONObject: ["inputText": "test"]) }
        case .cohere, .cohereV4:
            let model: CohereEmbeddingService.Model = provider == .cohere ? .englishV3 : .v4
            foundation = { model.invocationID(region: $0) }
            body = { _ in try CohereEmbeddingService.requestBody(model: model, texts: ["test"], purpose: .query) }
        case .nlEmbedding, .voyage:
            return nil
        }
        let arn = UserDefaults.standard.string(forKey: BedrockEmbeddingAccount.arnKey(for: provider)) ?? ""
        return ModelAccessProbe(
            key: "\(provider.rawValue)|\(arn)",
            modelName: provider.shortLabel,
            modelID: { BedrockEmbeddingAccount.modelID(for: provider, foundation: foundation($0.region)) },
            body: body
        )
    }

    static func mainModel(_ model: String) -> ModelAccessProbe {
        claude(key: "main|\(model)", name: model) { account in
            AIClientFactory.resolveBedrockModel(for: model, useInferenceProfiles: account.isMaster)
        }
    }

    /// Resolved per account, because which model frame analysis ends up on
    /// depends on the account's inference profiles.
    static func frameAnalysis(preferred: String) -> ModelAccessProbe {
        let main = AIModelCatalog.mainModel
        let name = preferred.isEmpty ? main : AIModelCatalog.canonical(preferred)
        return claude(key: "frames|\(preferred)|\(main)", name: name) { account in
            let model = AIClientFactory.frameAnalysisChoice(provider: .bedrock, account: account).model
            return AIClientFactory.resolveBedrockModel(for: model, useInferenceProfiles: account.isMaster)
        }
    }

    private static func claude(
        key: String,
        name: String,
        modelID: @escaping @Sendable (ResolvedAIAccount) -> String
    ) -> ModelAccessProbe {
        ModelAccessProbe(key: key, modelName: name, modelID: modelID) { mode in
            try JSONEncoder().encode(ClaudeBody(thinking: mode.thinking, output_config: mode.outputConfig))
        }
    }

    private struct ClaudeBody: Encodable {
        struct Message: Encodable {
            let role = "user"
            let content = "Hi"
        }

        let anthropic_version = "bedrock-2023-05-31"
        let max_tokens = 1
        let messages = [Message()]
        let thinking: ThinkingConfig?
        let output_config: OutputConfig?
    }

    /// Deliberately not routed through `BedrockEmbeddingTransport`: its retries
    /// and shared throttle gate would let a check of an unused account pause
    /// indexing on the one in use.
    func check(_ account: ResolvedAIAccount) async -> ModelAccess {
        do {
            let credentials = try await AWSCredentialLoader.loadCredentials(profile: account.profile)
            let model = modelID(account)
            // Keyed as `BedrockAPIClient` keys it, so what a check learns
            // spares the first real request the same rejection.
            return try await ThinkingNegotiator.run(
                model: "bedrock:\(account.region):\(model)",
                rejection: { error in
                    guard case BedrockAPIError.httpError(400, let body) = error else { return nil }
                    return body
                },
                attempt: { mode in
                    try await send(body(mode), to: model, account: account, credentials: credentials)
                }
            )
        } catch BedrockAPIError.httpError(let status, let body) {
            return ModelAccess.classify(status: status, body: body, region: account.region)
        } catch {
            return ModelAccess.classify(error)
        }
    }

    private func send(
        _ payload: Data,
        to model: String,
        account: ResolvedAIAccount,
        credentials: AWSCredentials
    ) async throws -> ModelAccess {
        let host = "bedrock-runtime.\(account.region).amazonaws.com"
        let path = "/model/\(AWSSigV4Signer.encodeSegment(model))/invoke"
        guard let url = URL(string: "https://\(host)\(path)") else { throw BedrockAPIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.timeoutInterval = 15
        request = AWSSigV4Signer(credentials: credentials, region: account.region)
            .sign(request: request, body: payload, host: host, path: path)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BedrockAPIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw BedrockAPIError.httpError(
                statusCode: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? ""
            )
        }
        return .callable
    }
}

/// Answers for one account list, filled in as each check returns.
@Observable
@MainActor
final class ModelAccessChecker {
    private(set) var results: [ResolvedAIAccount: ModelAccess] = [:]
    private(set) var isChecking = false
    private var probeKey: String?
    private var generation = 0

    private static let maxConcurrent = 6

    func access(for account: ResolvedAIAccount, probe: ModelAccessProbe) -> ModelAccess? {
        probeKey == probe.key ? results[account] : nil
    }

    /// Check whichever accounts have no answer yet; `force` asks all again.
    func check(_ accounts: [ResolvedAIAccount], with probe: ModelAccessProbe, force: Bool) async {
        generation += 1
        let current = generation
        if force || probeKey != probe.key {
            results = [:]
            probeKey = probe.key
        }
        let pending = Array(Set(accounts).filter { results[$0] == nil })
        isChecking = !pending.isEmpty
        guard !pending.isEmpty else { return }

        await withTaskGroup(of: (ResolvedAIAccount, ModelAccess).self) { group in
            var next = 0
            while next < min(Self.maxConcurrent, pending.count) {
                let account = pending[next]
                group.addTask { (account, await probe.check(account)) }
                next += 1
            }
            while let (account, access) = await group.next() {
                // A newer check owns the results now. A cancelled request
                // reports an error, which must not be recorded as an answer.
                guard current == generation, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                results[account] = access
                if next < pending.count {
                    let account = pending[next]
                    group.addTask { (account, await probe.check(account)) }
                    next += 1
                }
            }
        }
        if current == generation { isChecking = false }
    }
}
