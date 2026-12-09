import XCTest
@testable import Grey_Eminence

/// Deferred: an acceptance criterion that's wanted, but not in this version.
/// Unlike Won't it isn't a non-goal; it's the backlog the next version of
/// the spec starts from.
@MainActor
final class RefinementDeferredCriteriaTests: XCTestCase {
    private func content() -> RefinementReportContent {
        RefinementReportContent(
            intent: "Retain certificates.",
            acceptanceCriteria: [
                .init(text: "Intake never waits", basis: .emergent),
                .init(text: "Bulk re-issue", basis: .explicit),
            ]
        )
    }

    func testDeferredIsABoxBetweenCouldAndWont() {
        let boxes = RefinementBucket.boxes(for: .criteria)
        XCTAssertEqual(boxes.firstIndex(of: .deferred), boxes.firstIndex(of: .could).map { $0 + 1 })
        XCTAssertEqual(boxes.firstIndex(of: .wont), boxes.firstIndex(of: .deferred).map { $0 + 1 })
        XCTAssertFalse(RefinementBucket.boxes(for: .constraints).contains(.deferred), "constraints aren't deferred")
    }

    func testDeferredFilesAndReadsBack() {
        var review = RefinementItemReview()
        RefinementBucket.deferred.apply(to: &review)
        XCTAssertEqual(review.priority, .deferred)
        XCTAssertFalse(review.isLeftOut, "deferred stays in the rationale; it's the next version's backlog")
        XCTAssertEqual(RefinementBucket(review, in: .criteria), .deferred)
    }

    func testDeferredRoundTripsThroughJSON() throws {
        var review = RefinementReview()
        review.items[RefinementItemRef.criterion(1).key] = .init(priority: .deferred)
        let decoded = try JSONDecoder().decode(RefinementReview.self, from: JSONEncoder().encode(review))
        XCTAssertEqual(decoded.item(.criterion(1)).priority, .deferred)
    }

    func testDeferredCountsAsSorted() {
        var review = RefinementReview()
        review.items[RefinementItemRef.criterion(0).key] = .init(priority: .must)
        review.items[RefinementItemRef.criterion(1).key] = .init(priority: .deferred)
        let progress = review.progress(of: content())
        XCTAssertEqual(progress.prioritized, 2)
        XCTAssertEqual(progress.needingPriority, 0)
        XCTAssertEqual(progress.leftOut, 0)
    }

    func testRationaleTagsDeferredCriteria() {
        var review = RefinementReview()
        review.items[RefinementItemRef.criterion(1).key] = .init(priority: .deferred)
        let text = RefinementReportMarkdown.rationale(content(), review: review)
        XCTAssertTrue(text.contains("**[Deferred]** **EXPLICIT** — Bulk re-issue"))
    }

    // MARK: - The spec

    func testSpecDecodesDeferredAndToleratesItsAbsence() throws {
        let spec = try XCTUnwrap(RefinementSpecService.parse(response: #"{"intent": "Ship", "acceptance_criteria": ["[Must] A"], "deferred": ["Bulk re-issue"]}"#))
        XCTAssertEqual(spec.deferred, ["Bulk re-issue"])
        let old = try XCTUnwrap(RefinementSpecService.parse(response: #"{"intent": "Ship", "acceptance_criteria": ["[Must] A"]}"#))
        XCTAssertEqual(old.deferred, [], "specs written before Deferred existed still load")
    }

    func testSpecShowsDeferredOnlyWhenThereAreSome() {
        var spec = RefinementReportContent.Spec(intent: "Ship")
        XCTAssertFalse(spec.shows(.deferred))
        spec.deferred = ["Bulk re-issue"]
        XCTAssertTrue(spec.shows(.deferred))
    }

    func testSpecReadsConstraintsBeforeDecisionsAndDeferredLast() {
        let order = RefinementReportContent.Spec.List.allCases
        XCTAssertLessThan(order.firstIndex(of: .constraints)!, order.firstIndex(of: .decisions)!)
        XCTAssertLessThan(order.firstIndex(of: .assumptions)!, order.firstIndex(of: .decisions)!)
        XCTAssertEqual(order.last, .deferred)

        let spec = RefinementReportContent.Spec(intent: "Ship", acceptanceCriteria: ["[Must] A"], decisions: ["D"], constraints: ["C"], openQuestions: ["Q"], deferred: ["Later"])
        let markdown = RefinementReportMarkdown.spec(spec)
        let offsets = ["## Acceptance Criteria", "## Constraints / Non-goals", "## Important Decisions", "## Open Questions", "## Deferred to a Later Version"]
            .compactMap { markdown.range(of: $0)?.lowerBound }
        XCTAssertEqual(offsets.count, 5)
        XCTAssertEqual(offsets, offsets.sorted())
        XCTAssertTrue(markdown.contains("## Deferred to a Later Version\n\n- Later"))
    }

    func testSpecPromptKeepsDeferredOutOfTheCriteria() {
        let prompt = AIPromptTemplates.refinementSpecPrompt(feature: "F", rationale: "R")
        XCTAssertTrue(prompt.contains("\"deferred\""), "the JSON shape asks for them")
        XCTAssertTrue(prompt.contains("[Deferred]"))
        XCTAssertTrue(prompt.contains("never in acceptance_criteria"))
    }
}
