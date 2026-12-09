import Foundation

/// A refinement report's address: the meeting, and the feature it covers.
struct RefinementReportRef: Codable, Hashable, Sendable {
    let meetingID: UUID
    /// `RefinementReportShelf.key(for:)` of the feature.
    let featureKey: String

    init(meetingID: UUID, feature: String) {
        self.meetingID = meetingID
        self.featureKey = RefinementReportShelf.key(for: feature)
    }

    /// Matches `RefinementTopic.id`.
    var topicID: String { "\(meetingID.uuidString)|\(featureKey)" }
}

/// One feature's spec over time. Each version is the refinement report of a
/// meeting that refined the feature, oldest first: v1 is the original spec,
/// and each later one continues from the last, starting with what it
/// deferred. A version with a successor is kept as it was — editing it would
/// rewrite the spec a later one was built on.
struct RefinementSpecLine: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var versions: [RefinementReportRef]
}

/// Every spec line, library-wide. A sidecar rather than a schema version:
/// an older build opened on the same data loses nothing but the links.
struct RefinementSpecLines: Codable, Sendable, Equatable {
    var lines: [RefinementSpecLine] = []

    /// Where a report sits in its line.
    struct Position: Equatable, Sendable {
        let lineID: UUID
        let index: Int
        let count: Int

        /// "v1" is 1.
        var number: Int { index + 1 }
        var isLatest: Bool { index == count - 1 }
        /// A later version continues this one, so it's kept as it was.
        var isSuperseded: Bool { !isLatest }
    }

    enum LinkError: LocalizedError, Equatable {
        case sameReport
        case alreadyVersioned
        case earlierIsSuperseded

        var errorDescription: String? {
            switch self {
            case .sameReport: "A report can't continue itself."
            case .alreadyVersioned: "This report is already a version of a spec. Remove it from that one first."
            case .earlierIsSuperseded: "A later version already continues that spec. Continue its latest version instead."
            }
        }
    }

    func position(of ref: RefinementReportRef) -> Position? {
        for line in lines {
            if let index = line.versions.firstIndex(of: ref) {
                return Position(lineID: line.id, index: index, count: line.versions.count)
            }
        }
        return nil
    }

    func line(containing ref: RefinementReportRef) -> RefinementSpecLine? {
        lines.first { $0.versions.contains(ref) }
    }

    /// The version before `ref`, if it has one.
    func predecessor(of ref: RefinementReportRef) -> RefinementReportRef? {
        guard let line = line(containing: ref), let index = line.versions.firstIndex(of: ref), index > 0 else { return nil }
        return line.versions[index - 1]
    }

    /// Make `later` the next version after `earlier`, starting a line when
    /// `earlier` isn't in one. Returns `later`'s version number.
    @discardableResult
    mutating func link(_ later: RefinementReportRef, continuing earlier: RefinementReportRef) throws -> Int {
        guard later != earlier else { throw LinkError.sameReport }
        guard position(of: later) == nil else { throw LinkError.alreadyVersioned }
        if let index = lines.firstIndex(where: { $0.versions.contains(earlier) }) {
            guard lines[index].versions.last == earlier else { throw LinkError.earlierIsSuperseded }
            lines[index].versions.append(later)
            return lines[index].versions.count
        }
        lines.append(RefinementSpecLine(versions: [earlier, later]))
        return 2
    }

    /// Take the latest version off its line; the one before becomes the
    /// latest again, and editable. A line left with one version is no line.
    /// Only the latest can go: taking out a middle version would leave the
    /// next one continuing a spec it wasn't built on.
    @discardableResult
    mutating func unlink(_ ref: RefinementReportRef) -> Bool {
        guard let index = lines.firstIndex(where: { $0.versions.last == ref }) else { return false }
        lines[index].versions.removeLast()
        if lines[index].versions.count < 2 { lines.remove(at: index) }
        return true
    }
}

// MARK: - Carrying forward

/// What the next version of a spec starts from: the criteria the last one
/// deferred, the questions it left open, and the constraints it stood on.
/// What it built (Must, Should, Could) and decided stays in its own version.
enum RefinementCarryForward {
    struct Item: Equatable, Sendable {
        let section: RefinementReviewSection
        let text: String
        /// Constraints keep how sure you were of them.
        var constraintStatus: RefinementConstraintStatus?
    }

    /// From a report as reviewed: your wording, nothing you left out.
    static func items(from report: RefinementReport) -> [Item] {
        let content = report.content
        let review = report.review ?? RefinementReview()
        var items: [Item] = []

        for (i, criterion) in content.acceptanceCriteria.enumerated() {
            let r = review.item(.criterion(i))
            if !r.isLeftOut, r.priority == .deferred {
                items.append(Item(section: .criteria, text: r.editedText?.nonEmpty ?? criterion.text))
            }
        }
        for added in review.added where added.section == .criteria && !added.review.isLeftOut && added.review.priority == .deferred {
            items.append(Item(section: .criteria, text: added.text))
        }

        for (i, constraint) in content.constraints.enumerated() {
            let r = review.item(.constraint(i))
            if !r.isLeftOut {
                items.append(Item(section: .constraints, text: r.editedText?.nonEmpty ?? constraint.text, constraintStatus: r.constraintStatus))
            }
        }
        for added in review.added where added.section == .constraints && !added.review.isLeftOut {
            items.append(Item(section: .constraints, text: added.text, constraintStatus: added.review.constraintStatus))
        }

        for (i, question) in content.openQuestions.enumerated() {
            let r = review.item(.question(i))
            if !r.isLeftOut, r.resolution?.nonEmpty == nil {
                items.append(Item(section: .questions, text: r.editedText?.nonEmpty ?? question.question))
            }
        }
        for added in review.added where added.section == .questions && !added.review.isLeftOut && added.review.resolution?.nonEmpty == nil {
            items.append(Item(section: .questions, text: added.text))
        }

        return items.filter { $0.text.nonEmpty != nil }
    }

    /// Add `items` to the next version's review, marked as carried from
    /// `version`. Skips anything its own meeting already said, or that is
    /// already there, so carrying again adds nothing twice. Deferred
    /// criteria arrive unsorted: whether they're in this version is the
    /// point of reviewing it. Returns how many were added.
    @discardableResult
    static func carry(_ items: [Item], fromVersion version: Int, into review: inout RefinementReview, content: RefinementReportContent) -> Int {
        var seen: [RefinementReviewSection: Set<String>] = [
            .criteria: Set(content.acceptanceCriteria.map { normalize($0.text) }),
            .constraints: Set(content.constraints.map { normalize($0.text) }),
            .questions: Set(content.openQuestions.map { normalize($0.question) }),
        ]
        for added in review.added {
            seen[added.section, default: []].insert(normalize(added.text))
        }
        var count = 0
        for item in items {
            guard seen[item.section, default: []].insert(normalize(item.text)).inserted else { continue }
            var carried = RefinementAddedItem(section: item.section, text: item.text)
            carried.review.constraintStatus = item.constraintStatus
            carried.carriedFromVersion = version
            review.added.append(carried)
            count += 1
        }
        return count
    }

    /// Undo a carry: carried items you haven't touched go; any you've
    /// sorted, annotated or answered stay, since that's your work.
    static func dropUntouchedCarried(from review: inout RefinementReview) {
        review.added.removeAll { $0.carriedFromVersion != nil && isUntouched($0.review) }
    }

    /// A carried constraint arrives with a status; only changes beyond it count.
    private static func isUntouched(_ review: RefinementItemReview) -> Bool {
        var r = review
        r.constraintStatus = nil
        return r.isEmpty
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: - Suggesting what a report continues

enum RefinementSpecMatch {
    /// How alike two feature names are, 0…1: the share of the shorter
    /// name's words found in the longer. "Bulk certificate re-issue" and
    /// "Certificate re-issue" score 1; unrelated names near 0. Small words
    /// carry no meaning here.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return Double(short.intersection(long).count) / Double(short.count)
    }

    /// Worth suggesting without being asked.
    static let suggestionThreshold = 0.75

    private static let stopWords: Set<String> = ["a", "an", "the", "and", "or", "of", "for", "to", "in", "on", "with", "v1", "v2", "v3"]

    private static func words(_ text: String) -> Set<String> {
        Set(RefinementCarryForward.normalize(text).split(separator: " ").map(String.init)).subtracting(stopWords)
    }
}
