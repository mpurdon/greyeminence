import Foundation
import UniformTypeIdentifiers

/// A meeting packed into one file so another copy of Grey Eminence can open
/// it as a meeting: `<title>.greymeeting`.
///
/// It carries the record — what was said and shown, who was there, when —
/// and not the sender's analysis. Action items are picked for one person and
/// a summary follows that person's prompts and model, so the recipient's copy
/// analyses the meeting for itself.
///
/// Layout: an 8-byte magic, the manifest's length as a little-endian
/// `UInt64`, the manifest as JSON, then each attached file's bytes back to
/// back, in the order `manifest.files` lists them.
///
/// Why not a zip or a package: Foundation can't read a zip, and a package is
/// a folder, which email and chat mangle. This streams, needs no dependency,
/// and is checked whole — sizes add up to the file's length, every path is
/// one the manifest's rows use — before anything touches the store.
enum MeetingArchive {
    static let fileExtension = "greymeeting"
    static let typeIdentifier = "com.greyeminence.meeting"

    static var utType: UTType {
        UTType(exportedAs: typeIdentifier, conformingTo: .data)
    }

    static let magic = Data("GREYMTG\u{1}".utf8)

    /// The format this build writes, and the newest it reads. Bumped only for
    /// a change an older build can't read safely: an additive change is a
    /// new Optional field, which an older build ignores.
    static let formatVersion = 1

    /// A manifest is text: even a long meeting with every screenshot's OCR
    /// is a few megabytes. Anything near this is not a file we wrote.
    static let maxManifestBytes: UInt64 = 64 << 20

    private static let headerLength = UInt64(magic.count + MemoryLayout<UInt64>.size)
    private static let copyBufferSize = 1 << 20

    enum ArchiveError: LocalizedError, Equatable {
        case notAMeetingFile
        case newerFormat(Int)
        case damaged(String)
        case unsafePath(String)
        case sourceChanged(String)

        var errorDescription: String? {
            switch self {
            case .notAMeetingFile:
                "This isn\u{2019}t a Grey Eminence meeting file."
            case .newerFormat:
                "This meeting was exported by a newer version of Grey Eminence. Update to import it."
            case .damaged(let detail):
                "The meeting file is damaged or incomplete (\(detail))."
            case .unsafePath(let path):
                "The meeting file refers to a file it may not write: \(path)"
            case .sourceChanged(let path):
                "\(path) changed while it was being exported. Try again."
            }
        }
    }

    // MARK: - Writing

    /// One file to append after the manifest: where it is on disk, and the
    /// path it is stored under (relative to a meeting's recording folder).
    struct Attachment: Sendable, Equatable {
        let source: URL
        let path: String
    }

    /// Write `manifest` and `attachments` to `url`, replacing anything there.
    /// `manifest.files` is filled in here from the attachments' sizes, so the
    /// listing can't disagree with what follows it. A partial file is
    /// removed on failure.
    static func write(_ manifest: MeetingArchiveManifest, attachments: [Attachment], to url: URL) throws {
        let fm = FileManager.default
        var manifest = manifest
        manifest.files = try attachments.map { attachment in
            let size = try fm.attributesOfItem(atPath: attachment.source.path)[.size] as? NSNumber
            return .init(path: attachment.path, size: size?.uint64Value ?? 0)
        }
        let json = try encoder.encode(manifest)

        try? fm.removeItem(at: url)
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        do {
            let out = try FileHandle(forWritingTo: url)
            defer { try? out.close() }
            try out.write(contentsOf: magic)
            try out.write(contentsOf: withUnsafeBytes(of: UInt64(json.count).littleEndian) { Data($0) })
            try out.write(contentsOf: json)
            for (attachment, entry) in zip(attachments, manifest.files ?? []) {
                let input = try FileHandle(forReadingFrom: attachment.source)
                defer { try? input.close() }
                var copied: UInt64 = 0
                while let chunk = try input.read(upToCount: copyBufferSize), !chunk.isEmpty {
                    try out.write(contentsOf: chunk)
                    copied += UInt64(chunk.count)
                }
                // A file that grew or shrank since it was measured would shift
                // every file after it.
                guard copied == entry.size else { throw ArchiveError.sourceChanged(entry.path) }
            }
        } catch {
            try? fm.removeItem(at: url)
            throw error
        }
    }

    // MARK: - Reading

    /// The manifest alone — enough to preview an import. Also checks that the
    /// listed files account for exactly the rest of the file, so a truncated
    /// download is caught before the user is asked anything.
    static func readManifest(from url: URL) throws -> MeetingArchiveManifest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let (manifest, _) = try readHeader(from: input, fileSize: fileSize(of: url))
        return manifest
    }

    /// Unpack every attached file into `directory`, each at its stored path.
    /// Only paths the manifest's rows refer to are accepted, and each must be
    /// a plain relative path, so a file can't be steered outside `directory`
    /// or over a sidecar the app keeps there.
    static func extractFiles(from url: URL, into directory: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let (manifest, _) = try readHeader(from: input, fileSize: fileSize(of: url))
        let allowed = manifest.meeting.referencedPaths
        let fm = FileManager.default
        for entry in manifest.files ?? [] {
            guard allowed.contains(entry.path), isSafeRelativePath(entry.path) else {
                throw ArchiveError.unsafePath(entry.path)
            }
            let destination = directory.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: destination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
            }
            let out = try FileHandle(forWritingTo: destination)
            defer { try? out.close() }
            var remaining = entry.size
            while remaining > 0 {
                let count = Int(min(UInt64(copyBufferSize), remaining))
                guard let chunk = try input.read(upToCount: count), chunk.count == count else {
                    throw ArchiveError.damaged("\(entry.path) is cut short")
                }
                try out.write(contentsOf: chunk)
                remaining -= UInt64(count)
            }
        }
    }

    /// A path of one or more plain names: no root, no `.` or `..`, nothing a
    /// file system would read as anything but a name.
    static func isSafeRelativePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.count <= 4 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return components.allSatisfy { component in
            !component.isEmpty && component != "." && component != ".."
                && !component.hasPrefix(".")
                && component.unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    private static func readHeader(from input: FileHandle, fileSize: UInt64) throws -> (MeetingArchiveManifest, UInt64) {
        guard fileSize >= headerLength,
              let head = try input.read(upToCount: Int(headerLength)),
              head.count == Int(headerLength),
              head.prefix(magic.count) == magic else {
            throw ArchiveError.notAMeetingFile
        }
        let length = head.suffix(MemoryLayout<UInt64>.size).withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))
        }
        guard length > 0, length <= maxManifestBytes, headerLength + length <= fileSize else {
            throw ArchiveError.damaged("bad manifest length")
        }
        guard let json = try input.read(upToCount: Int(length)), json.count == Int(length) else {
            throw ArchiveError.damaged("manifest is cut short")
        }

        // The version first, on its own, so a newer file is refused with a
        // useful message rather than whatever its new shape fails to decode as.
        struct VersionProbe: Decodable { let formatVersion: Int }
        guard let probe = try? decoder.decode(VersionProbe.self, from: json) else {
            throw ArchiveError.notAMeetingFile
        }
        guard probe.formatVersion <= formatVersion else {
            throw ArchiveError.newerFormat(probe.formatVersion)
        }
        let manifest: MeetingArchiveManifest
        do {
            manifest = try decoder.decode(MeetingArchiveManifest.self, from: json)
        } catch {
            throw ArchiveError.damaged("manifest unreadable")
        }

        let payload = (manifest.files ?? []).reduce(UInt64(0)) { $0 + $1.size }
        guard headerLength + length + payload == fileSize else {
            throw ArchiveError.damaged("expected \(headerLength + length + payload) bytes, found \(fileSize)")
        }
        return (manifest, headerLength + length)
    }

    private static func fileSize(of url: URL) throws -> UInt64 {
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        return size?.uint64Value ?? 0
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// What a `.greymeeting` file says about itself and the meeting in it: the
/// meeting's details, its participants and transcript, and the list of
/// attached files.
///
/// Every field a later version might drop or add is Optional: a defaulted
/// non-optional still makes synthesized decoding require the key, and a
/// file that won't decode is a meeting that can't be imported.
struct MeetingArchiveManifest: Codable, Sendable {
    var formatVersion: Int
    var exportedAt: Date?
    /// The sender's name. Their own lines in the transcript carry it in
    /// place of "Me", which on the recipient's Mac would mean the recipient.
    var exportedBy: String?
    var appVersion: String?
    var meeting: ArchivedMeeting
    /// The attached files, in the order their bytes follow the manifest.
    var files: [FileEntry]?

    struct FileEntry: Codable, Sendable, Equatable {
        /// Relative to the meeting's recording folder, e.g. `mic.part001.m4a`
        /// or `frames/1a2b3c4d/000042.jpg`.
        var path: String
        var size: UInt64
    }

    var attachedBytes: UInt64 {
        (files ?? []).reduce(0) { $0 + $1.size }
    }
}

struct ArchivedMeeting: Codable, Sendable {
    /// The meeting's ID in the sender's library. The import gets a new one;
    /// this is kept to recognise the same meeting arriving twice.
    var id: UUID
    var title: String
    var date: Date
    var duration: TimeInterval?
    var generatedTitle: String?
    var transcriptionModel: String?
    var sourceAppBundleID: String?
    var sourceAppName: String?
    var calendarEventTitle: String?
    var seriesID: UUID?
    var seriesTitle: String?
    /// Everyone invited, plus the sender, who is always listed.
    var participants: [ArchivedParticipant]?
    var segments: [ArchivedSegment]?
    var screenFrames: [ArchivedFrame]?
    var sessionSummaries: [ArchivedSessionSummary]?
    /// Audio chunk paths in timeline order (`mic.m4a`, `mic.part001.m4a`, …).
    var micAudio: [String]?
    var systemAudio: [String]?

    /// Every attached-file path a row refers to — the only paths an import
    /// will write.
    var referencedPaths: Set<String> {
        Set((micAudio ?? []) + (systemAudio ?? []) + (screenFrames ?? []).map(\.imagePath))
    }
}

/// A person in the meeting, as the sender's library knows them. Email is
/// the only identity that holds across libraries; names and aliases are the
/// fallback.
struct ArchivedParticipant: Codable, Sendable, Equatable {
    var name: String
    var email: String?
    /// Who exported the meeting. Their transcript lines carry `name`.
    var isSender: Bool?
    /// Invited but not there.
    var isAbsent: Bool?
    /// Other names the sender's library knows this person by (speaker
    /// aliases), so the recipient can match a contact saved differently.
    var aliases: [String]?

    /// Every name this person goes by, for matching.
    var names: [String] { [name] + (aliases ?? []) }
}

struct ArchivedSegment: Codable, Sendable {
    var id: UUID
    /// The display name: the sender's own lines carry the sender's name.
    var speaker: String
    var text: String
    var startTime: TimeInterval
    var endTime: TimeInterval
    var isFinal: Bool?
    var confidence: Float?
    var micLevel: Float?
    var isEdited: Bool?
    var originalText: String?
    var originalSpeaker: String?
}

struct ArchivedFrame: Codable, Sendable {
    var sessionID: UUID
    var sequence: Int
    var timestamp: TimeInterval
    var capturedAt: Date?
    var imagePath: String
    var windowTitle: String?
    var ocrText: String?
    var dedupeHash: Int64?
    var isVisualOnlyChange: Bool?
    var observation: String?
    var contentType: String?
    var keyEntities: [String]?
    var analysisState: String?
    var analysisModelIdentifier: String?
}

struct ArchivedSessionSummary: Codable, Sendable {
    var sessionID: UUID
    var windowTitle: String?
    var startTime: TimeInterval
    var endTime: TimeInterval
    var narrative: String
    var keyMomentsJSON: String?
    var entities: [String]?
    var modelIdentifier: String?
    var createdAt: Date?
}
