import XCTest
@testable import Grey_Eminence

/// Starting capture can post a configuration-change notification of its
/// own, so an observer that rebuilds on every change feeds itself. Observed
/// 2026-08-05: five rebuilds inside one second, which burned the whole
/// recovery budget at startup and left the recording with no protection for
/// the rest of its life.
final class MicRecoveryPolicyTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func shouldRecover(
        sinceBuild: TimeInterval,
        lastBufferAgo: TimeInterval?
    ) -> Bool {
        MicrophoneCaptureService.shouldRestartStalledCapture(
            now: now,
            lastDeviceStartAt: now.addingTimeInterval(-sinceBuild),
            lastBufferAt: lastBufferAgo.map { now.addingTimeInterval(-$0) }
        )
    }

    func testIgnoresChangeCausedByOurOwnEngineStart() {
        // The engine was just built; this notification is our own doing.
        XCTAssertFalse(shouldRecover(sinceBuild: 0, lastBufferAgo: nil))
        XCTAssertFalse(shouldRecover(sinceBuild: 0.2, lastBufferAgo: nil))
        XCTAssertFalse(shouldRecover(sinceBuild: 2.9, lastBufferAgo: nil))
    }

    func testIgnoresChangeWhileAudioStillFlowing() {
        // Device format changed but buffers keep arriving — rebuilding would
        // punch a needless hole in the recording.
        XCTAssertFalse(shouldRecover(sinceBuild: 60, lastBufferAgo: 0))
        XCTAssertFalse(shouldRecover(sinceBuild: 60, lastBufferAgo: 2.9))
    }

    func testRecoversWhenBuffersHaveStopped() {
        XCTAssertTrue(shouldRecover(sinceBuild: 60, lastBufferAgo: 3))
        XCTAssertTrue(shouldRecover(sinceBuild: 60, lastBufferAgo: 30))
    }

    /// The original failure: another app grabbed the device and the tap never
    /// delivered a single buffer.
    func testRecoversWhenNoBufferEverArrived() {
        XCTAssertTrue(shouldRecover(sinceBuild: 10, lastBufferAgo: nil))
    }

    func testSettleWindowBoundaryIsInclusive() {
        XCTAssertTrue(shouldRecover(sinceBuild: 3, lastBufferAgo: nil))
    }

    // MARK: - Which device a recovery uses

    /// 2026-11-05: the C920 never delivered, and five restarts on it left the
    /// whole call without the user's voice. The requested device gets two
    /// tries, then recovery alternates with the system default so either one
    /// coming back is picked up.
    func testRecoveryTriesRequestedDeviceFirstThenAlternatesWithDefault() {
        let plan = (1...7).map {
            MicrophoneCaptureService.recoveryUsesSystemDefault(attempt: $0, hasRequestedDevice: true)
        }
        XCTAssertEqual(plan, [false, false, true, false, true, false, true])
    }

    func testRecoveryWithoutRequestedDeviceStaysOnDefault() {
        for attempt in 1...6 {
            XCTAssertFalse(MicrophoneCaptureService.recoveryUsesSystemDefault(attempt: attempt, hasRequestedDevice: false))
        }
    }

    // MARK: - Mono mix

    private func mix(_ interleaved: [Float], channels: Int) -> [Float] {
        var out: [Float] = []
        interleaved.withUnsafeBufferPointer { source in
            MicChunkAccumulator.mixToMono(
                source: source.baseAddress!,
                frames: interleaved.count / channels,
                channels: channels
            ) { mono, count in
                out = Array(UnsafeBufferPointer(start: mono, count: count))
            }
        }
        return out
    }

    func testMonoPassesThrough() {
        XCTAssertEqual(mix([0.1, -0.2, 0.3], channels: 1), [0.1, -0.2, 0.3])
    }

    /// The C920 delivers 16 kHz stereo, the Yeti 48 kHz stereo.
    func testStereoAveragesBothChannels() {
        XCTAssertEqual(mix([0.2, 0.4, -0.5, -0.1], channels: 2), [0.3, -0.3], accuracy: 1e-6)
    }

    /// A multichannel interface: only the first two channels are mixed, so
    /// six silent channels can't drown the voice to an eighth of its level.
    func testMultichannelUsesFirstTwoChannels() {
        let frame: [Float] = [0.4, 0.2, 0, 0, 0, 0, 0, 0]
        XCTAssertEqual(mix(frame + frame, channels: 8), [0.3, 0.3], accuracy: 1e-6)
    }
}

private func XCTAssertEqual(_ a: [Float], _ b: [Float], accuracy: Float, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
