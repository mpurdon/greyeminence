import SwiftUI
import SwiftData

/// Shows what a `.greymeeting` file holds and imports it on confirmation.
struct MeetingImportSheet: View {
    let url: URL
    /// Select a meeting in the main window: the new import, or the copy
    /// already in the library.
    let onOpen: (Meeting) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("recordingRetentionDays") private var retentionDays = 0
    @AppStorage("myContactID") private var myContactIDString = ""
    /// Analyse each import as soon as it's in. Remembered: whoever turns it
    /// off once probably wants it off.
    @AppStorage("analyzeImportedMeetings") private var analyzeAfterImport = true

    private enum Phase {
        case loading
        case ready(MeetingArchiveManifest, existing: Meeting?)
        case importing(MeetingArchiveManifest)
        case failed(String)
    }

    @State private var phase: Phase = .loading
    @State private var progress = "Importing\u{2026}"

    var body: some View {
        VStack(spacing: 0) {
            Text("Import Meeting")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            Divider()
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            Divider()
            footer
        }
        .frame(width: 460, height: 480)
        .interactiveDismissDisabled(isImporting)
        .task(id: url) { await load() }
    }

    private var isImporting: Bool {
        if case .importing = phase { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Reading \(url.lastPathComponent)\u{2026}")
                .controlSize(.small)
        case .failed(let message):
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn\u{2019}t import \(url.lastPathComponent)")
                        .font(.callout.weight(.semibold))
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        case .ready(let manifest, let existing):
            details(manifest, existing: existing)
        case .importing(let manifest):
            details(manifest, existing: nil)
                .disabled(true)
        }
    }

    private func details(_ manifest: MeetingArchiveManifest, existing: Meeting?) -> some View {
        let meeting = manifest.meeting
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.title)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle(meeting))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let sender = manifest.exportedBy {
                    Text("Shared by \(sender)\(manifest.exportedAt.map { " on \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("IN THIS FILE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(inventory(manifest), id: \.self) { line in
                    Label(line, systemImage: "checkmark")
                        .font(.callout)
                }
            }

            Toggle(isOn: $analyzeAfterImport) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Analyze with my settings after importing")
                    Text("The file has no summary or action items: those are written for one person. This writes yours, using one analysis call, like Reanalyze.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)

            if let existing {
                note(
                    "This meeting is already in your library as \u{201C}\(existing.title)\u{201D}. Importing again adds a second copy.",
                    systemImage: "doc.on.doc",
                    tint: .orange
                )
            }
            if let retention = retentionWarning(manifest) {
                note(retention, systemImage: "clock.arrow.circlepath", tint: .secondary)
            }
            if myContactIDString.isEmpty {
                note(
                    "Set up My Profile in Settings so lines you spoke in this meeting show as \u{201C}Me\u{201D}.",
                    systemImage: "person.crop.circle.badge.questionmark",
                    tint: .secondary
                )
            }
        }
    }

    private func note(_ text: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
        .font(.callout)
    }

    private var footer: some View {
        HStack {
            if isImporting {
                ProgressView()
                    .controlSize(.small)
                Text(progress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            switch phase {
            case .ready(let manifest, let existing):
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let existing {
                    Button("Show Existing") {
                        onOpen(existing)
                        dismiss()
                    }
                    Button("Import Copy") { run(manifest) }
                } else {
                    Button("Import") { run(manifest) }
                        .keyboardShortcut(.defaultAction)
                }
            case .importing:
                Button("Cancel") {}
                    .disabled(true)
            case .loading, .failed:
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }

    private func subtitle(_ meeting: ArchivedMeeting) -> String {
        var parts = [meeting.date.formatted(date: .abbreviated, time: .shortened)]
        if let duration = meeting.duration, duration > 0 {
            parts.append(Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        }
        if let app = meeting.sourceAppName { parts.append(app) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func inventory(_ manifest: MeetingArchiveManifest) -> [String] {
        let meeting = manifest.meeting
        var lines: [String] = []
        let segments = meeting.segments?.count ?? 0
        let speakers = Set((meeting.segments ?? []).map(\.speaker)).count
        lines.append("Transcript: \(segments) line\(segments == 1 ? "" : "s"), \(speakers) speaker\(speakers == 1 ? "" : "s")")
        if let participants = meeting.participants, !participants.isEmpty {
            let names = participants.prefix(4).map(\.name).joined(separator: ", ")
            let more = participants.count > 4 ? " and \(participants.count - 4) more" : ""
            lines.append("Participants: \(names)\(more)")
        }
        if let frames = meeting.screenFrames, !frames.isEmpty {
            lines.append("\(frames.count) screenshot\(frames.count == 1 ? "" : "s")")
        } else if let recaps = meeting.sessionSummaries, !recaps.isEmpty {
            lines.append("\(recaps.count) screen-share recap\(recaps.count == 1 ? "" : "s"), without screenshots")
        }
        if !(meeting.micAudio ?? []).isEmpty || !(meeting.systemAudio ?? []).isEmpty {
            lines.append("Audio")
        }
        if manifest.attachedBytes > 0 {
            lines.append(ByteCountFormatter.string(fromByteCount: Int64(manifest.attachedBytes), countStyle: .file) + " of files")
        }
        return lines
    }

    /// The retention sweep deletes a meeting's recording folder — audio and
    /// screenshots both — once the meeting is older than the setting, at the
    /// next launch. An old meeting imported with either would lose them.
    private func retentionWarning(_ manifest: MeetingArchiveManifest) -> String? {
        guard retentionDays > 0, manifest.attachedBytes > 0 else { return nil }
        let meeting = manifest.meeting
        let finished = meeting.date.addingTimeInterval(meeting.duration ?? 0)
        guard finished < Date.now.addingTimeInterval(-Double(retentionDays) * 86_400) else { return nil }
        return "This meeting is older than your \(retentionDays)-day recording retention, so its audio and screenshots will be removed the next time Grey Eminence starts. The transcript and summary stay."
    }

    private func load() async {
        phase = .loading
        do {
            let manifest = try await MeetingImporter.preview(url)
            phase = .ready(manifest, existing: MeetingImporter.existingCopy(of: manifest.meeting, in: modelContext))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func run(_ manifest: MeetingArchiveManifest) {
        phase = .importing(manifest)
        Task { @MainActor in
            do {
                progress = "Importing\u{2026}"
                let meeting = try await MeetingImporter.importMeeting(from: url, manifest: manifest, into: modelContext)
                // Searchable in Ask, like a meeting recorded here. Before the
                // meeting opens, so its header doesn't offer to index it.
                progress = "Indexing for search\u{2026}"
                _ = await EmbeddingBackfillService.indexSingleMeeting(meeting)
                // Runs once the meeting is on screen; see MeetingIntelligenceView.
                if analyzeAfterImport, !meeting.segments.isEmpty {
                    MeetingTransferCenter.shared.requestAnalysis(of: meeting.id)
                }
                onOpen(meeting)
                dismiss()
                TransientActivityCoordinator.shared.flash("Imported \u{201C}\(meeting.title)\u{201D}")
            } catch {
                LogManager.send("Meeting import failed: \(error.localizedDescription)", category: .general, level: .error)
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
