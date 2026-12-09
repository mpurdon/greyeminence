import XCTest
@testable import Grey_Eminence

/// Constraints are sorted by how sure you are (Confirmed / To verify /
/// Doesn't apply), not by MoSCoW priority — they bound the design rather
/// than ask to be delivered.
@MainActor
final class RefinementConstraintTriageTests: XCTestCase {
    private func content() -> RefinementReportContent {
        RefinementReportContent(
            intent: "Retain certificates.",
            acceptanceCriteria: [.init(text: "Intake never waits", basis: .emergent)],
            constraints: [
                .init(text: "Mongo transactions only"),
                .init(text: "Code freeze is the 16th"),
                .init(text: "Milo owns its own storage"),
                .init(text: "Cadence testing is tedious"),
            ]
        )
    }

    private func key(_ ref: RefinementItemRef) -> String { ref.key }

    // MARK: - Boards

    func testConstraintsHaveTheirOwnBoxes() {
        XCTAssertEqual(RefinementBucket.boxes(for: .constraints), [.confirmed, .toVerify, .doesNotApply])
        XCTAssertEqual(RefinementBucket.boxes(for: .criteria), [.must, .should, .could, .deferred, .wont, .ignore])
        XCTAssertEqual(RefinementBucket.choices(for: .constraints).first, .unsorted)
    }

    func testConstraintBucketsFileAndReadBack() {
        var review = RefinementItemReview()
        XCTAssertEqual(RefinementBucket(review, in: .constraints), .unsorted)
        for bucket in RefinementBucket.choices(for: .constraints) {
            bucket.apply(to: &review)
            XCTAssertEqual(RefinementBucket(review, in: .constraints), bucket, bucket.label)
        }
        RefinementBucket.confirmed.apply(to: &review)
        XCTAssertEqual(review.constraintStatus, .confirmed)
        XCTAssertNil(review.priority)
        XCTAssertFalse(review.isLeftOut)
        RefinementBucket.doesNotApply.apply(to: &review)
        XCTAssertTrue(review.isLeftOut, "a constraint that doesn't apply stays out of the spec")
        XCTAssertNil(review.constraintStatus)
        RefinementBucket.unsorted.apply(to: &review)
        XCTAssertEqual(review, RefinementItemReview(), "back to To sort is back to untouched")
    }

    func testMovingBetweenBucketsLeavesNothingBehind() {
        var review = RefinementItemReview()
        RefinementBucket.toVerify.apply(to: &review)
        RefinementBucket.confirmed.apply(to: &review)
        XCTAssertEqual(review.constraintStatus, .confirmed)
        RefinementBucket.doesNotApply.apply(to: &review)
        RefinementBucket.toVerify.apply(to: &review)
        XCTAssertEqual(review.constraintStatus, .toVerify)
        XCTAssertFalse(review.isLeftOut, "leaving Doesn't apply puts it back in the spec")
    }

    // MARK: - Reviews saved before constraints had their own scale

    func testOldConstraintPrioritiesBecomeStatusesWhenAReviewLoads() throws {
        let json = """
        {
          "items": {
            "constraint:0": {"priority": "must", "isLeftOut": false},
            "constraint:1": {"priority": "should", "isLeftOut": false, "note": "kept"},
            "constraint:2": {"priority": "could", "isLeftOut": false},
            "constraint:3": {"priority": "wont", "isLeftOut": false},
            "criterion:0": {"priority": "must", "isLeftOut": false}
          },
          "added": [
            {"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "section": "constraints", "text": "Mine",
             "review": {"priority": "should", "isLeftOut": false}},
            {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F0", "section": "criteria", "text": "Crit",
             "review": {"priority": "could", "isLeftOut": false}}
          ],
          "specIsStale": false
        }
        """
        let review = try JSONDecoder().decode(RefinementReview.self, from: Data(json.utf8))

        let c0 = review.item(.constraint(0)), c1 = review.item(.constraint(1))
        let c2 = review.item(.constraint(2)), c3 = review.item(.constraint(3))
        XCTAssertEqual(c0.constraintStatus, .confirmed, "Must: judged to matter")
        XCTAssertEqual(c1.constraintStatus, .confirmed, "Should: judged to matter")
        XCTAssertEqual(c1.note, "kept", "the rest of the review survives")
        XCTAssertEqual(c2.constraintStatus, .toVerify, "Could: doubtful")
        XCTAssertTrue(c3.isLeftOut, "Won't: decided against, so it doesn't apply")
        XCTAssertNil(c3.constraintStatus)
        for c in [c0, c1, c2, c3] { XCTAssertNil(c.priority, "nothing reads constraint priorities any more") }

        XCTAssertEqual(review.item(.criterion(0)).priority, .must, "criteria keep their priority")
        XCTAssertEqual(review.added[0].review.constraintStatus, .confirmed, "added constraints convert too")
        XCTAssertEqual(review.added[1].review.priority, .could, "added criteria don't")
    }

    func testAReviewWithNothingButTheOldKeysStillLoads() throws {
        let review = try JSONDecoder().decode(RefinementReview.self, from: Data("{}".utf8))
        XCTAssertEqual(review, RefinementReview())
    }

    func testReviewRoundTripsWithStatuses() throws {
        var review = RefinementReview()
        review.items[key(.constraint(0))] = .init(constraintStatus: .toVerify, note: "ask Casey")
        review.items[key(.constraint(1))] = .init(isLeftOut: true)
        let data = try JSONEncoder().encode(review)
        XCTAssertEqual(try JSONDecoder().decode(RefinementReview.self, from: data), review)
    }

    func testUnknownStatusFromANewerVersionReadsAsToVerify() throws {
        let status = try JSONDecoder().decode([RefinementConstraintStatus].self, from: Data("[\"binding\"]".utf8))
        XCTAssertEqual(status, [.toVerify], "the safe reading: it still gets checked")
    }

    // MARK: - Progress

    func testProgressSortsConstraintsByStatusAndCountsAssumptions() {
        var review = RefinementReview()
        review.items[key(.constraint(0))] = .init(constraintStatus: .confirmed)
        review.items[key(.constraint(1))] = .init(constraintStatus: .toVerify)
        review.items[key(.constraint(2))] = .init(isLeftOut: true)
        review.added.append(.init(section: .constraints, text: "Mine", review: .init(constraintStatus: .toVerify)))
        let progress = review.progress(of: content())
        XCTAssertEqual(progress.toVerify, 2, "one from the report, one added")
        XCTAssertEqual(progress.leftOut, 1)
        // 4 constraints + 1 added + 1 criterion = 6 board items, 1 left out.
        XCTAssertEqual(progress.prioritized, 3, "two verified-or-not constraints and the added one")
        XCTAssertEqual(progress.needingPriority, 2, "constraint 3 and the criterion")
    }

    // MARK: - The reviewed rationale

    func testRationaleTagsConstraintsByStatus() {
        var review = RefinementReview()
        review.items[key(.constraint(0))] = .init(constraintStatus: .confirmed, note: "checked with infra")
        review.items[key(.constraint(1))] = .init(constraintStatus: .toVerify)
        review.items[key(.constraint(2))] = .init(isLeftOut: true)
        review.added.append(.init(section: .constraints, text: "Added fact", review: .init(constraintStatus: .confirmed)))

        let text = RefinementReportMarkdown.rationale(content(), review: review)
        XCTAssertTrue(text.contains("## 3. Constraints and assumptions"))
        XCTAssertTrue(text.contains("**[Confirmed]** Mongo transactions only\n  - **Reviewer note:** checked with infra"))
        XCTAssertTrue(text.contains("**[To verify]** Code freeze is the 16th"))
        XCTAssertFalse(text.contains("Milo owns its own storage"), "doesn't apply, so out")
        XCTAssertTrue(text.contains("- Cadence testing is tedious"), "unsorted constraints are untagged")
        XCTAssertTrue(text.contains("**[Confirmed]** Added fact"))
        let section = String(text[text.range(of: "## 3.")!.lowerBound..<text.range(of: "## 4.")!.lowerBound])
        for priority in ["[Must]", "[Should]", "[Could]", "[Deferred]", "[Won't]"] {
            XCTAssertFalse(section.contains(priority), "constraints carry no priority tag: \(priority)")
        }
    }

    // MARK: - The spec

    func testSpecKeepsAssumptionsApartAndShowsThemOnlyWhenThereAreSome() {
        var spec = RefinementReportContent.Spec(intent: "Ship it", constraints: ["Mongo transactions only"])
        XCTAssertFalse(spec.shows(.assumptions))
        XCTAssertTrue(spec.shows(.constraints))
        XCTAssertFalse(RefinementReportMarkdown.spec(spec).contains("Assumptions to Verify"))

        spec.assumptions = ["Check the freeze really is the 16th"]
        XCTAssertTrue(spec.shows(.assumptions))
        let markdown = RefinementReportMarkdown.spec(spec)
        XCTAssertTrue(markdown.contains("## Assumptions to Verify\n\n- Check the freeze really is the 16th"))
        let constraints = markdown.range(of: "Constraints / Non-goals")!
        let assumptions = markdown.range(of: "Assumptions to Verify")!
        XCTAssertLessThan(constraints.lowerBound, assumptions.lowerBound, "assumptions follow the constraints")
    }

    func testSpecsWrittenBeforeAssumptionsExistedStillLoad() throws {
        let old = #"{"intent":"Ship it","acceptanceCriteria":["[Must] x"],"decisions":[],"constraints":["c"],"openQuestions":[]}"#
        let spec = try JSONDecoder().decode(RefinementReportContent.Spec.self, from: Data(old.utf8))
        XCTAssertEqual(spec.constraints, ["c"])
        XCTAssertEqual(spec.assumptions, [])
    }

    func testSpecResponseWithAssumptionsParses() {
        let spec = RefinementSpecService.parse(response: """
        {"intent":"Retain certificates.","acceptance_criteria":["[Must] Intake never waits"],"decisions":[],"constraints":["Mongo transactions only"],"assumptions":["Confirm the freeze is the 16th"],"open_questions":[]}
        """)
        XCTAssertEqual(spec?.constraints, ["Mongo transactions only"])
        XCTAssertEqual(spec?.assumptions, ["Confirm the freeze is the 16th"])
    }

    func testSpecPromptExplainsHowToTreatEachStatus() {
        let prompt = AIPromptTemplates.refinementSpecPrompt(feature: "F", rationale: "R")
        XCTAssertTrue(prompt.contains("\"assumptions\""), "the JSON shape asks for them")
        XCTAssertTrue(prompt.contains("[To verify]"))
        XCTAssertTrue(prompt.contains("[Confirmed]"))
        XCTAssertFalse(prompt.contains("constraint's priority"), "constraints no longer carry a priority")
    }
}
