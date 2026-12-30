import XCTest
@testable import Grey_Eminence

/// These verdicts decide whether an account disappears from a picker, so the
/// line that matters is "can't" versus "couldn't find out". Bodies are the
/// messages Bedrock actually returned.
final class ModelAccessProbeTests: XCTestCase {
    private func classify(_ status: Int, _ body: String = "") -> ModelAccess {
        ModelAccess.classify(status: status, body: body, region: "us-east-2")
    }

    func testSuccessIsCallable() {
        XCTAssertEqual(classify(200), .callable)
    }

    func testRefusedRoleAndExpiredKeysAreToldApart() {
        let refused = classify(403, #"{"Message":"User: arn:aws:sts::1:assumed-role/ReadOnly/me is not authorized to perform: bedrock:InvokeModel"}"#)
        let expired = classify(403, #"{"message":"The security token included in the request is expired"}"#)
        XCTAssertTrue(refused.isUnavailable)
        XCTAssertTrue(expired.isUnavailable)
        XCTAssertNotEqual(refused, expired)
    }

    func testModelMissingFromRegionNamesTheRegion() {
        let access = classify(400, #"{"message":"The provided model identifier is invalid."}"#)
        XCTAssertTrue(access.isUnavailable)
        XCTAssertTrue(access.reason?.contains("us-east-2") == true)
    }

    func testInconclusiveAnswersNeverHideAnAccount() {
        for status in [400, 429, 500, 503] {
            XCTAssertFalse(classify(status).isUnavailable, "HTTP \(status)")
        }
        XCTAssertFalse(ModelAccess.classify(URLError(.notConnectedToInternet)).isUnavailable)
    }

    func testAModelThatRejectsTheRequestIsNotReportedAsRefusingAccess() {
        // Sonnet 5.5 answers this to the app's thinking setting.
        let access = classify(400, #"{"message":"To turn thinking off on this model, send between_tools"}"#)
        XCTAssertFalse(access.isUnavailable)
        XCTAssertTrue(access.reason?.contains("thinking") == true)
    }

    func testMissingSignInIsUnavailable() {
        XCTAssertTrue(ModelAccess.classify(AWSCredentialError.ssoTokenExpired).isUnavailable)
        XCTAssertTrue(ModelAccess.classify(AWSCredentialError.missingCredentials("x")).isUnavailable)
    }

    func testOnlyBedrockMethodsHaveAProbe() {
        for provider in EmbeddingProvider.allCases {
            XCTAssertEqual(ModelAccessProbe.embedding(provider) != nil, provider.usesBedrock, provider.rawValue)
        }
    }

    func testProbeCallsTheModelTheFeatureWould() throws {
        let account = ResolvedAIAccount(profile: "x", region: "us-east-2", isMaster: false)
        let probe = try XCTUnwrap(ModelAccessProbe.embedding(.cohereV4))
        XCTAssertEqual(probe.modelID(account), "us.cohere.embed-v4:0")
    }

    @MainActor
    func testAnswersForOneModelAreNotShownForAnother() async throws {
        let account = ResolvedAIAccount(profile: "definitely-not-a-profile", region: "us-east-2", isMaster: false)
        let v4 = try XCTUnwrap(ModelAccessProbe.embedding(.cohereV4))
        let titan = try XCTUnwrap(ModelAccessProbe.embedding(.titan))
        let checker = ModelAccessChecker()
        await checker.check([account], with: v4, force: false)
        XCTAssertEqual(checker.access(for: account, probe: v4)?.isUnavailable, true)
        XCTAssertNil(checker.access(for: account, probe: titan))
        XCTAssertFalse(checker.isChecking)
    }
}
