import Foundation

/// Measures a finished meeting's voices from its recorded audio. Runs only
/// when asked (the Voice Dynamics button), never during a recording, and on
/// the CPU at utility priority: decoding plus autocorrelation, no Neural
/// Engine model.
///
/// Each line is measured on its speaker's own track — the microphone for
/// "Me", system audio for everyone else — the same choice segment playback
/// makes, so one side's voice never colours the other's numbers.
enum VoiceDynamicsAnalyzer {

    struct Input: Sendable {
        let meetingID: UUID
        let lines: [VoiceDynamicsReport.Line]
        let micBase: URL
        let systemBase: URL
        /// A split meeting's lines are on its own clock; its audio is on the
        /// source recording's.
        let audioOffset: TimeInterval
        let meetingDuration: TimeInterval
    }

    enum Stop: Error, LocalizedError {
        case recordingStarted
        case cancelled

        var errorDescription: String? {
            switch self {
            case .recordingStarted: "Stopped because a recording started. Run it again after the call."
            case .cancelled: "Cancelled."
            }
        }
    }

    /// Fewer voiced frames than this (0.2 s) and a line's pitch isn't read.
    static let minVoicedFrames = 10
    /// Pitch spread needs a little more to mean anything.
    static let minRangeFrames = 20
    static let minActiveFrames = 10

    static func run(
        _ input: Input,
        progress: @escaping @Sendable (Double) -> Void,
        shouldStop: @escaping @Sendable () async -> Bool
    ) async throws -> VoiceDynamicsReport {
        let started = Date()
        let micChunks = AudioFileWriter.existingChunkURLs(base: input.micBase)
        let systemChunks = AudioFileWriter.existingChunkURLs(base: input.systemBase)
        let total = max(1, micChunks.count + systemChunks.count)
        var done = 0

        var acoustics: [UUID: VoiceDynamicsReport.Acoustics] = [:]
        for (isMe, chunks) in [(true, micChunks), (false, systemChunks)] {
            let lines = input.lines.filter { $0.isMe == isMe }
            let measured = try await measure(lines, chunks: chunks, offset: input.audioOffset, shouldStop: shouldStop) {
                done += 1
                progress(Double(done) / Double(total))
            }
            acoustics.merge(measured) { a, _ in a }
        }

        let audioMeasured = !(micChunks.isEmpty && systemChunks.isEmpty)
        let report = VoiceDynamicsScoring.report(
            lines: input.lines,
            acoustics: acoustics,
            audioMeasured: audioMeasured,
            meetingDuration: input.meetingDuration,
            analysisSeconds: Date().timeIntervalSince(started)
        )
        LogManager.send(
            String(format: "Voice dynamics: %d lines, %d with audio features, %d moments, %.1fs (%d chunks)",
                   input.lines.count, acoustics.count, report.moments.count, report.analysisSeconds, micChunks.count + systemChunks.count),
            category: .audio,
            meetingID: input.meetingID
        )
        return report
    }

    /// Per-line frame collections, filled chunk by chunk as the timeline is
    /// walked. A line spanning a chunk boundary collects from both.
    /// A line's span on its track's audio clock.
    private struct Window {
        let id: UUID
        let start: TimeInterval
        let end: TimeInterval
    }

    private struct Collector {
        var levels: [Float] = []
        var semitones: [Float] = []
        var hz: [Float] = []
    }

    private static func measure(
        _ lines: [VoiceDynamicsReport.Line],
        chunks: [URL],
        offset: TimeInterval,
        shouldStop: @Sendable () async -> Bool,
        chunkDone: () -> Void
    ) async throws -> [UUID: VoiceDynamicsReport.Acoustics] {
        var windows: [Window] = []
        for line in lines where line.end > line.start {
            windows.append(Window(id: line.id, start: offset + line.start, end: offset + line.end))
        }
        windows.sort { $0.start < $1.start }
        var collectors: [UUID: Collector] = [:]
        var cursor: TimeInterval = 0
        var fallbackDuration: TimeInterval = 10

        for chunk in chunks {
            if Task.isCancelled { throw Stop.cancelled }
            if await shouldStop() { throw Stop.recordingStarted }
            defer { chunkDone() }

            let chunkStart = cursor
            // Every chunk is decoded, even one with nothing to measure: the
            // timeline advances by the decoded length, as the transcriber's
            // does, so line times land on the same audio. A header-based
            // length would drift wherever AVAudioFile refuses a chunk the
            // fallback decoder reads.
            let samples: [Float]
            do {
                samples = try HighQualityTranscriber.decodeTo16kFloatMono(url: chunk)
            } catch {
                cursor += HighQualityTranscriber.assumedDuration(of: chunk, fallback: fallbackDuration)
                continue
            }
            let chunkLength = Double(samples.count) / ProsodyAnalyzer.sampleRate
            fallbackDuration = chunkLength > 0 ? chunkLength : fallbackDuration
            cursor += chunkLength

            for window in windows where window.end > chunkStart && window.start < cursor {
                let from = max(0, Int((window.start - chunkStart) * ProsodyAnalyzer.sampleRate))
                let to = min(samples.count, Int((window.end - chunkStart) * ProsodyAnalyzer.sampleRate) + ProsodyAnalyzer.maxLag)
                guard to > from else { continue }
                let frames = ProsodyAnalyzer.frames(samples[from..<to])
                var collector = collectors[window.id] ?? Collector()
                for frame in frames where frame.levelDB > ProsodyAnalyzer.activityFloorDB {
                    collector.levels.append(frame.levelDB)
                    if let hz = frame.pitchHz {
                        collector.hz.append(hz)
                        collector.semitones.append(ProsodyAnalyzer.semitones(hz))
                    }
                }
                collectors[window.id] = collector
            }
            await Task.yield()
        }

        return collectors.compactMapValues { acoustics(from: $0) }
    }

    private static func acoustics(from c: Collector) -> VoiceDynamicsReport.Acoustics? {
        func doubles(_ values: [Float]) -> [Double] { values.map(Double.init) }
        var result = VoiceDynamicsReport.Acoustics()
        if c.levels.count >= minActiveFrames {
            // Upper-middle of the active frames: the voice, not the pauses
            // between words.
            result.loudnessDB = VoiceDynamicsScoring.percentile(doubles(c.levels), 0.75)
        }
        if c.semitones.count >= minVoicedFrames {
            result.pitchSemitones = VoiceDynamicsScoring.median(doubles(c.semitones))
            result.pitchHz = VoiceDynamicsScoring.median(doubles(c.hz))
        }
        if c.semitones.count >= minRangeFrames,
           let p10 = VoiceDynamicsScoring.percentile(doubles(c.semitones), 0.1),
           let p90 = VoiceDynamicsScoring.percentile(doubles(c.semitones), 0.9) {
            result.pitchRangeSemitones = p90 - p10
        }
        guard result.loudnessDB != nil || result.pitchSemitones != nil else { return nil }
        return result
    }
}
