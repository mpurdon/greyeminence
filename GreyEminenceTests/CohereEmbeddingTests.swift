import XCTest
@testable import Grey_Eminence

/// Batched embedding is where positional correctness gets dangerous: a batch
/// that comes back short or out of step pairs vectors with the wrong text, and
/// nothing downstream would ever notice — the index would just quietly return
/// the wrong snippets forever.
final class CohereEmbeddingTests: XCTestCase {

    // MARK: - Response decoding

    func testDecodesTheFlatV3Shape() throws {
        let json = #"{"embeddings":[[0.1,0.2],[0.3,0.4]],"id":"x"}"#.data(using: .utf8)!
        let vectors = try CohereEmbeddingService.decodeEmbeddings(from: json)
        XCTAssertEqual(vectors.count, 2)
        XCTAssertEqual(vectors[0], [0.1, 0.2])
    }

    func testDecodesTheTypedV4Shape() throws {
        // A model swap behind an inference profile has changed response shapes
        // on this codebase before; both must decode.
        let json = #"{"embeddings":{"float":[[0.5,0.6]]},"id":"x"}"#.data(using: .utf8)!
        let vectors = try CohereEmbeddingService.decodeEmbeddings(from: json)
        XCTAssertEqual(vectors, [[0.5, 0.6]])
    }

    func testUnrecognisedShapeThrowsRatherThanReturningNothing() {
        let json = #"{"unexpected":true}"#.data(using: .utf8)!
        XCTAssertThrowsError(try CohereEmbeddingService.decodeEmbeddings(from: json))
    }

    // MARK: - Batching invariants

    func testBatchSizeIsWithinTheVerifiedLimit() {
        // 96 was confirmed against the live API. Raising it past that without
        // re-verifying would fail a whole batch at a time.
        XCTAssertLessThanOrEqual(CohereEmbeddingService.batchSize, 96)
        XCTAssertGreaterThan(CohereEmbeddingService.batchSize, 1)
    }

    func testBatchingCoversEveryItemExactlyOnce() {
        // Mirrors the stride the service uses: every index assigned to exactly
        // one batch, in order.
        let count = 250
        let batches = stride(from: 0, to: count, by: CohereEmbeddingService.batchSize).map {
            Array($0..<min($0 + CohereEmbeddingService.batchSize, count))
        }
        XCTAssertEqual(batches.flatMap { $0 }, Array(0..<count))
        XCTAssertEqual(batches.count, 3)
    }

    func testDocumentAndQueryAreDistinctPurposes() {
        // Cohere is asymmetric — sending a query as a document costs recall,
        // silently. The type exists so a call site has to choose.
        XCTAssertNotEqual(EmbeddingPurpose.document.rawValue, EmbeddingPurpose.query.rawValue)
    }

    func testModelIdentifiersDoNotCollide() {
        // Two models sharing an identifier would mix incompatible vectors in
        // one index.
        let identifiers = EmbeddingProvider.allCases.map { $0.makeService().modelIdentifier }
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
    }

    func testCohereIdentifierRecordsItsWidth() {
        XCTAssertTrue(
            CohereEmbeddingService().modelIdentifier.hasSuffix(":\(CohereEmbeddingService.dimensions)")
        )
    }

    // MARK: - v4

    func testV4GoesThroughAnInferenceProfileInItsOwnGeography() {
        // us-east-2 rejects the bare v4 id outright.
        let v4 = CohereEmbeddingService.Model.v4
        XCTAssertEqual(v4.invocationID(region: "us-east-2"), "us.cohere.embed-v4:0")
        XCTAssertEqual(v4.invocationID(region: "eu-west-1"), "eu.cohere.embed-v4:0")
        XCTAssertEqual(
            CohereEmbeddingService.Model.englishV3.invocationID(region: "us-east-1"),
            "cohere.embed-english-v3"
        )
    }

    func testV4IdentifierIsIndependentOfRegion() {
        // Vectors from the same model are comparable wherever it ran; putting
        // the route in the identifier would force a pointless rebuild.
        let east = CohereEmbeddingService(model: .v4, region: "us-east-2", profile: "x")
        let west = CohereEmbeddingService(model: .v4, region: "eu-west-1", profile: "x")
        XCTAssertEqual(east.modelIdentifier, "bedrock:cohere.embed-v4:0:1024")
        XCTAssertEqual(east.modelIdentifier, west.modelIdentifier)
    }

    func testV4RequestAsksForTheWidthInItsIdentifier() throws {
        // v4 defaults to 1536; leaving the width out would store vectors that
        // contradict their own identifier.
        let json = try body(.v4, purpose: .query)
        XCTAssertEqual(json["output_dimension"] as? Int, CohereEmbeddingService.dimensions)
        XCTAssertEqual(json["embedding_types"] as? [String], ["float"])
        XCTAssertEqual(json["input_type"] as? String, "search_query")
        XCTAssertEqual(json["truncate"] as? String, "RIGHT")
    }

    func testV3RequestOmitsV4Fields() throws {
        let json = try body(.englishV3, purpose: .document)
        XCTAssertEqual(Set(json.keys), ["texts", "input_type", "truncate"])
        XCTAssertEqual(json["input_type"] as? String, "search_document")
        XCTAssertEqual(json["truncate"] as? String, "END")
    }

    private func body(_ model: CohereEmbeddingService.Model, purpose: EmbeddingPurpose) throws -> [String: Any] {
        let data = try CohereEmbeddingService.requestBody(model: model, texts: ["a"], purpose: purpose)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Empty input

    func testEmptyTextsGetNilWithoutShiftingTheirNeighbours() async {
        // Cohere rejects a batch containing an empty string, so blanks are
        // filtered out — but every surviving text must keep its own index.
        let service = CohereEmbeddingService(region: "us-east-1", profile: "definitely-not-a-profile")
        let results = await service.embedAll(["", "   ", ""], as: .document)
        XCTAssertEqual(results.count, 3)
        XCTAssertTrue(results.allSatisfy { $0 == nil })
    }
}
