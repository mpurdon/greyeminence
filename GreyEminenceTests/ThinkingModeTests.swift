import XCTest
@testable import Grey_Eminence

/// Every Claude request goes through this, so a wrong turn here fails all of
/// analysis at once. The messages are the ones Bedrock returned.
final class ThinkingModeTests: XCTestCase {
    private let sonnet55 = #"{"message":"To turn thinking off on this model, send \"thinking\": {\"type\": \"between_tools\"} instead of {\"type\": \"disabled\"}. The model does not think before responding."}"#
    private let opus55 = #"{"message":"\"thinking.type.disabled\" is not supported for this model. Use \"thinking.type.adaptive\" and to minimize thinking, set \"output_config.effort\" to \"low\"."}"#
    private let noBetweenTools = #"{"message":"\"thinking.type.between_tools\" is not supported for this model."}"#

    func testFollowsTheModelsOwnInstruction() {
        XCTAssertEqual(ThinkingMode.disabled.next(afterRejection: sonnet55), .betweenTools)
        XCTAssertEqual(ThinkingMode.disabled.next(afterRejection: opus55), .lowEffort)
        // A profile re-pointed from Sonnet 5.5 to a model that always thinks.
        XCTAssertEqual(ThinkingMode.betweenTools.next(afterRejection: noBetweenTools), .lowEffort)
    }

    func testUnrelatedRejectionsAreNotRetried() {
        XCTAssertNil(ThinkingMode.disabled.next(afterRejection: #"{"message":"The provided model identifier is invalid."}"#))
        XCTAssertNil(ThinkingMode.disabled.next(afterRejection: "prompt is too long"))
        XCTAssertNil(ThinkingMode.lowEffort.next(afterRejection: opus55))
    }

    func testOnlyAModelThatThinksGetsExtraRoom() {
        XCTAssertEqual(ThinkingMode.disabled.maxTokens(forAnswer: 200), 200)
        XCTAssertEqual(ThinkingMode.betweenTools.maxTokens(forAnswer: 200), 200)
        XCTAssertGreaterThan(ThinkingMode.lowEffort.maxTokens(forAnswer: 200), 8_000)
        XCTAssertNil(ThinkingMode.lowEffort.thinking)
        XCTAssertEqual(ThinkingMode.lowEffort.outputConfig?.effort, "low")
    }

    private struct Rejected: Error { let message: String }

    private func run(_ model: String, accepts: ThinkingMode, rejecting message: String) async throws -> [ThinkingMode] {
        var tried: [ThinkingMode] = []
        try await ThinkingNegotiator.run(
            model: model,
            rejection: { ($0 as? Rejected)?.message },
            attempt: { mode in
                tried.append(mode)
                if mode != accepts { throw Rejected(message: message) }
            }
        )
        return tried
    }

    func testRemembersWhatAModelAccepted() async throws {
        let model = "test-\(UUID())"
        let first = try await run(model, accepts: .betweenTools, rejecting: sonnet55)
        let second = try await run(model, accepts: .betweenTools, rejecting: sonnet55)
        XCTAssertEqual(first, [.disabled, .betweenTools])
        XCTAssertEqual(second, [.betweenTools])
    }

    func testOtherErrorsPassThroughAfterOneAttempt() async {
        var attempts = 0
        do {
            try await ThinkingNegotiator.run(
                model: "test-\(UUID())",
                rejection: { _ in nil },
                attempt: { _ in attempts += 1; throw URLError(.timedOut) }
            )
            XCTFail("should have thrown")
        } catch {
            XCTAssertTrue(error is URLError)
        }
        XCTAssertEqual(attempts, 1)
    }
}
