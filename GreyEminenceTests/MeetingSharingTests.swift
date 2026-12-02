import XCTest
import SwiftData
@testable import Grey_Eminence

/// Meeting export and import: the `.greymeeting` container, the "Me"
/// rewrite in both directions, and the ID remapping that lets the same file
/// be imported twice.
@MainActor
final class MeetingSharingTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: Meeting.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingSharingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func manifest(_ meeting: ArchivedMeeting, files: [MeetingArchiveManifest.FileEntry]? = nil) -> MeetingArchiveManifest {
        MeetingArchiveManifest(
            formatVersion: MeetingArchive.formatVersion,
            exportedAt: Date(timeIntervalSince1970: 1_800_000_000),
            exportedBy: "Alice Sender",
            appVersion: "0.56.0",
            meeting: meeting,
            files: files
        )
    }

    private func archivedMeeting() -> ArchivedMeeting {
        ArchivedMeeting(id: UUID(), title: "Planning", date: Date(timeIntervalSince1970: 1_799_000_000))
    }

    // MARK: - Container

    func testContainerRoundTripsManifestAndFiles() throws {
        let dir = try makeTempDirectory()
        let mic = dir.appendingPathComponent("mic.m4a")
        let frame = dir.appendingPathComponent("frame.jpg")
        try Data(repeating: 7, count: 3_000_000).write(to: mic)
        try Data("jpeg".utf8).write(to: frame)

        var meeting = archivedMeeting()
        meeting.micAudio = ["mic.m4a"]
        meeting.screenFrames = [ArchivedFrame(sessionID: UUID(), sequence: 0, timestamp: 12, imagePath: "frames/abcd1234/000000.jpg")]
        let file = dir.appendingPathComponent("out.greymeeting")
        try MeetingArchive.write(
            manifest(meeting),
            attachments: [
                .init(source: mic, path: "mic.m4a"),
                .init(source: frame, path: "frames/abcd1234/000000.jpg"),
            ],
            to: file
        )

        let read = try MeetingArchive.readManifest(from: file)
        XCTAssertEqual(read.meeting.id, meeting.id)
        XCTAssertEqual(read.meeting.title, "Planning")
        XCTAssertEqual(read.exportedBy, "Alice Sender")
        XCTAssertEqual(read.files, [
            .init(path: "mic.m4a", size: 3_000_000),
            .init(path: "frames/abcd1234/000000.jpg", size: 4),
        ])

        let out = dir.appendingPathComponent("extracted", isDirectory: true)
        try MeetingArchive.extractFiles(from: file, into: out)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("mic.m4a")), try Data(contentsOf: mic))
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("frames/abcd1234/000000.jpg")), Data("jpeg".utf8))
    }

    func testTruncatedFileIsRejectedBeforeAnythingIsAsked() throws {
        let dir = try makeTempDirectory()
        let mic = dir.appendingPathComponent("mic.m4a")
        try Data(repeating: 1, count: 1000).write(to: mic)
        var meeting = archivedMeeting()
        meeting.micAudio = ["mic.m4a"]
        let file = dir.appendingPathComponent("out.greymeeting")
        try MeetingArchive.write(manifest(meeting), attachments: [.init(source: mic, path: "mic.m4a")], to: file)

        let handle = try FileHandle(forWritingTo: file)
        let size = try handle.seekToEnd()
        try handle.truncate(atOffset: size - 10)
        try handle.close()

        XCTAssertThrowsError(try MeetingArchive.readManifest(from: file)) { error in
            guard case MeetingArchive.ArchiveError.damaged = error else {
                return XCTFail("expected damaged, got \(error)")
            }
        }
    }

    func testNewerFormatIsRefusedWithAnUpdateMessage() throws {
        let dir = try makeTempDirectory()
        var newer = manifest(archivedMeeting())
        newer.formatVersion = MeetingArchive.formatVersion + 1
        let file = dir.appendingPathComponent("new.greymeeting")
        try MeetingArchive.write(newer, attachments: [], to: file)

        XCTAssertThrowsError(try MeetingArchive.readManifest(from: file)) { error in
            XCTAssertEqual(error as? MeetingArchive.ArchiveError, .newerFormat(MeetingArchive.formatVersion + 1))
        }
    }

    func testOtherFilesAreNotMeetingFiles() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("notes.greymeeting")
        try Data("just some notes, nothing to see here".utf8).write(to: file)
        XCTAssertThrowsError(try MeetingArchive.readManifest(from: file)) { error in
            XCTAssertEqual(error as? MeetingArchive.ArchiveError, .notAMeetingFile)
        }
    }

    func testExtractionRefusesPathsThatEscapeOrAreNotReferenced() throws {
        let dir = try makeTempDirectory()
        let payload = dir.appendingPathComponent("payload")
        try Data("x".utf8).write(to: payload)

        // Climbs out of the recording folder.
        var escaping = archivedMeeting()
        escaping.micAudio = ["../escape.m4a"]
        let escapingFile = dir.appendingPathComponent("escape.greymeeting")
        try MeetingArchive.write(manifest(escaping), attachments: [.init(source: payload, path: "../escape.m4a")], to: escapingFile)

        // Lands on a sidecar the app keeps in the recording folder.
        let sidecarFile = dir.appendingPathComponent("sidecar.greymeeting")
        try MeetingArchive.write(manifest(archivedMeeting()), attachments: [.init(source: payload, path: "report-anchors.json")], to: sidecarFile)

        let out = dir.appendingPathComponent("out", isDirectory: true)
        XCTAssertThrowsError(try MeetingArchive.extractFiles(from: escapingFile, into: out)) { error in
            XCTAssertEqual(error as? MeetingArchive.ArchiveError, .unsafePath("../escape.m4a"))
        }
        XCTAssertThrowsError(try MeetingArchive.extractFiles(from: sidecarFile, into: out)) { error in
            XCTAssertEqual(error as? MeetingArchive.ArchiveError, .unsafePath("report-anchors.json"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("escape.m4a").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("report-anchors.json").path))
    }

    func testSafeRelativePaths() {
        XCTAssertTrue(MeetingArchive.isSafeRelativePath("mic.part001.m4a"))
        XCTAssertTrue(MeetingArchive.isSafeRelativePath("frames/1a2b3c4d/000042.jpg"))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath("/etc/passwd"))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath("frames/../../x.jpg"))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath("frames//x.jpg"))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath(".hidden"))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath(""))
        XCTAssertFalse(MeetingArchive.isSafeRelativePath("a/b/c/d/e.jpg"))
    }

    /// The first version's required keys only: what a file from a build that
    /// left every optional out still looks like.
    func testMinimalManifestDecodes() throws {
        let json = """
        {"formatVersion":1,"meeting":{"id":"\(UUID().uuidString)","title":"T","date":"2026-10-01T10:00:00Z"}}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(MeetingArchiveManifest.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.meeting.title, "T")
        XCTAssertNil(decoded.meeting.segments)
        XCTAssertEqual(decoded.attachedBytes, 0)
    }

    func testImportIndexDecodesWithoutEntries() throws {
        let index = try JSONDecoder().decode(ImportedMeetingIndex.self, from: Data("{}".utf8))
        XCTAssertNil(index.entry(for: UUID()))

        var updated = index
        let original = UUID()
        let first = UUID(), second = UUID()
        updated.record(.init(originalMeetingID: original), for: first)
        updated.record(.init(originalMeetingID: original), for: second)
        updated.record(.init(originalMeetingID: UUID()), for: UUID())
        XCTAssertEqual(Set(updated.importedIDs(forOriginal: original)), [first, second])
    }

    // MARK: - Export

    private let alice = MeetingExporter.Sender(name: "Alice Sender", email: "alice@example.com")

    /// A meeting never linked to a calendar event has no attendees, but the
    /// sender was there: they're always listed, and marked.
    func testSenderIsAlwaysAParticipant() throws {
        let context = try makeContext()
        let meeting = Meeting(title: "Solo", status: .completed)
        context.insert(meeting)

        let participants = MeetingExporter.participants(of: meeting, sender: alice)
        XCTAssertEqual(participants, [ArchivedParticipant(name: "Alice Sender", email: "alice@example.com", isSender: true)])
    }

    func testSenderAmongAttendeesIsMarkedNotDuplicated() throws {
        let context = try makeContext()
        let me = Contact(name: "Alice S.", email: "alice@example.com")
        me.speakerAliases = ["Ali"]
        let bob = Contact(name: "Bob Recipient")
        context.insert(me)
        context.insert(bob)
        let meeting = Meeting(title: "Pair", status: .completed)
        context.insert(meeting)
        meeting.attendees = [me, bob]
        meeting.setAbsent(bob, true)

        var sender = alice
        sender.contactID = me.id
        let participants = MeetingExporter.participants(of: meeting, sender: sender)

        XCTAssertEqual(participants.count, 2)
        XCTAssertEqual(participants.filter { $0.isSender == true }.map(\.name), ["Alice Sender"], "under the sender's name, as in the transcript")
        XCTAssertEqual(participants.first { $0.isSender == true }?.aliases, ["Ali"])
        XCTAssertEqual(participants.first { $0.name == "Bob Recipient" }?.isAbsent, true)
    }

    /// Contacts can carry the diarization label they were linked from as an
    /// alias. "Speaker 2" is a different voice in every meeting: it must not
    /// travel, match a contact, or make anyone's lines "Me".
    func testDiarizationLabelsNeverIdentifyAnyone() throws {
        XCTAssertEqual(MeetingExporter.personalAliases(["Speaker 2", "Olek", "Speaker"]), ["Olek"])
        XCTAssertNil(MeetingExporter.personalAliases(["Speaker 3"]))

        let context = try makeContext()
        let me = Contact(name: "Bob Recipient")
        me.speakerAliases = ["Speaker 2"]
        let other = Contact(name: "Somebody Else")
        other.speakerAliases = ["Speaker 2"]
        context.insert(me)
        context.insert(other)

        var meeting = archivedMeeting()
        meeting.segments = [ArchivedSegment(id: UUID(), speaker: "Speaker 2", text: "Hi", startTime: 0, endTime: 1)]
        meeting.participants = [ArchivedParticipant(name: "Olek Newman", aliases: ["Speaker 2"])]
        let imported = MeetingImporter.build(
            manifest(meeting),
            meetingID: UUID(),
            recipient: .init(contact: me),
            contacts: [me, other],
            in: context
        )

        XCTAssertEqual(imported.segments.first?.speaker, .other("Speaker 2"))
        XCTAssertEqual(imported.attendees.map(\.name), ["Olek Newman"], "a new contact, not a match on the label")
        XCTAssertEqual(imported.attendees.first?.speakerAliases, [])
    }

    // MARK: - Round trip

    /// Alice exports a meeting she had with Bob; Bob imports it. Alice's
    /// "Me" becomes Alice, Bob's name becomes Bob's "Me", every ID is new,
    /// and Alice's analysis stays with her.
    func testRoundTripCarriesTheRecordNotTheAnalysis() throws {
        let sender = try makeContext()
        let aliceThere = Contact(name: "Alice Sender", email: "alice@example.com")
        let bobThere = Contact(name: "Bob Recipient", email: "Bob@Example.com")
        sender.insert(aliceThere)
        sender.insert(bobThere)
        let original = Meeting(title: "Planning", date: Date(timeIntervalSince1970: 1_799_000_000), duration: 1800, status: .completed)
        sender.insert(original)
        original.attendees = [aliceThere, bobThere]
        original.sourceAppName = "Microsoft Teams"
        original.suppressedActionItems = ["alice's private deletion"]

        let mine = TranscriptSegment(speaker: .me, text: "I'll send the deck", startTime: 1, endTime: 3, isFinal: true)
        let bobs = TranscriptSegment(speaker: .other("Bob Recipient"), text: "I'll book the room", startTime: 4, endTime: 6, isFinal: true)
        let anon = TranscriptSegment(speaker: .numbered(2), text: "Sounds good", startTime: 7, endTime: 8, isFinal: true)
        for segment in [mine, bobs, anon] {
            sender.insert(segment)
            segment.meeting = original
        }
        let deck = ActionItem(text: "Send the deck", assignee: "Me")
        sender.insert(deck)
        deck.meeting = original
        let insight = MeetingInsight(summary: "Plans were made.", followUpQuestions: ["When?"], topics: ["Planning"])
        sender.insert(insight)
        insight.meeting = original
        let recap = ShareSessionSummary(sessionID: UUID(), startTime: 0, endTime: 60, narrative: "A slide deck.")
        sender.insert(recap)
        recap.meeting = original

        var from = alice
        from.contactID = aliceThere.id
        let (plan, attachments) = MeetingExporter.plan(
            for: original,
            options: .init(includeScreenshots: true, includeAudio: true),
            sender: from
        )
        XCTAssertTrue(attachments.isEmpty, "nothing on disk for an in-memory meeting")
        XCTAssertEqual(plan.meeting.segments?.map(\.speaker), ["Alice Sender", "Bob Recipient", "Speaker 2"])

        // Through the file format, so the decoded shape is what gets imported.
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("planning.greymeeting")
        try MeetingArchive.write(plan, attachments: attachments, to: file)
        let manifest = try MeetingArchive.readManifest(from: file)
        let json = try String(contentsOf: file, encoding: .isoLatin1)
        XCTAssertFalse(json.contains("Plans were made"), "the sender's summary stays behind")
        XCTAssertFalse(json.contains("Send the deck"), "the sender's tasks stay behind")
        XCTAssertFalse(json.contains("private deletion"))

        let recipient = try makeContext()
        let bob = Contact(name: "Bob Recipient", email: "bob@example.com")
        recipient.insert(bob)
        let newID = UUID()
        let imported = MeetingImporter.build(
            manifest,
            meetingID: newID,
            recipient: .init(contact: bob),
            contacts: [bob],
            in: recipient
        )
        try recipient.save()

        XCTAssertEqual(imported.id, newID)
        XCTAssertEqual(imported.status, .completed)
        XCTAssertEqual(imported.duration, 1800)
        XCTAssertEqual(imported.sourceAppName, "Microsoft Teams")
        XCTAssertTrue(imported.insights.isEmpty)
        XCTAssertTrue(imported.actionItems.isEmpty)
        XCTAssertTrue(imported.suppressedActionItems.isEmpty)

        let segments = imported.segments.sorted { $0.startTime < $1.startTime }
        XCTAssertEqual(segments.map(\.speaker), [.other("Alice Sender"), .me, .other("Speaker 2")])
        XCTAssertTrue(Set(segments.map(\.id)).isDisjoint(with: [mine.id, bobs.id, anon.id]))

        // Bob is the recipient's own contact; Alice is added, with her email.
        XCTAssertEqual(Set(imported.attendees.map(\.name)), ["Alice Sender", "Bob Recipient"])
        XCTAssertTrue(imported.attendees.contains { $0.id == bob.id })
        XCTAssertEqual(imported.attendees.first { $0.name == "Alice Sender" }?.email, "alice@example.com")
        XCTAssertEqual(try recipient.fetchCount(FetchDescriptor<Contact>()), 2)

        XCTAssertEqual(imported.sessionSummaries.first?.narrative, "A slide deck.")
        XCTAssertNotEqual(imported.sessionSummaries.first?.sessionID, recap.sessionID)
    }

    /// The sender's contact in the recipient's library, saved under another
    /// name: email first, then either side's speaker aliases.
    func testParticipantsMatchExistingContactsBeforeAddingNew() throws {
        let context = try makeContext()
        let byEmail = Contact(name: "Al Sender", email: "ALICE@example.com")
        let byAlias = Contact(name: "Charles Third")
        byAlias.speakerAliases = ["Charlie"]
        let byTheirAlias = Contact(name: "Dee")
        context.insert(byEmail)
        context.insert(byAlias)
        context.insert(byTheirAlias)

        var meeting = archivedMeeting()
        meeting.participants = [
            ArchivedParticipant(name: "Alice Sender", email: "alice@example.com", isSender: true),
            ArchivedParticipant(name: "Charlie"),
            ArchivedParticipant(name: "Deborah Fourth", aliases: ["Dee"]),
            ArchivedParticipant(name: "Eve New", email: "eve@example.com", aliases: ["Evie"]),
        ]
        let imported = MeetingImporter.build(
            manifest(meeting),
            meetingID: UUID(),
            recipient: .nobody,
            contacts: [byEmail, byAlias, byTheirAlias],
            in: context
        )

        let ids = Set(imported.attendees.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: [byEmail.id, byAlias.id, byTheirAlias.id]))
        XCTAssertEqual(imported.attendees.count, 4)
        let eve = imported.attendees.first { $0.name == "Eve New" }
        XCTAssertEqual(eve?.email, "eve@example.com")
        XCTAssertEqual(eve?.speakerAliases, ["Evie"])
    }

    /// The recipient recognised by email even when the sender saved them
    /// under another name — and their lines under that name become "Me".
    func testRecipientMatchedByEmail() throws {
        let context = try makeContext()
        let me = Contact(name: "Robert Recipient", email: "bob@example.com")
        context.insert(me)
        var meeting = archivedMeeting()
        meeting.participants = [ArchivedParticipant(name: "Bob R", email: "Bob@Example.com")]
        let imported = MeetingImporter.build(
            manifest(meeting),
            meetingID: UUID(),
            recipient: .init(contact: me),
            contacts: [me],
            in: context
        )
        XCTAssertEqual(imported.attendees.map(\.id), [me.id])
    }

    /// The same file twice: share-session IDs are unique across the store,
    /// so reusing the sender's would move the first import's recap onto the
    /// second.
    func testImportingTwiceKeepsBothCopiesWhole() throws {
        let context = try makeContext()
        var meeting = archivedMeeting()
        let session = UUID()
        meeting.sessionSummaries = [ArchivedSessionSummary(sessionID: session, startTime: 0, endTime: 30, narrative: "Shown")]
        meeting.segments = [ArchivedSegment(id: UUID(), speaker: "Alice Sender", text: "Hi", startTime: 0, endTime: 1)]

        let first = MeetingImporter.build(manifest(meeting), meetingID: UUID(), recipient: .nobody, contacts: [], in: context)
        let second = MeetingImporter.build(manifest(meeting), meetingID: UUID(), recipient: .nobody, contacts: [], in: context)
        try context.save()

        XCTAssertEqual(first.sessionSummaries.count, 1)
        XCTAssertEqual(second.sessionSummaries.count, 1)
        XCTAssertNotEqual(first.sessionSummaries.first?.sessionID, second.sessionSummaries.first?.sessionID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Meeting>()), 2)
    }

    func testFramesComeInOnlyWithTheirImages() throws {
        let context = try makeContext()
        var meeting = archivedMeeting()
        let session = UUID()
        meeting.screenFrames = [
            ArchivedFrame(sessionID: session, sequence: 0, timestamp: 5, imagePath: "frames/abcd1234/000000.jpg", analysisState: "pendingVision"),
            ArchivedFrame(sessionID: session, sequence: 1, timestamp: 9, imagePath: "frames/abcd1234/000001.jpg"),
            ArchivedFrame(sessionID: session, sequence: 2, timestamp: 12, imagePath: "../outside.jpg"),
        ]
        let files: [MeetingArchiveManifest.FileEntry] = [
            .init(path: "frames/abcd1234/000000.jpg", size: 10),
            .init(path: "../outside.jpg", size: 10),
        ]
        let imported = MeetingImporter.build(manifest(meeting, files: files), meetingID: UUID(), recipient: .nobody, contacts: [], in: context)

        XCTAssertEqual(imported.screenFrames.map(\.imagePath), ["frames/abcd1234/000000.jpg"])
        XCTAssertEqual(imported.screenFrames.first?.analysisState, .ocrOnly, "the sender's vision queue isn't picked up")
        XCTAssertNotEqual(imported.screenFrames.first?.sessionID, session)
    }

    /// A file that still says "Me" means the sender, never the recipient.
    func testLegacyMeLabelMeansTheSender() throws {
        let context = try makeContext()
        var meeting = archivedMeeting()
        meeting.segments = [ArchivedSegment(id: UUID(), speaker: "Me", text: "Hello", startTime: 0, endTime: 1)]
        let imported = MeetingImporter.build(manifest(meeting), meetingID: UUID(), recipient: .nobody, contacts: [], in: context)
        XCTAssertEqual(imported.segments.first?.speaker, .other("Alice Sender"))
    }

    func testExistingCopyFindsTheSendersOwnMeeting() throws {
        let context = try makeContext()
        let own = Meeting(title: "Mine", status: .completed)
        context.insert(own)
        try context.save()
        var archived = archivedMeeting()
        archived.id = own.id
        XCTAssertEqual(MeetingImporter.existingCopy(of: archived, in: context)?.id, own.id)
        XCTAssertNil(MeetingImporter.existingCopy(of: archivedMeeting(), in: context))
    }
}
