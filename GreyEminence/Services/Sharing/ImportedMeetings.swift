import Foundation

/// Where each imported meeting came from, library-wide.
///
/// A sidecar rather than a field on `Meeting`: a schema version would make
/// every older build wipe the new rows on launch (see SchemaVersions), and
/// this is only provenance. Keyed by the imported meeting's ID; an entry
/// whose meeting has since been deleted is harmless and simply never matches.
struct ImportedMeetingIndex: Codable, Sendable, Equatable {
    var entries: [String: Entry]?

    struct Entry: Codable, Sendable, Equatable {
        /// The meeting's ID in the sender's library.
        var originalMeetingID: UUID?
        var exportedBy: String?
        var exportedAt: Date?
        var importedAt: Date?
    }

    func entry(for meetingID: UUID) -> Entry? {
        entries?[meetingID.uuidString]
    }

    /// Imported meetings that came from the same meeting in someone's library.
    func importedIDs(forOriginal originalID: UUID) -> [UUID] {
        (entries ?? [:]).compactMap { key, entry in
            entry.originalMeetingID == originalID ? UUID(uuidString: key) : nil
        }
    }

    mutating func record(_ entry: Entry, for meetingID: UUID) {
        var all = entries ?? [:]
        all[meetingID.uuidString] = entry
        entries = all
    }
}

/// The index, held in memory for views that ask on every render, and the one
/// place that writes it.
@Observable
@MainActor
final class ImportedMeetings {
    static let shared = ImportedMeetings()

    private(set) var index: ImportedMeetingIndex

    private init() {
        index = StorageManager.shared.loadImportedMeetings()
    }

    func entry(for meetingID: UUID) -> ImportedMeetingIndex.Entry? {
        index.entry(for: meetingID)
    }

    func isImported(_ meetingID: UUID) -> Bool {
        entry(for: meetingID) != nil
    }

    func record(_ entry: ImportedMeetingIndex.Entry, for meetingID: UUID) {
        index.record(entry, for: meetingID)
        StorageManager.shared.saveImportedMeetings(index)
    }
}
