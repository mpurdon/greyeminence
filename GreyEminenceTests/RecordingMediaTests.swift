import AVFoundation
import XCTest
@testable import Grey_Eminence

final class RecordingMediaTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordingMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// A mono 44.1 kHz sine wave, as a file the importer must resample.
    private func writeSineWave(seconds: Double, to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(frames) {
            samples[i] = 0.5 * sinf(2 * .pi * 440 * Float(i) / 44_100)
        }
        try file.write(from: buffer)
    }

    func testIsMediaFileRecognisesAudioAndVideoByExtension() {
        for name in ["call.mp4", "memo.M4A", "a.wav", "b.mov", "c.mp3"] {
            XCTAssertTrue(RecordingMedia.isMediaFile(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
        for name in ["notes.txt", "meeting.greymeeting", "scan.pdf", "noextension"] {
            XCTAssertFalse(RecordingMedia.isMediaFile(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
    }

    func testProbeReportsDurationAndAudioOnly() async throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("Weekly Sync.wav")
        try writeSineWave(seconds: 3, to: url)

        let info = try await RecordingMedia.probe(url)
        XCTAssertEqual(info.duration, 3, accuracy: 0.1)
        XCTAssertTrue(info.hasAudio)
        XCTAssertFalse(info.hasVideo)
        XCTAssertEqual(info.title, "Weekly Sync")
        XCTAssertGreaterThan(info.fileSize, 0)
    }

    func testProbeRejectsAFileThatIsNotMedia() async throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("notes.wav")
        try Data("not audio".utf8).write(to: url)
        do {
            _ = try await RecordingMedia.probe(url)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is RecordingMedia.MediaError)
        }
    }

    func testExtractAudioWritesOneDecodableMono16kChunk() async throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("in.wav")
        try writeSineWave(seconds: 3, to: source)
        let base = dir.appendingPathComponent("system.m4a")

        let chunks = try await RecordingMedia.extractAudio(from: source, to: base, duration: 3) { _ in }

        XCTAssertEqual(chunks, [base])
        XCTAssertEqual(AudioFileWriter.existingChunkURLs(base: base), chunks)
        let decoded = try AVAudioFile(forReading: base)
        XCTAssertEqual(decoded.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(decoded.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(decoded.length) / decoded.processingFormat.sampleRate, 3, accuracy: 0.2)
    }
}
