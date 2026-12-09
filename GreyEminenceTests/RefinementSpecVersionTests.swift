import XCTest
@testable import Grey_Eminence

/// Versioned specs: a feature's refinement reports linked oldest first, each
/// later one starting from what the one before deferred, left open and
/// stood on.
@MainActor
final class RefinementSpecVersionTests: XCTestCase {
    private let a = RefinementReportRef(meetingID: UUID(), feature: "Certificate retention")
    private let b = RefinementReportRef(meetingID: UUID(), feature: "Certificate retention v2")
    private let c = RefinementReportRef(meetingID: UUID(), feature: "Bulk re-issue")

    // MARK: - Lines

    func testLinkingStartsALineAndNumbersVersions() throws {
        var lines = RefinementSpecLines()
        XCTAssertNil(lines.position(of: a))
        XCTAssertEqual(try lines.link(b, continuing: a), 2)
        XCTAssertEqual(lines.position(of: a), .init(lineID: lines.lines[0].id, index: 0, count: 2))
        XCTAssertEqual(lines.position(of: b)?.number, 2)
        XCTAssertTrue(lines.position(of: a)!.isSuperseded, "v1 is kept as it was once v2 continues it")
        XCTAssertTrue(lines.position(of: b)!.isLatest)
        XCTAssertEqual(try lines.link(c, continuing: b), 3)
        XCTAssertEqual(lines.lines.count, 1)
        XCTAssertEqual(lines.predecessor(of: c), b)
        XCTAssertNil(lines.predecessor(of: a))
    }

    func testOnlyTheLatestVersionCanBeContinued() throws {
        var lines = RefinementSpecLines()
        try lines.link(b, continuing: a)
        XCTAssertThrowsError(try lines.link(c, continuing: a)) {
            XCTAssertEqual($0 as? RefinementSpecLines.LinkError, .earlierIsSuperseded)
        }
    }

    func testAReportBelongsToOneLineAndCantContinueItself() throws {
        var lines = RefinementSpecLines()
        XCTAssertThrowsError(try lines.link(a, continuing: a)) {
            XCTAssertEqual($0 as? RefinementSpecLines.LinkError, .sameReport)
        }
        try lines.link(b, continuing: a)
        XCTAssertThrowsError(try lines.link(b, continuing: c)) {
            XCTAssertEqual($0 as? RefinementSpecLines.LinkError, .alreadyVersioned)
        }
        XCTAssertThrowsError(try lines.link(a, continuing: c), "v1 is versioned too") {
            XCTAssertEqual($0 as? RefinementSpecLines.LinkError, .alreadyVersioned)
        }
    }

    func testOnlyTheLatestCanBeRemovedAndALoneVersionIsNoLine() throws {
        var lines = RefinementSpecLines()
        try lines.link(b, continuing: a)
        try lines.link(c, continuing: b)
        XCTAssertFalse(lines.unlink(b), "removing a middle version would orphan the next")
        XCTAssertTrue(lines.unlink(c))
        XCTAssertTrue(lines.position(of: b)!.isLatest, "v2 is editable again")
        XCTAssertTrue(lines.unlink(b))
        XCTAssertTrue(lines.lines.isEmpty)
        XCTAssertNil(lines.position(of: a))
    }

    func testLinesRoundTrip() throws {
        var lines = RefinementSpecLines()
        try lines.link(b, continuing: a)
        let decoded = try JSONDecoder().decode(RefinementSpecLines.self, from: JSONEncoder().encode(lines))
        XCTAssertEqual(decoded, lines)
    }

    func testRefAddressesTheSameTopicIDAsTheList() {
        let id = UUID()
        XCTAssertEqual(RefinementReportRef(meetingID: id, feature: "  Upload Limits ").topicID,
                       "\(id.uuidString)|\(RefinementReportShelf.key(for: "Upload Limits"))")
    }

    // MARK: - Carrying forward

    private func earlier() -> RefinementReport {
        let content = RefinementReportContent(
            intent: "Retain certificates.",
            acceptanceCriteria: [
                .init(text: "Intake never waits", basis: .emergent),
                .init(text: "Bulk re-issue", basis: .explicit),
                .init(text: "Audit export", basis: .explicit),
            ],
            constraints: [
                .init(text: "Mongo transactions only"),
                .init(text: "Code freeze is the 16th"),
                .init(text: "Milo owns its own storage"),
            ],
            openQuestions: [
                .init(question: "Do admins bypass retention?"),
                .init(question: "Which region?"),
            ]
        )
        var review = RefinementReview()
        review.items[RefinementItemRef.criterion(0).key] = .init(priority: .must)
        review.items[RefinementItemRef.criterion(1).key] = .init(priority: .deferred, editedText: "Bulk re-issue from the admin page")
        review.items[RefinementItemRef.criterion(2).key] = .init(priority: .wont)
        review.items[RefinementItemRef.constraint(0).key] = .init(constraintStatus: .confirmed)
        review.items[RefinementItemRef.constraint(1).key] = .init(constraintStatus: .toVerify)
        review.items[RefinementItemRef.constraint(2).key] = .init(isLeftOut: true)
        review.items[RefinementItemRef.question(1).key] = .init(resolution: "us-east")
        review.added = [
            .init(section: .criteria, text: "Expiry reminders", review: .init(priority: .deferred)),
            .init(section: .criteria, text: "Dark mode", review: .init(priority: .could)),
        ]
        return RefinementReport(content: content, generatedAt: .now, modelIdentifier: "m", promptVersion: "v",
                                transcriptFingerprint: "f", review: review)
    }

    func testCarriesDeferredOpenAndStandingItemsOnly() {
        let items = RefinementCarryForward.items(from: earlier())
        XCTAssertEqual(items.filter { $0.section == .criteria }.map(\.text),
                       ["Bulk re-issue from the admin page", "Expiry reminders"],
                       "deferred only, in your wording; Must, Could and Won't stay in their version")
        XCTAssertEqual(items.filter { $0.section == .constraints }.map(\.text),
                       ["Mongo transactions only", "Code freeze is the 16th"], "not the one that doesn't apply")
        XCTAssertEqual(items.filter { $0.section == .constraints }.map(\.constraintStatus), [.confirmed, .toVerify])
        XCTAssertEqual(items.filter { $0.section == .questions }.map(\.text), ["Do admins bypass retention?"],
                       "an answered question is settled")
    }

    func testCarriedItemsArriveUnsortedAndMarked() {
        let next = RefinementReportContent(intent: "v2", acceptanceCriteria: [.init(text: "Expiry reminders!", basis: .explicit)])
        var review = RefinementReview()
        let added = RefinementCarryForward.carry(RefinementCarryForward.items(from: earlier()), fromVersion: 1, into: &review, content: next)
        XCTAssertEqual(added, 4, "Expiry reminders is already in this meeting's own criteria")
        let criteria = review.added.filter { $0.section == .criteria }
        XCTAssertEqual(criteria.map(\.text), ["Bulk re-issue from the admin page"])
        XCTAssertNil(criteria[0].review.priority, "whether it's in this version is what reviewing decides")
        XCTAssertTrue(review.added.allSatisfy { $0.carriedFromVersion == 1 })
        XCTAssertEqual(review.added.first { $0.text == "Mongo transactions only" }?.review.constraintStatus, .confirmed)
    }

    func testCarryingTwiceAddsNothingTwice() {
        var review = RefinementReview()
        let items = RefinementCarryForward.items(from: earlier())
        RefinementCarryForward.carry(items, fromVersion: 1, into: &review, content: RefinementReportContent(intent: "v2"))
        let again = RefinementCarryForward.carry(items, fromVersion: 1, into: &review, content: RefinementReportContent(intent: "v2"))
        XCTAssertEqual(again, 0)
    }

    func testUndoingACarryKeepsYourWork() {
        var review = RefinementReview()
        review.added.append(.init(section: .criteria, text: "My own"))
        RefinementCarryForward.carry(RefinementCarryForward.items(from: earlier()), fromVersion: 1, into: &review, content: RefinementReportContent(intent: "v2"))
        let sorted = review.added.firstIndex { $0.text == "Bulk re-issue from the admin page" }!
        review.added[sorted].review.priority = .must
        RefinementCarryForward.dropUntouchedCarried(from: &review)
        XCTAssertEqual(review.added.map(\.text), ["My own", "Bulk re-issue from the admin page"],
                       "untouched carried items go, including constraints still on their carried status")
    }

    func testAddedItemsWrittenBeforeVersionsStillLoad() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","section":"criteria","text":"Old","review":{"isLeftOut":false}}"#
        let item = try JSONDecoder().decode(RefinementAddedItem.self, from: Data(json.utf8))
        XCTAssertNil(item.carriedFromVersion)
    }

    func testRationaleSaysWhereCarriedItemsCameFrom() {
        var review = RefinementReview()
        RefinementCarryForward.carry(RefinementCarryForward.items(from: earlier()), fromVersion: 1, into: &review, content: RefinementReportContent(intent: "v2"))
        review.added.append(.init(section: .criteria, text: "Fresh idea"))
        let text = RefinementReportMarkdown.rationale(RefinementReportContent(intent: "v2"), review: review)
        XCTAssertTrue(text.contains("**CARRIED FROM v1** — Bulk re-issue from the admin page"))
        XCTAssertTrue(text.contains("**ADDED IN REVIEW** — Fresh idea"))
        XCTAssertTrue(text.contains("**[Confirmed]** Mongo transactions only _(carried from v1)_"))
        XCTAssertTrue(text.contains("Do admins bypass retention? _(carried from v1)_"))
    }

    func testSpecPromptExplainsCarriedItems() {
        XCTAssertTrue(AIPromptTemplates.refinementSpecPrompt(feature: "F", rationale: "R").contains("CARRIED FROM vN"))
    }

    // MARK: - Suggestions

    func testSimilarNamesScoreHighAndOthersLow() {
        XCTAssertEqual(RefinementSpecMatch.similarity("Certificate re-issue", "Bulk certificate re-issue"), 1)
        XCTAssertEqual(RefinementSpecMatch.similarity("Certificate retention", "certificate retention v2"), 1, "a version suffix isn't a difference")
        XCTAssertGreaterThanOrEqual(RefinementSpecMatch.similarity("Upload limits for admins", "Upload limits"), RefinementSpecMatch.suggestionThreshold)
        XCTAssertLessThan(RefinementSpecMatch.similarity("Upload limits", "Dark mode"), RefinementSpecMatch.suggestionThreshold)
        XCTAssertEqual(RefinementSpecMatch.similarity("The", "of"), 0)
    }
}
