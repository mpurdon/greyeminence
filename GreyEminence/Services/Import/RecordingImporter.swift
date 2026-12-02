import Foundation
import SwiftData

/// Brings an audio or video recording made elsewhere into the library as a
/// meeting: a Teams recording, a voice memo, a downloaded call.
///
/// The audio becomes the meeting's system track, in the chunk files a
/// recording would have written, and the meeting is handed to the
/// re-processing queue — which is the same pipeline that upgrades a live
/// transcript: Whisper, diarization, corrections, analysis, search indexing.
/// A file is one mixed track, so everyone in it is a diarized "Speaker N"
/// rather than "Me"; rename them in the meeting.
///
/// A video can also bring screenshots (see `ScreenShareSettings.importVideoFrames`).
/// Those are not sent to Claude here: the meeting's Screen Share tab
/// analyses them on request, like frames that missed their budget.
@MainActor
enum RecordingImporter {
    struct Options {
        var title: String
        var date: Date
        var includeVideoFrames: Bool
    }

    enum Stage: Equatable {
        case audio(Double)
        case frames(Double)
        case saving
    }

    static func importRecording(
        from url: URL,
        info: RecordingMedia.Info,
        options: Options,
        into context: ModelContext,
        storage: StorageManager = .shared,
        onStage: @escaping @MainActor (Stage) -> Void
    ) async throws -> Meeting {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let meetingID = UUID()
        let folder = storage.recordingDirectory(for: meetingID)
        func cleanUp() { try? FileManager.default.removeItem(at: folder) }

        let frames: [RecordingMedia.VideoFrame]
        let sessionID = UUID()
        do {
            onStage(.audio(0))
            let chunks = try await RecordingMedia.extractAudio(
                from: url,
                to: storage.systemAudioURL(for: meetingID),
                duration: info.duration,
                progress: { fraction in Task { @MainActor in onStage(.audio(fraction)) } }
            )
            LogManager.send(
                "Imported audio from \(url.lastPathComponent): \(chunks.count) chunk(s), \(Int(info.duration)) s",
                category: .transcription,
                meetingID: meetingID
            )

            if options.includeVideoFrames, info.hasVideo {
                onStage(.frames(0))
                frames = try await RecordingMedia.extractFrames(
                    from: url,
                    meetingID: meetingID,
                    sessionID: sessionID,
                    duration: info.duration,
                    interval: ScreenShareSettings.intervalSeconds,
                    changeThreshold: ScreenShareSettings.changeThreshold,
                    maxKept: ScreenShareSettings.maxKeptFrames,
                    storage: storage,
                    progress: { fraction in Task { @MainActor in onStage(.frames(fraction)) } }
                )
                LogManager.send(
                    "Kept \(frames.count) frame(s) from \(url.lastPathComponent)",
                    category: .screen,
                    meetingID: meetingID
                )
            } else {
                frames = []
            }
        } catch {
            cleanUp()
            throw error
        }

        onStage(.saving)
        let meeting = Meeting(
            title: options.title,
            date: options.date,
            duration: info.duration,
            status: .completed
        )
        meeting.id = meetingID
        context.insert(meeting)

        for frame in frames {
            let row = ScreenShareFrame(
                id: frame.id,
                sessionID: sessionID,
                sequence: frame.sequence,
                timestamp: frame.timestamp,
                capturedAt: options.date.addingTimeInterval(frame.timestamp),
                imagePath: frame.relativeImagePath,
                windowTitle: url.lastPathComponent,
                ocrText: frame.ocrText,
                dedupeHash: Int64(bitPattern: frame.dHash),
                isVisualOnlyChange: frame.isVisualOnlyChange,
                analysisState: .ocrOnly
            )
            context.insert(row)
            row.meeting = meeting
        }

        guard PersistenceGate.save(context, site: "RecordingImporter.import", critical: true, meetingID: meetingID) else {
            context.rollback()
            cleanUp()
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "The meeting couldn\u{2019}t be saved. Details are in the Activity Log."
            ])
        }

        // Transcribe, name speakers, analyse and index. The queue runs it
        // when nothing else is, and the meeting shows its progress.
        ReProcessingQueue.shared.enqueue(meetingID: meetingID)
        LogManager.send(
            "Imported recording \u{201C}\(meeting.title)\u{201D} (\(url.lastPathComponent), \(frames.count) frame(s)); queued for transcription",
            category: .general,
            meetingID: meetingID
        )
        return meeting
    }
}
