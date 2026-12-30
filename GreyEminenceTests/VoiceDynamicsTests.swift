import XCTest
@testable import Grey_Eminence

/// The experimental voice-dynamics pass: pitch tracking on synthetic tones,
/// and the turn, interruption and baseline arithmetic on hand-built lines.
final class VoiceDynamicsTests: XCTestCase {

    typealias Line = VoiceDynamicsReport.Line

    // MARK: - Signals

    /// A voice-like tone: fundamental plus decaying harmonics.
    private func tone(hz: Double, seconds: Double, amplitude: Float = 0.2) -> [Float] {
        let count = Int(seconds * ProsodyAnalyzer.sampleRate)
        return (0..<count).map { i in
            let t = Double(i) / ProsodyAnalyzer.sampleRate
            var value = 0.0
            for harmonic in 1...5 { value += sin(2 * .pi * hz * Double(harmonic) * t) / Double(harmonic) }
            return Float(value) * amplitude * 0.5
        }
    }

    /// Deterministic white noise.
    private func noise(seconds: Double, amplitude: Float = 0.1) -> [Float] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0..<Int(seconds * ProsodyAnalyzer.sampleRate)).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * amplitude
        }
    }

    private func medianPitch(_ samples: [Float]) -> Float? {
        let pitches = ProsodyAnalyzer.frames(samples[...]).compactMap(\.pitchHz).sorted()
        return pitches.isEmpty ? nil : pitches[pitches.count / 2]
    }

    func testPitchOfALowVoiceTone() throws {
        let hz = try XCTUnwrap(medianPitch(tone(hz: 110, seconds: 1)))
        XCTAssertEqual(hz, 110, accuracy: 2)
    }

    func testPitchOfAHighVoiceTone() throws {
        let hz = try XCTUnwrap(medianPitch(tone(hz: 240, seconds: 1)))
        XCTAssertEqual(hz, 240, accuracy: 4)
    }

    func testMostToneFramesAreVoiced() {
        let frames = ProsodyAnalyzer.frames(tone(hz: 180, seconds: 1)[...])
        XCTAssertGreaterThan(frames.count, 40)
        XCTAssertGreaterThan(Double(frames.filter { $0.pitchHz != nil }.count) / Double(frames.count), 0.95)
    }

    func testNoiseIsMostlyUnvoiced() {
        let frames = ProsodyAnalyzer.frames(noise(seconds: 1)[...])
        XCTAssertLessThan(Double(frames.filter { $0.pitchHz != nil }.count) / Double(frames.count), 0.1)
    }

    func testSilenceIsBelowTheFloorAndUnpitched() {
        let frames = ProsodyAnalyzer.frames([Float](repeating: 0, count: 16_000)[...])
        XCTAssertFalse(frames.isEmpty)
        XCTAssertTrue(frames.allSatisfy { $0.pitchHz == nil && $0.levelDB <= ProsodyAnalyzer.activityFloorDB })
    }

    func testLouderToneReadsLouder() {
        let quiet = ProsodyAnalyzer.frames(tone(hz: 150, seconds: 0.5, amplitude: 0.05)[...]).map(\.levelDB)
        let loud = ProsodyAnalyzer.frames(tone(hz: 150, seconds: 0.5, amplitude: 0.4)[...]).map(\.levelDB)
        // 8x amplitude is about 18 dB.
        XCTAssertEqual(loud[5] - quiet[5], 18, accuracy: 1)
    }

    func testTooShortForAFrameGivesNothing() {
        XCTAssertTrue(ProsodyAnalyzer.frames(tone(hz: 150, seconds: 0.02)[...]).isEmpty)
    }

    // MARK: - Turns and interruptions

    private func line(_ speaker: String, _ start: TimeInterval, _ end: TimeInterval, words: Int = 10, me: Bool = false) -> Line {
        Line(id: UUID(), speakerName: speaker, isMe: me, start: start, end: end,
             text: Array(repeating: "word", count: words).joined(separator: " "))
    }

    func testCloseSameSpeakerLinesJoinIntoOneTurn() {
        let turns = VoiceDynamicsScoring.turns([
            line("A", 0, 4), line("A", 5, 9), line("B", 10, 12), line("A", 20, 22),
        ])
        XCTAssertEqual(turns.map(\.speakerName), ["A", "B", "A"])
        XCTAssertEqual(turns[0].duration, 9)
    }

    func testOverlapWellInsideAnotherTurnIsAnInterruption() {
        let turns = VoiceDynamicsScoring.turns([line("A", 0, 10), line("B", 6, 12)])
        let found = VoiceDynamicsScoring.interruptions(turns)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.by, "B")
        XCTAssertEqual(found.first?.of, "A")
    }

    func testTimestampSlopIsNotAnInterruption() {
        // B starts 0.3 s before A's line ends: transcript timing, not talking over.
        let turns = VoiceDynamicsScoring.turns([line("A", 0, 10), line("B", 9.7, 15)])
        XCTAssertTrue(VoiceDynamicsScoring.interruptions(turns).isEmpty)
    }

    // MARK: - Baselines and energy

    func testTooFewReadingsGiveNoBaseline() {
        XCTAssertEqual(VoiceDynamicsScoring.robustZ([1, 2, 3, nil]), [nil, nil, nil, nil])
    }

    func testRobustZCentresOnTheMedian() {
        let z = VoiceDynamicsScoring.robustZ([10, 11, 12, 13, 14, nil, 30, 12])
        XCTAssertEqual(z[2] ?? .nan, 0, accuracy: 1e-9)
        XCTAssertNil(z[5])
        XCTAssertEqual(z[6], 4, "extremes clamp at 4")
    }

    func testOneRaisedLineAmongAnEvenBaselineIsAMoment() throws {
        var lines: [Line] = []
        var acoustics: [UUID: VoiceDynamicsReport.Acoustics] = [:]
        for i in 0..<12 {
            let l = line("Sam", Double(i) * 30, Double(i) * 30 + 5, words: 12)
            lines.append(l)
            let raised = i == 7
            acoustics[l.id] = .init(
                loudnessDB: raised ? -10 : -24 + Double(i % 3),
                pitchSemitones: raised ? 14 : 6 + Double(i % 3) * 0.5,
                pitchRangeSemitones: raised ? 9 : 4 + Double(i % 2),
                pitchHz: 140
            )
        }
        let report = VoiceDynamicsScoring.report(lines: lines, acoustics: acoustics, audioMeasured: true,
                                                 meetingDuration: 360, analysisSeconds: 1)
        let raised = report.moments.filter { $0.kind == .raised }
        XCTAssertEqual(raised.map(\.segmentID), [lines[7].id])
        let speaker = try XCTUnwrap(report.speakers.first)
        XCTAssertEqual(speaker.measuredSegments, 12)
        XCTAssertEqual(speaker.medianPitchHz, 140)
    }

    func testPaceAloneGivesNoEnergy() {
        let lines = (0..<8).map { line("Ana", Double($0) * 10, Double($0) * 10 + 4, words: 8 + $0) }
        let report = VoiceDynamicsScoring.report(lines: lines, acoustics: [:], audioMeasured: false,
                                                 meetingDuration: 80, analysisSeconds: 0)
        XCTAssertTrue(report.segments.allSatisfy { $0.energy == nil })
        XCTAssertTrue(report.moments.isEmpty)
        XCTAssertNotNil(report.speakers.first?.wordsPerMinute)
    }

    func testShareAndOrderFollowTalkTime() {
        let report = VoiceDynamicsScoring.report(
            lines: [line("Me", 0, 10, me: true), line("Kim", 12, 42), line("Me", 45, 55, me: true)],
            acoustics: [:], audioMeasured: false, meetingDuration: 60, analysisSeconds: 0
        )
        XCTAssertEqual(report.speakers.map(\.name), ["Kim", "Me"])
        XCTAssertEqual(report.speakers[0].share, 0.6, accuracy: 1e-9)
        XCTAssertTrue(report.speakers[1].isMe)
    }

    func testTimelineWeightsLinesByLength() throws {
        let id = UUID()
        let measures: [VoiceDynamicsReport.SegmentMeasure] = [
            .init(segmentID: id, speakerName: "A", start: 0, end: 9, energy: 1),
            .init(segmentID: UUID(), speakerName: "A", start: 10, end: 13, energy: -1),
        ]
        let points = VoiceDynamicsScoring.timeline(measures, duration: 60)
        let point = try XCTUnwrap(points.first)
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(point.energy, 0.5, accuracy: 1e-9)
    }

    func testFingerprintChangesWithARename() {
        let a = line("Speaker 1", 0, 5)
        let renamed = Line(id: a.id, speakerName: "Pat", isMe: false, start: a.start, end: a.end, text: a.text)
        XCTAssertNotEqual(VoiceDynamicsReport.fingerprint(of: [a]), VoiceDynamicsReport.fingerprint(of: [renamed]))
    }

    func testReportRoundTripsThroughJSON() throws {
        let report = VoiceDynamicsScoring.report(lines: [line("A", 0, 5)], acoustics: [:], audioMeasured: false,
                                                 meetingDuration: 5, analysisSeconds: 0, now: Date(timeIntervalSince1970: 1_000))
        let decoded = try JSONDecoder().decode(VoiceDynamicsReport.self, from: JSONEncoder().encode(report))
        XCTAssertEqual(decoded, report)
    }
}
