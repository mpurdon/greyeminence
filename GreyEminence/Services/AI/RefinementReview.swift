import Foundation

/// How much an acceptance criterion matters — MoSCoW, the scale refinement
/// meetings already talk in, plus Deferred: wanted, but not in this version.
/// Deferred criteria are the backlog a later version of the spec starts
/// from; Won't is decided against for good. Constraints aren't sorted this way: they bound
/// the solution rather than ask to be delivered, so what you decide about
/// one is whether it's real (`RefinementConstraintStatus`). Reviews saved
/// before that gave constraints a priority; `RefinementReview` converts
/// them as it loads.
enum RefinementPriority: String, Codable, Sendable, CaseIterable, Identifiable {
    case must, should, could, deferred, wont

    var id: String { rawValue }

    var label: String {
        switch self {
        case .must: "Must"
        case .should: "Should"
        case .could: "Could"
        case .deferred: "Deferred"
        case .wont: "Won't"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RefinementPriority(rawValue: raw) ?? .should
    }
}

/// How sure you are of a constraint. The meeting says things like "we can't
/// touch Milo's schema" or "the freeze is the 16th"; some are checked facts
/// and some are what somebody believed in the moment. A constraint nobody
/// has looked at has no status, and one that doesn't hold is left out of the
/// spec like any other item (`RefinementItemReview.isLeftOut`).
enum RefinementConstraintStatus: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Checked, and true: the design has to respect it.
    case confirmed
    /// Said in the meeting but not checked: an assumption, and something
    /// to ask about.
    case toVerify

    var id: String { rawValue }

    var label: String {
        switch self {
        case .confirmed: "Confirmed"
        case .toVerify: "To verify"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RefinementConstraintStatus(rawValue: raw) ?? .toVerify
    }
}

/// A rationale section you can add your own items to.
enum RefinementReviewSection: String, Codable, Sendable, CaseIterable {
    case criteria, decisions, rejected, constraints, notes, questions

    /// "Add criterion", "Add question"…
    var singular: String {
        switch self {
        case .criteria: "criterion"
        case .decisions: "decision"
        case .rejected: "rejected approach"
        case .constraints: "constraint"
        case .notes: "note for the implementer"
        case .questions: "open question"
        }
    }

    /// Whether items are sorted onto a board: criteria by priority,
    /// constraints by how sure you are.
    var hasPriority: Bool { self == .criteria || self == .constraints }
}

/// Your review of one rationale item.
struct RefinementItemReview: Codable, Sendable, Equatable {
    /// Acceptance criteria only.
    var priority: RefinementPriority?
    /// Constraints only. Optional, like everything added to a stored review:
    /// a non-optional field would fail to decode every older file.
    var constraintStatus: RefinementConstraintStatus?
    /// Left out of the spec. The item stays visible, dimmed, so the choice
    /// can be undone.
    var isLeftOut = false
    /// Your wording, replacing the model's.
    var editedText: String?
    var note: String?
    /// Open questions: the answer. Set means resolved.
    var resolution: String?

    var isEmpty: Bool { self == RefinementItemReview() }

    /// A constraint sorted on the old priority scale, as the new one:
    /// Must and Should had been judged to matter, so Confirmed; Could was
    /// doubtful, so To verify; Won't was decided against, so it doesn't
    /// apply and is left out.
    /// Whether it has been placed on its section's board.
    func isSorted(in section: RefinementReviewSection) -> Bool {
        section == .constraints ? constraintStatus != nil : priority != nil
    }

    mutating func migrateLegacyConstraintPriority() {
        guard let legacy = priority else { return }
        priority = nil
        switch legacy {
        case .must, .should: constraintStatus = constraintStatus ?? .confirmed
        case .could, .deferred: constraintStatus = constraintStatus ?? .toVerify
        case .wont: isLeftOut = true
        }
    }
}

/// An item you added to a section yourself.
struct RefinementAddedItem: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    let section: RefinementReviewSection
    var text: String
    var review = RefinementItemReview()
    /// Brought forward from this version of the spec when this report was
    /// made the next one (`RefinementCarryForward`); nil for your own.
    var carriedFromVersion: Int?
}

/// Everything you've done to a report's rationale, and the spec generated
/// once you accepted it. Stored with the report; the model's content is
/// never rewritten, so a review can always be told from what the meeting
/// produced.
struct RefinementReview: Codable, Sendable, Equatable {
    /// Keyed by `RefinementItemRef.key`.
    var items: [String: RefinementItemReview] = [:]
    var added: [RefinementAddedItem] = []
    var intent: String?

    var acceptedAt: Date?
    /// Generated from the rationale as it was when accepted.
    var spec: RefinementReportContent.Spec?
    var specGeneratedAt: Date?
    var specModelIdentifier: String?
    var specVerifiedAt: Date?
    /// The rationale changed after the spec was generated.
    var specIsStale = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case items, added, intent, acceptedAt, spec, specGeneratedAt, specModelIdentifier, specVerifiedAt, specIsStale
    }

    /// Tolerant of any key being absent, and the one place a review saved
    /// before constraints had their own scale is converted: afterwards
    /// nothing else needs to know constraints were ever sorted by priority.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([String: RefinementItemReview].self, forKey: .items) ?? [:]
        added = try c.decodeIfPresent([RefinementAddedItem].self, forKey: .added) ?? []
        intent = try c.decodeIfPresent(String.self, forKey: .intent)
        acceptedAt = try c.decodeIfPresent(Date.self, forKey: .acceptedAt)
        spec = try c.decodeIfPresent(RefinementReportContent.Spec.self, forKey: .spec)
        specGeneratedAt = try c.decodeIfPresent(Date.self, forKey: .specGeneratedAt)
        specModelIdentifier = try c.decodeIfPresent(String.self, forKey: .specModelIdentifier)
        specVerifiedAt = try c.decodeIfPresent(Date.self, forKey: .specVerifiedAt)
        specIsStale = try c.decodeIfPresent(Bool.self, forKey: .specIsStale) ?? false
        migrateLegacyConstraintPriorities()
    }

    mutating func migrateLegacyConstraintPriorities() {
        for key in items.keys where key.hasPrefix("constraint:") {
            items[key]?.migrateLegacyConstraintPriority()
        }
        for index in added.indices where added[index].section == .constraints {
            added[index].review.migrateLegacyConstraintPriority()
        }
    }

    func item(_ ref: RefinementItemRef) -> RefinementItemReview {
        items[ref.key] ?? RefinementItemReview()
    }

    /// Whether anything of yours would be lost by regenerating the report.
    var hasWork: Bool {
        items.values.contains { !$0.isEmpty } || !added.isEmpty || intent != nil || spec != nil
    }

    // MARK: - Progress

    struct Progress: Equatable {
        /// Items sorted onto a board, and items still waiting there —
        /// criteria by priority, constraints by how sure you are.
        var prioritized = 0
        var needingPriority = 0
        /// Constraints that are assumptions so far: worth asking about.
        var toVerify = 0
        var openQuestions = 0
        var notes = 0
        var leftOut = 0
    }

    func progress(of content: RefinementReportContent) -> Progress {
        var progress = Progress()
        func count(_ review: RefinementItemReview, section: RefinementReviewSection) {
            if review.note?.nonEmpty != nil { progress.notes += 1 }
            if review.isLeftOut { progress.leftOut += 1; return }
            if section.hasPriority {
                if review.isSorted(in: section) { progress.prioritized += 1 } else { progress.needingPriority += 1 }
            }
            if section == .constraints, review.constraintStatus == .toVerify { progress.toVerify += 1 }
            if section == .questions, review.resolution?.nonEmpty == nil { progress.openQuestions += 1 }
        }
        for i in content.acceptanceCriteria.indices { count(item(.criterion(i)), section: .criteria) }
        for i in content.constraints.indices { count(item(.constraint(i)), section: .constraints) }
        for i in content.decisions.indices { count(item(.decision(i)), section: .decisions) }
        for i in content.rejectedApproaches.indices { count(item(.rejected(i)), section: .rejected) }
        for i in content.reviewerNotes.indices { count(item(.note(i)), section: .notes) }
        for i in content.openQuestions.indices { count(item(.question(i)), section: .questions) }
        for added in added {
            count(added.review, section: added.section)
        }
        return progress
    }
}

extension RefinementReport {
    /// The spec to show, export and file: the one generated from your
    /// accepted rationale, else the first pass's draft (reports built
    /// before specs waited for review).
    var effectiveSpec: RefinementReportContent.Spec {
        review?.spec ?? content.spec
    }

    /// True when the spec on show is the first pass's, not one generated
    /// from a review.
    var specIsDraft: Bool {
        review?.spec == nil
    }
}

// MARK: - Workflow

extension RefinementReport {
    /// Change the review. Working on a New report puts it In Progress;
    /// changing an accepted rationale takes the acceptance back and marks
    /// the spec out of date — it no longer says what the rationale says.
    mutating func editReview(_ change: (inout RefinementReview) -> Void) {
        var next = review ?? RefinementReview()
        let before = next
        change(&next)
        guard next != before else { return }
        if next.acceptedAt != nil {
            next.acceptedAt = nil
            next.specVerifiedAt = nil
            if next.spec != nil { next.specIsStale = true }
        }
        review = next
        switch status {
        case .new, .accepted, .verified: reviewStatus = .inProgress
        default: break
        }
    }

    /// Accept the rationale as it stands. The spec is generated next.
    mutating func acceptRationale(at date: Date = .now) {
        var next = review ?? RefinementReview()
        next.acceptedAt = date
        next.specVerifiedAt = nil
        review = next
        if status != .filed { reviewStatus = .accepted }
    }

    mutating func storeSpec(_ spec: RefinementReportContent.Spec, modelIdentifier: String, at date: Date = .now) {
        var next = review ?? RefinementReview()
        next.spec = spec
        next.specGeneratedAt = date
        next.specModelIdentifier = modelIdentifier
        next.specIsStale = false
        next.specVerifiedAt = nil
        review = next
    }

    /// Back to working on the rationale; the spec stays, marked out of date.
    mutating func reopenRationale() {
        guard var next = review, next.acceptedAt != nil else { return }
        next.acceptedAt = nil
        next.specVerifiedAt = nil
        if next.spec != nil { next.specIsStale = true }
        review = next
        if status != .filed { reviewStatus = .inProgress }
    }

    /// You checked the generated spec and it says what was decided.
    mutating func verifySpec(at date: Date = .now) {
        guard var next = review, next.spec != nil, next.acceptedAt != nil, !next.specIsStale else { return }
        next.specVerifiedAt = date
        review = next
        if status != .filed { reviewStatus = .verified }
    }

    var isRationaleAccepted: Bool { review?.acceptedAt != nil }
}
