import Foundation
import SwiftData

/// Brings a `.greymeeting` file into this library as a new meeting.
///
/// Every row gets a fresh ID — the same file imported twice, or a meeting
/// sent back to the person who recorded it, must not share IDs with what is
/// already here (`ShareSessionSummary.sessionID` is unique, and search
/// records key on segment IDs) — and the references between rows are
/// rewritten to match. The sender's ID is kept in `ImportedMeetings` to
/// recognise a repeat.
@MainActor
enum MeetingImporter {
    /// Who "Me" is in this library: the My Profile contact, its email, and
    /// the names its voice goes by. A speaker or participant matching these
    /// is the recipient, and becomes "Me".
    struct Recipient {
        var contact: Contact?
        var names: Set<String>
        var email: String?

        static var nobody: Recipient { Recipient(contact: nil, names: []) }

        init(contact: Contact?, names: Set<String>, email: String? = nil) {
            self.contact = contact
            self.names = names
            self.email = email
        }

        init(contact: Contact?) {
            var names: Set<String> = []
            if let contact {
                // Not a diarization label: "Speaker 2" as the recipient's
                // alias would make every Speaker 2 line theirs.
                for name in [contact.name] + contact.speakerAliases where !Speaker.isPlaceholderName(name) {
                    names.insert(Self.key(name))
                }
            }
            self.init(contact: contact, names: names, email: contact?.email.map(Self.key))
        }

        func isRecipient(_ name: String) -> Bool {
            names.contains(Self.key(name))
        }

        func isRecipient(_ participant: ArchivedParticipant) -> Bool {
            if let email, !email.isEmpty, participant.email.map(Self.key) == email { return true }
            return participant.names.contains(where: isRecipient)
        }

        static func key(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    /// Read just the manifest, off the main actor — enough to show what the
    /// file holds and to catch a damaged or newer one before asking.
    nonisolated static func preview(_ url: URL) async throws -> MeetingArchiveManifest {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try MeetingArchive.readManifest(from: url)
        }.value
    }

    /// This meeting already in the library: the sender's own copy (it came
    /// back to them), or an earlier import of the same meeting.
    static func existingCopy(of meeting: ArchivedMeeting, in context: ModelContext) -> Meeting? {
        let candidates = [meeting.id] + ImportedMeetings.shared.index.importedIDs(forOriginal: meeting.id)
        for id in candidates {
            let descriptor = FetchDescriptor<Meeting>(predicate: #Predicate { $0.id == id })
            if let found = (try? context.fetch(descriptor))?.first { return found }
        }
        return nil
    }

    /// Import the file at `url`, whose manifest the caller has previewed.
    /// Attached files are unpacked first, off the main actor, into the new
    /// meeting's recording folder; rows are written only once they are all
    /// in place, and the folder is removed again if anything fails.
    static func importMeeting(
        from url: URL,
        manifest: MeetingArchiveManifest,
        into context: ModelContext,
        storage: StorageManager = .shared
    ) async throws -> Meeting {
        let meetingID = UUID()
        let folder = storage.recordingDirectoryPath(for: meetingID)
        if !(manifest.files ?? []).isEmpty {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try MeetingArchive.extractFiles(from: url, into: folder)
                }.value
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }

        let contacts = (try? context.fetch(FetchDescriptor<Contact>())) ?? []
        let recipient = Recipient(contact: contacts.first { $0.id == Meeting.storedMyContactID })
        let meeting = build(
            manifest,
            meetingID: meetingID,
            recipient: recipient,
            contacts: contacts,
            in: context
        )
        guard PersistenceGate.save(context, site: "MeetingImporter.import", critical: true, meetingID: meetingID) else {
            // Drops the contacts the import created along with the meeting.
            context.rollback()
            try? FileManager.default.removeItem(at: folder)
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "The meeting couldn\u{2019}t be saved. Details are in the Activity Log."
            ])
        }

        ImportedMeetings.shared.record(
            .init(
                originalMeetingID: manifest.meeting.id,
                exportedBy: manifest.exportedBy,
                exportedAt: manifest.exportedAt,
                importedAt: .now
            ),
            for: meetingID
        )
        LogManager.send(
            "Imported \u{201C}\(meeting.title)\u{201D} from \(manifest.exportedBy ?? "unknown sender") (\(meeting.segments.count) segment(s), \(manifest.files?.count ?? 0) file(s))",
            category: .general,
            meetingID: meetingID
        )
        return meeting
    }

    /// Insert the meeting and its rows. Assumes any attached files are
    /// already in the meeting's recording folder: frame rows are kept only
    /// for images the file carried.
    @discardableResult
    static func build(
        _ manifest: MeetingArchiveManifest,
        meetingID: UUID,
        recipient: Recipient,
        contacts: [Contact],
        in context: ModelContext
    ) -> Meeting {
        let archived = manifest.meeting
        let sender = manifest.exportedBy?.trimmingCharacters(in: .whitespacesAndNewlines)

        func speaker(_ raw: String) -> Speaker {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if recipient.isRecipient(name) { return .me }
            // An older or hand-made file may still say "Me"; it meant the sender.
            if name.isEmpty || name.caseInsensitiveCompare("Me") == .orderedSame {
                if let sender, !sender.isEmpty { return .other(sender) }
                return .unidentified
            }
            return .other(name)
        }

        let meeting = Meeting(
            title: archived.title,
            date: archived.date,
            duration: archived.duration ?? 0,
            status: .completed
        )
        meeting.id = meetingID
        meeting.generatedTitle = archived.generatedTitle
        meeting.transcriptionModel = archived.transcriptionModel
        meeting.sourceAppBundleID = archived.sourceAppBundleID
        meeting.sourceAppName = archived.sourceAppName
        // The event ID belongs to the sender's calendar; only its name travels.
        meeting.calendarEventTitle = archived.calendarEventTitle
        meeting.seriesID = archived.seriesID
        meeting.seriesTitle = archived.seriesTitle
        context.insert(meeting)

        var pool = contacts
        for participant in archived.participants ?? [] {
            guard let contact = contact(for: participant, recipient: recipient, pool: &pool, in: context),
                  !meeting.attendees.contains(where: { $0.id == contact.id }) else { continue }
            meeting.attendees.append(contact)
            if participant.isAbsent == true { meeting.setAbsent(contact, true) }
        }

        for row in archived.segments ?? [] {
            let segment = TranscriptSegment(
                speaker: speaker(row.speaker),
                text: row.text,
                startTime: row.startTime,
                endTime: row.endTime,
                isFinal: row.isFinal ?? true
            )
            segment.confidence = row.confidence ?? 1
            segment.micLevel = row.micLevel
            segment.isEdited = row.isEdited ?? false
            segment.originalText = row.originalText
            if let original = row.originalSpeaker {
                segment.originalSpeakerData = try? JSONEncoder().encode(speaker(original))
            }
            context.insert(segment)
            segment.meeting = meeting
        }

        // New share-session IDs too: a summary's session ID is unique across
        // the store, so reusing the sender's would steal it from an earlier
        // import of the same meeting.
        var sessionIDs: [UUID: UUID] = [:]
        func session(_ old: UUID) -> UUID {
            if let new = sessionIDs[old] { return new }
            let new = UUID()
            sessionIDs[old] = new
            return new
        }

        let attached = Set((manifest.files ?? []).map(\.path))
        for row in archived.screenFrames ?? [] {
            guard attached.contains(row.imagePath), MeetingArchive.isSafeRelativePath(row.imagePath) else { continue }
            let frame = ScreenShareFrame(
                sessionID: session(row.sessionID),
                sequence: row.sequence,
                timestamp: row.timestamp,
                capturedAt: row.capturedAt ?? archived.date.addingTimeInterval(row.timestamp),
                imagePath: row.imagePath,
                windowTitle: row.windowTitle,
                ocrText: row.ocrText,
                dedupeHash: row.dedupeHash ?? 0,
                isVisualOnlyChange: row.isVisualOnlyChange ?? false,
                analysisState: importedAnalysisState(row.analysisState)
            )
            frame.observation = row.observation
            frame.contentTypeRaw = row.contentType
            frame.keyEntities = row.keyEntities ?? []
            frame.analysisModelIdentifier = row.analysisModelIdentifier
            context.insert(frame)
            frame.meeting = meeting
        }

        for row in archived.sessionSummaries ?? [] {
            let summary = ShareSessionSummary(
                sessionID: session(row.sessionID),
                windowTitle: row.windowTitle,
                startTime: row.startTime,
                endTime: row.endTime,
                narrative: row.narrative,
                entities: row.entities ?? [],
                modelIdentifier: row.modelIdentifier,
                createdAt: row.createdAt ?? .now
            )
            if let moments = row.keyMomentsJSON { summary.keyMomentsJSON = moments }
            context.insert(summary)
            summary.meeting = meeting
        }

        return meeting
    }

    /// The contact in this library for a participant: the recipient's own
    /// for the recipient; else a match by email, then by name, then by a
    /// name either side knows as a speaker alias; else a new contact, which
    /// joins `pool` so a later participant can't duplicate it.
    static func contact(
        for participant: ArchivedParticipant,
        recipient: Recipient,
        pool: inout [Contact],
        in context: ModelContext
    ) -> Contact? {
        let name = participant.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if recipient.isRecipient(participant), let me = recipient.contact { return me }

        let email = participant.email.map(Recipient.key)
        if let email, !email.isEmpty,
           let match = pool.first(where: { $0.email.map(Recipient.key) == email }) {
            return match
        }
        let theirNames = Set(participant.names.filter { !Speaker.isPlaceholderName($0) }.map(Recipient.key))
        if let match = pool.first(where: { theirNames.contains(Recipient.key($0.name)) }) {
            return match
        }
        if let match = pool.first(where: { contact in
            contact.speakerAliases.contains { theirNames.contains(Recipient.key($0)) }
        }) {
            return match
        }

        let contact = Contact(name: name, email: participant.email)
        contact.speakerAliases = (participant.aliases ?? []).filter {
            Recipient.key($0) != Recipient.key(name) && !Speaker.isPlaceholderName($0)
        }
        context.insert(contact)
        pool.append(contact)
        return contact
    }

    /// A frame still waiting for vision analysis arrives as OCR-only: the
    /// recipient's account shouldn't pick up the sender's queue unasked.
    /// "Re-analyze screen shares" still runs it on request.
    private static func importedAnalysisState(_ raw: String?) -> FrameAnalysisState {
        let state = raw.flatMap(FrameAnalysisState.init(rawValue:)) ?? .ocrOnly
        return state == .pendingVision ? .ocrOnly : state
    }
}
