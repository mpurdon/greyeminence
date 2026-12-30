import CryptoKit
import Foundation

/// What the experimental voice-dynamics pass found in one meeting: who
/// talked how much and how, and where each speaker's energy rose above or
/// fell below their own norm.
///
/// "Energy" is vocal arousal — pitch, loudness and pace measured against
/// the speaker's own baseline. It is not emotion: it can't tell excitement
/// from irritation, and the far side's audio has been through the call
/// app's noise suppression and gain control, which flatten it.
///
/// A sidecar in Derived. Add any field after version 1 as an Optional, or
/// an older file fails to decode and the report silently disappears.
struct VoiceDynamicsReport: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var generatedAt: Date
    /// Of the transcript the report was measured on; a re-transcription or
    /// a speaker rename makes the report stale.
    var fingerprint: String
    /// False when the audio was gone and only the transcript was measured.
    var audioMeasured: Bool
    var meetingDuration: TimeInterval
    var analysisSeconds: TimeInterval
    var speakers: [SpeakerDynamics]
    /// Segments with a measured energy, in time order.
    var segments: [SegmentMeasure]
    var moments: [Moment]

    var isCurrentVersion: Bool { version == Self.currentVersion }

    struct SpeakerDynamics: Codable, Equatable, Sendable, Identifiable {
        var name: String
        var isMe: Bool
        var talkSeconds: TimeInterval
        /// Of all talk in the meeting, 0...1.
        var share: Double
        var turns: Int
        var wordsPerMinute: Double?
        var medianTurnSeconds: TimeInterval
        var longestTurnSeconds: TimeInterval
        /// Times this speaker started while someone else was still talking.
        var interruptionsMade: Int
        /// Times someone else started while this speaker was talking.
        var interruptedBy: Int
        var medianPitchHz: Double?
        /// Median within-segment pitch spread (10th to 90th percentile), in
        /// semitones. Low is flat delivery; high is animated.
        var pitchRangeSemitones: Double?
        /// Segments with enough voiced audio to measure.
        var measuredSegments: Int

        var id: String { name }
        var speaker: Speaker { isMe ? .me : .other(name) }
    }

    struct SegmentMeasure: Codable, Equatable, Sendable {
        var segmentID: UUID
        var speakerName: String
        var start: TimeInterval
        var end: TimeInterval
        var loudnessDB: Double?
        var pitchSemitones: Double?
        var pitchRangeSemitones: Double?
        var wordsPerSecond: Double?
        /// Mean of the measured features' robust z-scores against the
        /// speaker's own baseline. 0 is their norm; ±1.5 is notable.
        var energy: Double?
    }

    struct Moment: Codable, Equatable, Sendable, Identifiable {
        enum Kind: String, Codable, Sendable { case raised, flat }
        var segmentID: UUID
        var speakerName: String
        var start: TimeInterval
        var energy: Double
        var kind: Kind
        var excerpt: String

        var id: UUID { segmentID }
    }
}

// MARK: - Inputs

extension VoiceDynamicsReport {
    /// One transcript line, snapshotted off the model.
    struct Line: Sendable, Equatable {
        let id: UUID
        let speakerName: String
        let isMe: Bool
        let start: TimeInterval
        let end: TimeInterval
        let text: String

        var duration: TimeInterval { max(0, end - start) }
        var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
    }

    /// Audio features of one line, from `VoiceDynamicsAnalyzer`.
    struct Acoustics: Sendable, Equatable {
        var loudnessDB: Double?
        var pitchSemitones: Double?
        var pitchRangeSemitones: Double?
        var pitchHz: Double?
    }

    static func fingerprint(of lines: [Line]) -> String {
        let text = lines.map { "\($0.id.uuidString)|\($0.speakerName)|\(Int($0.start * 10))|\(Int($0.end * 10))" }
            .joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Scoring (pure, unit-tested)

enum VoiceDynamicsScoring {
    typealias Line = VoiceDynamicsReport.Line
    typealias Acoustics = VoiceDynamicsReport.Acoustics
    typealias SegmentMeasure = VoiceDynamicsReport.SegmentMeasure
    typealias SpeakerDynamics = VoiceDynamicsReport.SpeakerDynamics
    typealias Moment = VoiceDynamicsReport.Moment

    /// Same-speaker lines closer than this are one turn.
    static let turnJoinGap: TimeInterval = 1.5
    /// How far a new speaker has to overlap the current one to count as
    /// interrupting. Transcript timestamps are approximate, and the mic and
    /// system tracks are timed separately, so small overlaps are noise.
    static let interruptionOverlap: TimeInterval = 0.75
    /// Lines shorter than this give pace readings dominated by rounding.
    static let minPaceDuration: TimeInterval = 1.5
    /// A speaker needs this many measured lines before a baseline means
    /// anything.
    static let minBaselineLines = 5
    static let momentThreshold = 1.5
    static let maxMomentsPerKind = 5
    static let momentMinDuration: TimeInterval = 2
    /// Moments for one speaker closer than this are the same moment.
    static let momentSpacing: TimeInterval = 20

    struct Turn: Equatable {
        let speakerName: String
        let start: TimeInterval
        let end: TimeInterval
        var duration: TimeInterval { end - start }
    }

    static func turns(_ lines: [Line]) -> [Turn] {
        var turns: [Turn] = []
        for line in lines.sorted(by: { $0.start < $1.start }) where line.duration > 0 {
            if let last = turns.last, last.speakerName == line.speakerName, line.start - last.end <= turnJoinGap {
                turns[turns.count - 1] = Turn(speakerName: last.speakerName, start: last.start, end: max(last.end, line.end))
            } else {
                turns.append(Turn(speakerName: line.speakerName, start: line.start, end: line.end))
            }
        }
        return turns
    }

    /// (interrupter, interrupted) pairs: a turn starting well inside
    /// another speaker's turn that carries on well past the start.
    static func interruptions(_ turns: [Turn]) -> [(by: String, of: String)] {
        var result: [(String, String)] = []
        for (index, turn) in turns.enumerated() {
            for earlier in turns[..<index].reversed() where earlier.speakerName != turn.speakerName {
                if earlier.end - turn.start >= interruptionOverlap, turn.start - earlier.start >= interruptionOverlap {
                    result.append((turn.speakerName, earlier.speakerName))
                    break
                }
                if earlier.end < turn.start - 60 { break }
            }
        }
        return result
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }

    /// Robust z-scores (median and MAD) of `values`, nil where the value is
    /// nil or there's no usable spread.
    static func robustZ(_ values: [Double?]) -> [Double?] {
        let present = values.compactMap { $0 }
        guard present.count >= minBaselineLines, let center = median(present),
              let mad = median(present.map { abs($0 - center) }) else {
            return values.map { _ in nil }
        }
        // 1.4826·MAD estimates σ for normal data. A floor keeps a speaker
        // whose readings barely move from scoring every wobble as extreme.
        let scale = max(1.4826 * mad, 1e-3)
        return values.map { value in value.map { max(-4, min(4, ($0 - center) / scale)) } }
    }

    static func report(
        lines unsorted: [Line],
        acoustics: [UUID: Acoustics],
        audioMeasured: Bool,
        meetingDuration: TimeInterval,
        analysisSeconds: TimeInterval,
        now: Date = .now
    ) -> VoiceDynamicsReport {
        let lines = unsorted.sorted { $0.start < $1.start }
        let turns = turns(lines)
        let interruptions = interruptions(turns)
        let totalTalk = turns.reduce(0) { $0 + $1.duration }

        // Segment measures and energy, speaker by speaker against their own
        // baseline.
        var measures: [SegmentMeasure] = []
        let names = orderedSpeakers(lines)
        for name in names {
            let own = lines.filter { $0.speakerName == name }
            let pace: [Double?] = own.map { line in
                line.duration >= minPaceDuration && line.wordCount > 0 ? Double(line.wordCount) / line.duration : nil
            }
            let loudness = own.map { acoustics[$0.id]?.loudnessDB }
            let pitch = own.map { acoustics[$0.id]?.pitchSemitones }
            let range = own.map { acoustics[$0.id]?.pitchRangeSemitones }
            let zLoud = robustZ(loudness), zPitch = robustZ(pitch), zRange = robustZ(range), zPace = robustZ(pace)
            for (i, line) in own.enumerated() {
                let parts = [zLoud[i], zPitch[i], zRange[i], zPace[i]].compactMap { $0 }
                // Pace alone is only words over time; it needs the voice
                // behind it to say anything about energy.
                let hasAudio = zLoud[i] != nil || zPitch[i] != nil
                let energy = parts.count >= 2 && hasAudio ? parts.reduce(0, +) / Double(parts.count) : nil
                guard loudness[i] != nil || pitch[i] != nil || pace[i] != nil else { continue }
                measures.append(SegmentMeasure(
                    segmentID: line.id, speakerName: name, start: line.start, end: line.end,
                    loudnessDB: loudness[i], pitchSemitones: pitch[i], pitchRangeSemitones: range[i],
                    wordsPerSecond: pace[i], energy: energy
                ))
            }
        }
        measures.sort { $0.start < $1.start }

        let speakers: [SpeakerDynamics] = names.map { name in
            let own = turns.filter { $0.speakerName == name }
            let talk = own.reduce(0) { $0 + $1.duration }
            let ownLines = lines.filter { $0.speakerName == name }
            let words = ownLines.reduce(0) { $0 + $1.wordCount }
            let ownAcoustics = ownLines.compactMap { acoustics[$0.id] }
            return SpeakerDynamics(
                name: name,
                isMe: ownLines.first?.isMe ?? false,
                talkSeconds: talk,
                share: totalTalk > 0 ? talk / totalTalk : 0,
                turns: own.count,
                wordsPerMinute: talk >= 10 ? Double(words) / talk * 60 : nil,
                medianTurnSeconds: median(own.map(\.duration)) ?? 0,
                longestTurnSeconds: own.map(\.duration).max() ?? 0,
                interruptionsMade: interruptions.filter { $0.by == name }.count,
                interruptedBy: interruptions.filter { $0.of == name }.count,
                medianPitchHz: median(ownAcoustics.compactMap(\.pitchHz)),
                pitchRangeSemitones: median(ownAcoustics.compactMap(\.pitchRangeSemitones)),
                measuredSegments: measures.filter { $0.speakerName == name && $0.energy != nil }.count
            )
        }
        .sorted { $0.talkSeconds > $1.talkSeconds }

        let textByID = Dictionary(lines.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        return VoiceDynamicsReport(
            version: VoiceDynamicsReport.currentVersion,
            generatedAt: now,
            fingerprint: VoiceDynamicsReport.fingerprint(of: lines),
            audioMeasured: audioMeasured,
            meetingDuration: meetingDuration,
            analysisSeconds: analysisSeconds,
            speakers: speakers,
            segments: measures,
            moments: moments(measures, text: textByID)
        )
    }

    static func moments(_ measures: [SegmentMeasure], text: [UUID: String]) -> [Moment] {
        func pick(_ kind: Moment.Kind) -> [Moment] {
            let candidates = measures
                .filter { $0.end - $0.start >= momentMinDuration }
                .compactMap { m -> (SegmentMeasure, Double)? in
                    guard let e = m.energy else { return nil }
                    return kind == .raised ? (e >= momentThreshold ? (m, e) : nil) : (e <= -momentThreshold ? (m, e) : nil)
                }
                .sorted { abs($0.1) > abs($1.1) }
            var chosen: [Moment] = []
            for (m, e) in candidates where chosen.count < maxMomentsPerKind {
                let tooClose = chosen.contains { $0.speakerName == m.speakerName && abs($0.start - m.start) < momentSpacing }
                guard !tooClose else { continue }
                chosen.append(Moment(segmentID: m.segmentID, speakerName: m.speakerName, start: m.start,
                                     energy: e, kind: kind, excerpt: excerpt(text[m.segmentID] ?? "")))
            }
            return chosen
        }
        return (pick(.raised) + pick(.flat)).sorted { $0.start < $1.start }
    }

    static func excerpt(_ text: String, limit: Int = 120) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Speakers in order of first appearance.
    static func orderedSpeakers(_ lines: [Line]) -> [String] {
        var seen: Set<String> = []
        return lines.compactMap { seen.insert($0.speakerName).inserted ? $0.speakerName : nil }
    }

    // MARK: Timeline

    struct TimelinePoint: Equatable, Identifiable {
        let speakerName: String
        /// Bucket middle, seconds into the meeting.
        let time: TimeInterval
        let energy: Double
        var id: String { "\(speakerName)|\(Int(time))" }
    }

    /// Energy per speaker in even time buckets, each line weighted by its
    /// length: about 40 points across the meeting, never finer than 30 s.
    static func timeline(_ measures: [SegmentMeasure], duration: TimeInterval) -> [TimelinePoint] {
        let end = max(duration, measures.map(\.end).max() ?? 0)
        guard end > 0 else { return [] }
        let bucket = max(30, end / 40)
        var sums: [String: [Int: (weighted: Double, weight: Double)]] = [:]
        for m in measures {
            guard let energy = m.energy else { continue }
            let index = Int(m.start / bucket)
            let weight = max(0.5, m.end - m.start)
            let previous = sums[m.speakerName, default: [:]][index] ?? (0, 0)
            sums[m.speakerName, default: [:]][index] = (previous.weighted + energy * weight, previous.weight + weight)
        }
        return sums.flatMap { name, buckets in
            buckets.map { index, value in
                TimelinePoint(speakerName: name, time: (Double(index) + 0.5) * bucket, energy: value.weighted / value.weight)
            }
        }
        .sorted { ($0.speakerName, $0.time) < ($1.speakerName, $1.time) }
    }
}
