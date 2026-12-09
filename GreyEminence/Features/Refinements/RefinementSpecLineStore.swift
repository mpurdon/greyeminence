import Foundation
import Observation
import SwiftData

extension RefinementTopic {
    var ref: RefinementReportRef { RefinementReportRef(meetingID: meeting.id, feature: feature) }
}

/// The versions of each feature's spec (`RefinementSpecLines`), on disk.
/// Linking a report to an earlier one makes it the next version and carries
/// forward what the earlier one deferred; the earlier one is then kept as it
/// was (`RefinementReportStore` refuses edits to it).
@Observable
@MainActor
final class RefinementSpecLineStore {
    static let shared = RefinementSpecLineStore()

    private(set) var lines: RefinementSpecLines

    private init() {
        lines = StorageManager.shared.loadSidecar(RefinementSpecLines.self, at: StorageManager.shared.refinementSpecLinesURL) ?? RefinementSpecLines()
    }

    func position(of topic: RefinementTopic) -> RefinementSpecLines.Position? {
        lines.position(of: topic.ref)
    }

    func isSuperseded(_ topic: RefinementTopic) -> Bool {
        position(of: topic)?.isSuperseded == true
    }

    /// Every version of `topic`'s spec, oldest first; empty when it has none.
    func versions(of topic: RefinementTopic) -> [RefinementReportRef] {
        lines.line(containing: topic.ref)?.versions ?? []
    }

    /// `topic` becomes the next version of `earlier`'s spec, and starts with
    /// what that version deferred, left open and stood on.
    func continueSpec(_ topic: RefinementTopic, from earlier: RefinementTopic) throws {
        let reports = RefinementReportStore.shared
        // Lines address reports by feature key; pin both there, in case
        // either still sits under a legacy or renamed key.
        reports.storeUnderOwnKey(earlier)
        reports.storeUnderOwnKey(topic)
        var next = lines
        let number = try next.link(topic.ref, continuing: earlier.ref)
        save(next)
        reports.carryForward(into: topic, version: number)
        LogManager.send("Refinement \"\(topic.feature)\" is now v\(number) of the spec it continues", category: .ai, meetingID: topic.meeting.id)
    }

    /// Take the latest version off its spec. Carried items you haven't
    /// touched go with it; the version before becomes editable again.
    func removeVersion(_ topic: RefinementTopic) {
        var next = lines
        guard next.unlink(topic.ref) else { return }
        save(next)
        RefinementReportStore.shared.dropCarried(from: topic)
    }

    private func save(_ next: RefinementSpecLines) {
        lines = next
        StorageManager.shared.saveSidecar(next, to: StorageManager.shared.refinementSpecLinesURL)
        // Rows and headers read version state through the report store's revision.
        RefinementReportStore.shared.touch()
    }
}

/// Finding refinement topics by address, and the reports a new version
/// could continue. Reads the store; meant for occasional use (opening a
/// report, the picker), not per row.
@MainActor
enum RefinementTopicLookup {
    static func topic(for ref: RefinementReportRef, in context: ModelContext) -> RefinementTopic? {
        let id = ref.meetingID
        var descriptor = FetchDescriptor<Meeting>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let meeting = try? context.fetch(descriptor).first else { return nil }
        let topics = RefinementTopic.topics(for: meeting)
        if let topic = topics.first(where: { RefinementReportShelf.key(for: $0.feature) == ref.featureKey }) { return topic }
        // The feature was renamed by a later analysis: still reachable by its key.
        return RefinementTopic(meeting: meeting, feature: ref.featureKey, position: topics.count, count: topics.count + 1)
    }

    struct Candidate: Identifiable {
        let topic: RefinementTopic
        let report: RefinementReport
        let similarity: Double
        let position: RefinementSpecLines.Position?
        /// Deferred criteria it would carry.
        let deferredCount: Int

        var id: String { topic.id }
    }

    /// Reports from earlier meetings that `topic` could continue: the latest
    /// version of a spec, or a report in none. Closest name first, then newest.
    static func candidates(for topic: RefinementTopic, in context: ModelContext) -> [Candidate] {
        let before = topic.meeting.date
        let threshold = Meeting.refinementThreshold
        let descriptor = FetchDescriptor<Meeting>(
            predicate: #Predicate { meeting in
                meeting.date < before && (meeting.refinementOverride == true || (meeting.refinementLikelihood ?? 0) >= threshold)
            },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        let meetings = (try? context.fetch(descriptor)) ?? []
        let reports = RefinementReportStore.shared
        let lines = RefinementSpecLineStore.shared
        var result: [Candidate] = []
        for meeting in meetings where meeting.status == .completed && meeting.isRefinementCandidate {
            for other in RefinementTopic.topics(for: meeting) {
                guard let report = reports.report(for: other) else { continue }
                let position = lines.position(of: other)
                if position?.isSuperseded == true { continue }
                let deferred = RefinementCarryForward.items(from: report).filter { $0.section == .criteria }.count
                result.append(Candidate(
                    topic: other, report: report,
                    similarity: RefinementSpecMatch.similarity(topic.feature, other.feature),
                    position: position, deferredCount: deferred
                ))
            }
        }
        return result.sorted {
            if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            return $0.topic.meeting.date > $1.topic.meeting.date
        }
    }
}
