@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads an audio or video file the user already has — a Teams recording, a
/// voice memo — for import as a meeting: what it holds, its audio as the
/// chunked `.m4a` files the re-processing pipeline reads, and, for video,
/// the frames worth keeping as screenshots.
///
/// Nonisolated throughout: it is file and decode work, run off the main actor.
enum RecordingMedia {
    /// What a file holds, enough to show before importing.
    struct Info: Sendable {
        var duration: TimeInterval
        var hasAudio: Bool
        var hasVideo: Bool
        /// When it was recorded, if the file says; else its creation date.
        var date: Date
        var title: String
        var fileSize: Int64
    }

    enum MediaError: LocalizedError {
        case unreadable(String)
        case noAudio
        case extractionFailed(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let why):
                return "This file can\u{2019}t be read as audio or video (\(why))."
            case .noAudio:
                return "This file has no audio track, so there is nothing to transcribe."
            case .extractionFailed(let why):
                return "The audio couldn\u{2019}t be extracted: \(why)"
            }
        }
    }

    /// Container formats offered in the open panel. AVFoundation reads
    /// others, but these are what recordings come as.
    static let contentTypes: [UTType] = [.audio, .movie, .mpeg4Movie, .quickTimeMovie]

    static let fileExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac",
        "mp4", "mov", "m4v",
    ]

    static func isMediaFile(_ url: URL) -> Bool {
        fileExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: - Probe

    static func probe(_ url: URL) async throws -> Info {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        let duration: TimeInterval
        let audioTracks: [AVAssetTrack]
        let videoTracks: [AVAssetTrack]
        do {
            duration = try await asset.load(.duration).seconds
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            videoTracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw MediaError.unreadable(error.localizedDescription)
        }
        guard duration.isFinite, duration > 0 else { throw MediaError.unreadable("no duration") }
        guard !audioTracks.isEmpty else { throw MediaError.noAudio }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        var date = attributes?[.creationDate] as? Date ?? .now
        if let item = try? await asset.load(.creationDate),
           let value = try? await item.load(.dateValue) {
            date = value
        }
        return Info(
            duration: duration,
            hasAudio: true,
            hasVideo: !videoTracks.isEmpty,
            date: date,
            title: url.deletingPathExtension().lastPathComponent,
            fileSize: (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        )
    }

    // MARK: - Audio

    /// Longest stretch in one chunk file. Matches the live recorder's habit
    /// of many short files: the transcriber decodes a chunk whole, and it
    /// checkpoints between them.
    static let chunkSeconds: TimeInterval = 20 * 60

    private static let audioSampleRate = 16_000.0

    /// Decode the file's audio, mixed to mono 16 kHz, and write it as AAC
    /// chunks named like a recording's (`system.m4a`, `system.part001.m4a`…)
    /// from `base`. Returns the chunk URLs. 16 kHz is what Whisper and the
    /// diarizer resample to anyway, so nothing is lost and the files are small.
    ///
    /// `progress` gets 0…1.
    static func extractAudio(
        from url: URL,
        to base: URL,
        duration: TimeInterval,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            return try extractAudioBlocking(asset: asset, tracks: tracks, to: base, duration: duration, progress: progress)
        }.value
    }

    private static func extractAudioBlocking(
        asset: AVURLAsset,
        tracks: [AVAssetTrack],
        to base: URL,
        duration: TimeInterval,
        progress: @Sendable (Double) -> Void
    ) throws -> [URL] {
        guard !tracks.isEmpty else { throw MediaError.noAudio }

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch {
            throw MediaError.extractionFailed(error.localizedDescription)
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw MediaError.extractionFailed("the audio can\u{2019}t be decoded") }
        reader.add(output)
        guard reader.startReading() else {
            throw MediaError.extractionFailed(reader.error?.localizedDescription ?? "the reader wouldn\u{2019}t start")
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: audioSampleRate, channels: 1, interleaved: false
        ) else { throw MediaError.extractionFailed("no 16 kHz format") }
        let encoder: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 48_000,
        ]

        let framesPerChunk = AVAudioFramePosition(chunkSeconds * audioSampleRate)
        var chunks: [URL] = []
        var file: AVAudioFile?
        var framesInChunk: AVAudioFramePosition = 0
        var totalFrames: AVAudioFramePosition = 0

        func openNextChunk() throws {
            let next = AudioFileWriter.chunkURL(base: base, index: chunks.count)
            try? FileManager.default.removeItem(at: next)
            file = try AVAudioFile(
                forWriting: next, settings: encoder,
                commonFormat: .pcmFormatFloat32, interleaved: false
            )
            chunks.append(next)
            framesInChunk = 0
        }

        do {
            while let sample = output.copyNextSampleBuffer() {
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0,
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
                else { continue }
                buffer.frameLength = AVAudioFrameCount(count)
                let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                    sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList
                )
                guard status == noErr else {
                    throw MediaError.extractionFailed("decoder error \(status)")
                }
                if file == nil || framesInChunk >= framesPerChunk { try openNextChunk() }
                try file?.write(from: buffer)
                framesInChunk += AVAudioFramePosition(count)
                totalFrames += AVAudioFramePosition(count)
                if duration > 0 {
                    progress(min(1, Double(totalFrames) / audioSampleRate / duration))
                }
            }
        } catch {
            file = nil
            for chunk in chunks { try? FileManager.default.removeItem(at: chunk) }
            throw error
        }
        file = nil  // finalizes the last chunk

        if reader.status == .failed {
            for chunk in chunks { try? FileManager.default.removeItem(at: chunk) }
            throw MediaError.extractionFailed(reader.error?.localizedDescription ?? "the file ended unexpectedly")
        }
        guard totalFrames > 0 else { throw MediaError.noAudio }
        return chunks
    }

    // MARK: - Video frames

    /// A frame kept from the video, already written to the meeting's folder.
    struct VideoFrame: Sendable {
        let id: UUID
        let sequence: Int
        let timestamp: TimeInterval
        let relativeImagePath: String
        let dHash: UInt64
        let ocrText: String?
        let isVisualOnlyChange: Bool
    }

    /// Sample the video every `interval` seconds and keep the frames that
    /// differ enough from the last one kept — the same rule, and the same
    /// OCR, as frames captured during a recording. Frames are written under
    /// `meetingID`'s folder as one share session.
    ///
    /// `progress` gets 0…1.
    static func extractFrames(
        from url: URL,
        meetingID: UUID,
        sessionID: UUID,
        duration: TimeInterval,
        interval: TimeInterval,
        changeThreshold: Int,
        maxKept: Int,
        storage: StorageManager,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [VideoFrame] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        // Any frame near the mark will do, and landing on a keyframe is much faster.
        let slack = CMTime(seconds: min(interval / 2, 3), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack

        var times: [CMTime] = []
        var t = 0.0
        while t < duration {
            times.append(CMTime(seconds: t, preferredTimescale: 600))
            t += interval
        }

        var kept: [VideoFrame] = []
        var lastHash: UInt64?
        var lastOCR: String?
        var done = 0
        for await result in generator.images(for: times) {
            done += 1
            progress(Double(done) / Double(max(times.count, 1)))
            if Task.isCancelled || kept.count >= maxKept { break }
            guard case .success(_, let image, let actual) = result else { continue }

            let hash = ScreenFrameTriage.dHash(image)
            guard ScreenFrameTriage.shouldKeep(hash: hash, lastKeptHash: lastHash, threshold: changeThreshold) else { continue }
            let ocr = try? await ScreenFrameTriage.recognizeText(in: image)
            guard let jpeg = encodeJPEG(image, quality: 0.7) else { continue }

            let sequence = kept.count
            let path = try storage.writeFrame(jpeg, meetingID: meetingID, sessionID: sessionID, sequence: sequence)
            kept.append(VideoFrame(
                id: UUID(),
                sequence: sequence,
                timestamp: max(0, actual.seconds),
                relativeImagePath: path,
                dHash: hash,
                ocrText: ocr,
                isVisualOnlyChange: sequence > 0
                    && ScreenFrameTriage.isVisualOnlyChange(previousOCR: lastOCR, currentOCR: ocr)
            ))
            lastHash = hash
            lastOCR = ocr
        }
        return kept
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
