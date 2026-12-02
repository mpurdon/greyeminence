import Foundation
import SwiftData

/// Packs a meeting into a `.greymeeting` file for someone else's library.
///
/// "Me" is relative: on the recipient's Mac it means the recipient. So the
/// sender's own transcript lines go out under the sender's name, the sender
/// is listed as a participant, and the importer turns a name back into "Me"
/// only when it is the recipient's own.
@MainActor
enum MeetingExporter {
    struct Options: Sendable, Equatable {
        var includeScreenshots: Bool
        var includeAudio: Bool
    }

    /// The person exporting, as their My Profile describes them.
    struct Sender: Sendable, Equatable {
        var name: String
        var email: String?
        var aliases: [String] = []
        /// The My Profile contact's ID in this library, when there is one.
        var contactID: UUID?
    }

    /// What the optional parts would add, for the export sheet.
    struct Contents: Sendable, Equatable {
        var screenshotCount: Int
        var screenshotBytes: UInt64
        var audioBytes: UInt64
        /// Why the audio can't go, or nil when it can.
        var audioUnavailableReason: String?
    }

    static func contents(of meeting: Meeting, storage: StorageManager = .shared) -> Contents {
        let frames = screenshotFiles(of: meeting, storage: storage)
        let audio = audioFiles(of: meeting, storage: storage)
        return Contents(
            screenshotCount: frames.count,
            screenshotBytes: frames.reduce(0) { $0 + fileSize($1.source) },
            audioBytes: (audio.files ?? []).reduce(0) { $0 + fileSize($1.source) },
            audioUnavailableReason: audio.unavailableReason
        )
    }

    /// Write `meeting` to `url`. The rows are read here, on the main actor;
    /// the file copying runs off it.
    static func export(_ meeting: Meeting, options: Options, to url: URL, storage: StorageManager = .shared) async throws {
        let (manifest, attachments) = plan(for: meeting, options: options, sender: sender(in: meeting.modelContext), storage: storage)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .userInitiated) {
            try MeetingArchive.write(manifest, attachments: attachments, to: url)
        }.value
        LogManager.send(
            "Exported meeting \(meeting.id) (\(attachments.count) file(s)) to \(url.lastPathComponent)",
            category: .general,
            meetingID: meeting.id
        )
    }

    /// The manifest and the files to attach. Pure apart from reading the
    /// file system for the optional parts, so it is testable on an in-memory
    /// store.
    static func plan(
        for meeting: Meeting,
        options: Options,
        sender: Sender,
        appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        now: Date = .now,
        storage: StorageManager = .shared
    ) -> (MeetingArchiveManifest, [MeetingArchive.Attachment]) {
        func name(for speaker: Speaker) -> String {
            speaker.isMe ? sender.name : speaker.displayName
        }

        var archived = ArchivedMeeting(id: meeting.id, title: meeting.title, date: meeting.date)
        archived.duration = meeting.duration
        archived.generatedTitle = meeting.generatedTitle
        archived.transcriptionModel = meeting.transcriptionModel
        archived.sourceAppBundleID = meeting.sourceAppBundleID
        archived.sourceAppName = meeting.sourceAppName
        archived.calendarEventTitle = meeting.calendarEventTitle
        archived.seriesID = meeting.seriesID
        archived.seriesTitle = meeting.seriesTitle
        archived.participants = participants(of: meeting, sender: sender)

        archived.segments = meeting.segments
            .sorted { $0.startTime < $1.startTime }
            .map { segment in
                var original: String?
                if let data = segment.originalSpeakerData,
                   let speaker = try? JSONDecoder().decode(Speaker.self, from: data) {
                    original = name(for: speaker)
                }
                return ArchivedSegment(
                    id: segment.id,
                    speaker: name(for: segment.speaker),
                    text: segment.text,
                    startTime: segment.startTime,
                    endTime: segment.endTime,
                    isFinal: segment.isFinal,
                    confidence: segment.confidence,
                    micLevel: segment.micLevel,
                    isEdited: segment.isEdited ? true : nil,
                    originalText: segment.originalText,
                    originalSpeaker: original
                )
            }

        // Recaps are text and always go: the analysis reads them, and
        // rebuilding them would take the screenshots and a vision call per
        // share. Frame rows go only with their images, since a frame without
        // its picture is a broken tile.
        archived.sessionSummaries = meeting.sessionSummaries
            .sorted { $0.startTime < $1.startTime }
            .map {
                ArchivedSessionSummary(
                    sessionID: $0.sessionID,
                    windowTitle: $0.windowTitle,
                    startTime: $0.startTime,
                    endTime: $0.endTime,
                    narrative: $0.narrative,
                    keyMomentsJSON: $0.keyMomentsJSON,
                    entities: $0.entities,
                    modelIdentifier: $0.modelIdentifier,
                    createdAt: $0.createdAt
                )
            }

        var attachments: [MeetingArchive.Attachment] = []
        if options.includeScreenshots {
            let files = screenshotFiles(of: meeting, storage: storage)
            let kept = Set(files.map(\.path))
            archived.screenFrames = meeting.screenFrames
                .filter { kept.contains($0.imagePath) }
                .sorted { ($0.timestamp, $0.sequence) < ($1.timestamp, $1.sequence) }
                .map { frame in
                    ArchivedFrame(
                        sessionID: frame.sessionID,
                        sequence: frame.sequence,
                        timestamp: frame.timestamp,
                        capturedAt: frame.capturedAt,
                        imagePath: frame.imagePath,
                        windowTitle: frame.windowTitle,
                        ocrText: frame.ocrText,
                        dedupeHash: frame.dedupeHash,
                        isVisualOnlyChange: frame.isVisualOnlyChange,
                        observation: frame.observation,
                        contentType: frame.contentTypeRaw,
                        keyEntities: frame.keyEntities,
                        analysisState: frame.analysisStateRaw,
                        analysisModelIdentifier: frame.analysisModelIdentifier
                    )
                }
            attachments += files
        }
        if options.includeAudio, let audio = audioFiles(of: meeting, storage: storage).files {
            archived.micAudio = audio.filter { $0.path.hasPrefix("mic") }.map(\.path)
            archived.systemAudio = audio.filter { $0.path.hasPrefix("system") }.map(\.path)
            attachments += audio
        }

        let manifest = MeetingArchiveManifest(
            formatVersion: MeetingArchive.formatVersion,
            exportedAt: now,
            exportedBy: sender.name,
            appVersion: appVersion,
            meeting: archived
        )
        return (manifest, attachments)
    }

    /// The attendees, with the sender always among them and marked: a meeting
    /// never linked to a calendar event has no attendees, but the sender was
    /// there — they recorded it.
    static func participants(of meeting: Meeting, sender: Sender) -> [ArchivedParticipant] {
        var participants = meeting.attendees
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { contact in
                let isSender = contact.id == sender.contactID
                return ArchivedParticipant(
                    name: isSender ? sender.name : contact.name,
                    email: contact.email,
                    isSender: isSender ? true : nil,
                    isAbsent: meeting.isAbsent(contact) ? true : nil,
                    aliases: personalAliases(contact.speakerAliases)
                )
            }
        if !participants.contains(where: { $0.isSender == true }) {
            participants.insert(
                ArchivedParticipant(
                    name: sender.name,
                    email: sender.email,
                    isSender: true,
                    aliases: personalAliases(sender.aliases)
                ),
                at: 0
            )
        }
        return participants
    }

    /// Aliases that name the person. A contact's aliases can include a
    /// diarization label it was linked from ("Speaker 2"), which means a
    /// different voice in every meeting and would match anyone.
    static func personalAliases(_ aliases: [String]) -> [String]? {
        let names = aliases.filter { !Speaker.isPlaceholderName($0) }
        return names.isEmpty ? nil : names
    }

    /// The exporter: My Profile, else the Mac account's full name.
    static func sender(in context: ModelContext?) -> Sender {
        if let contact = myContact(in: context),
           !contact.name.trimmingCharacters(in: .whitespaces).isEmpty {
            let email = contact.email?.trimmingCharacters(in: .whitespaces)
            return Sender(
                name: contact.name,
                email: email?.isEmpty == false ? email : nil,
                aliases: contact.speakerAliases,
                contactID: contact.id
            )
        }
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return Sender(name: full.isEmpty ? NSUserName() : full)
    }

    static func myContact(in context: ModelContext?) -> Contact? {
        guard let context, let id = Meeting.storedMyContactID else { return nil }
        let descriptor = FetchDescriptor<Contact>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }

    // MARK: - Files

    /// Screenshot files still on disk, under the paths their rows store.
    private static func screenshotFiles(of meeting: Meeting, storage: StorageManager) -> [MeetingArchive.Attachment] {
        let fm = FileManager.default
        // A split meeting's frames can sit in the folder of the recording it
        // was split from.
        let folders = [meeting.id] + (meeting.audioSourceMeetingID.map { [$0] } ?? [])
        var seen: Set<String> = []
        return meeting.screenFrames.compactMap { frame in
            guard MeetingArchive.isSafeRelativePath(frame.imagePath), seen.insert(frame.imagePath).inserted else {
                return nil
            }
            for folder in folders {
                let url = storage.frameURL(for: folder, relativePath: frame.imagePath)
                if fm.fileExists(atPath: url.path) {
                    return MeetingArchive.Attachment(source: url, path: frame.imagePath)
                }
            }
            return nil
        }
    }

    /// Audio chunks in timeline order, or why there are none to send.
    private static func audioFiles(of meeting: Meeting, storage: StorageManager) -> (files: [MeetingArchive.Attachment]?, unavailableReason: String?) {
        // A split meeting's audio is the whole original recording, other half
        // included. Sending it would share a meeting the user split away.
        if meeting.audioSourceMeetingID != nil || meeting.audioEndOffset != nil || meeting.audioStartOffset != 0 {
            return (nil, "This meeting was split from a longer recording whose audio also holds the other part.")
        }
        let chunks = AudioFileWriter.existingChunkURLs(base: storage.micAudioURL(for: meeting.id))
            + AudioFileWriter.existingChunkURLs(base: storage.systemAudioURL(for: meeting.id))
        guard !chunks.isEmpty else {
            return (nil, "No audio is left for this meeting.")
        }
        return (chunks.map { MeetingArchive.Attachment(source: $0, path: $0.lastPathComponent) }, nil)
    }

    private static func fileSize(_ url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.uint64Value ?? 0
    }
}
