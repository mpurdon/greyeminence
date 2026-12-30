import Foundation

/// Cohere Embed (English v3 or v4), over Bedrock.
///
/// The reason to prefer it over Titan is request count. Titan's `InvokeModel`
/// takes one string — the live API rejects an array outright — so indexing
/// this library means ~34,000 round trips, which is what drew 12,379 throttle
/// responses. Cohere accepts 96 texts per call, turning the same work into
/// roughly 355 requests. Two orders of magnitude fewer chances to be throttled,
/// and far less waiting on the network.
///
/// It is also asymmetric: a stored document and a search query must be sent
/// with different `input_type` values. Getting that wrong costs recall
/// silently, which is why `EmbeddingPurpose` is threaded through the protocol
/// rather than defaulted.
final class CohereEmbeddingService: EmbeddingService, @unchecked Sendable {
    /// The two generations differ in where they can be called and in a few
    /// request fields; batching, asymmetry and response handling are shared.
    enum Model: Sendable {
        case englishV3
        case v4

        /// The foundation model. Goes into `modelIdentifier`, so it names what
        /// made the vector and not the route the request took.
        var foundationID: String {
            switch self {
            case .englishV3: "cohere.embed-english-v3"
            case .v4: "cohere.embed-v4:0"
            }
        }

        /// The id to invoke from `region`. v4 isn't callable by its bare id
        /// everywhere — us-east-2 offers it only through a cross-region
        /// inference profile — so it always goes through one, picked to keep
        /// the text inside the caller's geography where such a profile exists.
        func invocationID(region: String) -> String {
            switch self {
            case .englishV3: foundationID
            case .v4:
                if region.hasPrefix("us-") {
                    "us.\(foundationID)"
                } else if region.hasPrefix("eu-") {
                    "eu.\(foundationID)"
                } else {
                    "global.\(foundationID)"
                }
            }
        }

        /// v3 truncates at 512 tokens per text anyway; clamping first keeps
        /// the request small and the truncation predictable. v4 reads far
        /// more, so a long meeting summary can be embedded whole.
        var maxInputCharacters: Int {
            switch self {
            case .englishV3: 2_000
            case .v4: 8_000
            }
        }

        var provider: EmbeddingProvider {
            switch self {
            case .englishV3: .cohere
            case .v4: .cohereV4
            }
        }
    }

    /// v3's only width; v4 defaults to 1536 and has to be asked for this one.
    static let dimensions = 1024

    /// Verified against the live API: 96 succeeds.
    static let batchSize = 96

    let model: Model
    let modelIdentifier: String

    /// Batches, not records. Each in-flight request already carries 96 texts,
    /// so a handful of concurrent batches saturates the quota.
    let maxConcurrency = 4

    let resolvedRegion: String
    let resolvedProfile: String
    private let transport: BedrockEmbeddingTransport

    /// Last batch failure, so Ask can say "credentials rejected for profile
    /// gitf" instead of "nothing matched". Lock-guarded: batches run
    /// concurrently and the class is `@unchecked Sendable`.
    private let failureLock = NSLock()
    private var _lastFailure: String?
    var lastFailureDescription: String? {
        failureLock.withLock { _lastFailure }
    }
    private func recordFailure(_ description: String?) {
        failureLock.withLock { _lastFailure = description }
    }

    init(model: Model = .englishV3, region: String? = nil, profile: String? = nil) {
        self.model = model
        self.modelIdentifier = "bedrock:\(model.foundationID):\(Self.dimensions)"
        let account = BedrockEmbeddingAccount.resolved(region: region, profile: profile)
        self.resolvedRegion = account.region
        self.resolvedProfile = account.profile
        self.transport = BedrockEmbeddingTransport(region: account.region, profile: account.profile)
    }

    var isAvailable: Bool {
        !AWSCredentialLoader.usableProfiles().isEmpty
    }

    func embed(_ text: String, as purpose: EmbeddingPurpose) async -> [Float]? {
        await embedAll([text], as: purpose).first ?? nil
    }

    /// Batched. Overrides the protocol's per-item fan-out entirely — that
    /// default exists for models that can only take one string at a time.
    func embedAll(_ texts: [String], as purpose: EmbeddingPurpose) async -> [[Float]?] {
        var results = [[Float]?](repeating: nil, count: texts.count)

        // Empty strings can't be embedded and Cohere rejects a batch
        // containing one, so they're filtered out here and left nil — while
        // every surviving text keeps its original index.
        let indexed = texts.enumerated().compactMap { index, text -> (Int, String)? in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return (index, String(trimmed.prefix(model.maxInputCharacters)))
        }
        guard !indexed.isEmpty else { return results }

        let batches = stride(from: 0, to: indexed.count, by: Self.batchSize).map {
            Array(indexed[$0..<min($0 + Self.batchSize, indexed.count)])
        }

        await withTaskGroup(of: [(Int, [Float])].self) { group in
            var next = 0
            let limit = min(maxConcurrency, batches.count)
            while next < limit {
                let batch = batches[next]
                group.addTask { await self.embedBatch(batch, purpose: purpose) }
                next += 1
            }
            while let done = await group.next() {
                for (index, vector) in done { results[index] = vector }
                if next < batches.count {
                    let batch = batches[next]
                    group.addTask { await self.embedBatch(batch, purpose: purpose) }
                    next += 1
                }
            }
        }
        return results
    }

    private func embedBatch(_ batch: [(Int, String)], purpose: EmbeddingPurpose) async -> [(Int, [Float])] {
        do {
            let body = try Self.requestBody(model: model, texts: batch.map(\.1), purpose: purpose)
            let modelID = BedrockEmbeddingAccount.modelID(
                for: model.provider,
                foundation: model.invocationID(region: resolvedRegion)
            )
            let response = try await transport.invoke(modelID: modelID, body: body)
            let vectors = try Self.decodeEmbeddings(from: response.data)

            // Cohere's body carries no token count; Bedrock's header does.
            // One ledger row per batch, so a reindex lands as ~400 rows
            // rather than 40,000 — and lands at all, which it never did.
            if let tokens = response.inputTokens {
                await AIUsageContext.attribute(.embedding) {
                    UsageRecorder.record(
                        modelIdentifier: modelIdentifier,
                        usage: AIUsage(inputTokens: tokens, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0)
                    )
                }
            }

            // A short batch would silently pair vectors with the wrong texts.
            // Dropping the batch loses 96 records that the per-record coverage
            // check will retry; mis-pairing corrupts the index invisibly.
            guard vectors.count == batch.count else {
                LogManager.send(
                    "Cohere returned \(vectors.count) vectors for \(batch.count) texts — dropping the batch rather than mispairing",
                    category: .ai,
                    level: .warning
                )
                recordFailure("Cohere returned \(vectors.count) vectors for \(batch.count) texts")
                return []
            }
            recordFailure(nil)
            return zip(batch.map(\.0), vectors).map { ($0, $1) }
        } catch {
            var description = "profile \(resolvedProfile), \(resolvedRegion): \(error.localizedDescription)"
            // Bedrock's wording for a model the region doesn't carry reads
            // like a typo in the id, which sends people to the wrong fix.
            if case BedrockAPIError.httpError(400, let body) = error, body.contains("model identifier is invalid") {
                description += " (\(model.provider.shortLabel) isn't offered in \(resolvedRegion))"
            }
            LogManager.send(
                "Cohere embedding failed (\(description), \(batch.count) texts)",
                category: .ai,
                level: .warning
            )
            recordFailure(description)
            return []
        }
    }

    /// Decode tolerantly. v3 returns `embeddings: [[Float]]`; the v4-era shape
    /// nests them under a type key (`embeddings: {"float": [[Float]]}`). A
    /// model swap behind an inference profile has changed response shapes on
    /// this codebase before, so accept both rather than fail opaquely.
    static func decodeEmbeddings(from data: Data) throws -> [[Float]] {
        if let flat = try? JSONDecoder().decode(FlatResponse.self, from: data) {
            return flat.embeddings
        }
        if let typed = try? JSONDecoder().decode(TypedResponse.self, from: data) {
            return typed.embeddings.float
        }
        LogManager.send(
            "Cohere response in an unrecognised shape",
            category: .ai,
            level: .warning,
            detail: String(data: data, encoding: .utf8) ?? "<non-utf8>"
        )
        throw BedrockAPIError.invalidResponse
    }

    static func requestBody(model: Model, texts: [String], purpose: EmbeddingPurpose) throws -> Data {
        let inputType = purpose == .query ? "search_query" : "search_document"
        let body = switch model {
        case .englishV3:
            RequestBody(texts: texts, input_type: inputType, truncate: "END")
        case .v4:
            RequestBody(
                texts: texts,
                input_type: inputType,
                truncate: "RIGHT",
                embedding_types: ["float"],
                output_dimension: dimensions
            )
        }
        return try JSONEncoder().encode(body)
    }

    /// The optional fields are v4-only, and nil ones are left out of the JSON.
    private struct RequestBody: Encodable {
        let texts: [String]
        let input_type: String
        let truncate: String
        var embedding_types: [String]?
        var output_dimension: Int?
    }

    private struct FlatResponse: Decodable {
        let embeddings: [[Float]]
    }

    private struct TypedResponse: Decodable {
        struct Embeddings: Decodable { let float: [[Float]] }
        let embeddings: Embeddings
    }
}
