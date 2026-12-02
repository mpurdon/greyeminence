import SwiftUI

/// Choose what goes into a `.greymeeting` file, then save it.
///
/// The record always goes: transcript, participants, the meeting's details
/// and screen-share recaps. The analysis stays behind — the recipient's copy
/// writes its own. The screenshots are on by default, since they are the
/// part a reader misses most; the audio is off, since it is most of the
/// file's size and the recipient can read along without it.
struct MeetingExportSheet: View {
    let meeting: Meeting

    @Environment(\.dismiss) private var dismiss

    @State private var contents: MeetingExporter.Contents?
    @State private var sender: MeetingExporter.Sender?
    @State private var includeScreenshots = true
    @State private var includeAudio = false

    private var options: MeetingExporter.Options {
        MeetingExporter.Options(
            includeScreenshots: includeScreenshots && (contents?.screenshotCount ?? 0) > 0,
            includeAudio: includeAudio && contents?.audioUnavailableReason == nil
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Export Meeting")
                    .font(.headline)
                Text("Saves \u{201C}\(meeting.title)\u{201D} as a file anyone running Grey Eminence can import as a meeting of their own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                always
                if let contents { optional(contents) } else { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Spacer(minLength: 0)
            Divider()
            footer
        }
        .frame(width: 440, height: 440)
        .task {
            contents = MeetingExporter.contents(of: meeting)
            sender = MeetingExporter.sender(in: meeting.modelContext)
        }
    }

    private var always: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ALWAYS INCLUDED")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Label("Transcript (\(meeting.segments.count) segments) and speaker names", systemImage: "text.bubble")
            Label("Participants, with you listed as the sender", systemImage: "person.2")
            Label("Title, date, length and the app the call was in", systemImage: "info.circle")
            if !meeting.sessionSummaries.isEmpty {
                Label("Screen-share recaps (\(meeting.sessionSummaries.count))", systemImage: "rectangle.on.rectangle")
            }
            Text("Your summary and action items stay with you: they\u{2019}re written for you, so the recipient\u{2019}s Grey Eminence writes its own. Your lines go out under your name.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let sender, sender.contactID != nil, sender.email == nil {
                Text("Your contact in People has no email. Add one so their Grey Eminence can match you to the contact they already have for you.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func optional(_ contents: MeetingExporter.Contents) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ALSO INCLUDE")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            // A part the meeting doesn't have shows unticked, not ticked and greyed.
            Toggle(isOn: contents.screenshotCount > 0 ? $includeScreenshots : .constant(false)) {
                optionLabel(
                    contents.screenshotCount > 0
                        ? "Screenshots (\(contents.screenshotCount))"
                        : "Screenshots",
                    detail: contents.screenshotCount > 0
                        ? Self.size(contents.screenshotBytes)
                        : "None captured in this meeting"
                )
            }
            .disabled(contents.screenshotCount == 0)
            Toggle(isOn: contents.audioUnavailableReason == nil ? $includeAudio : .constant(false)) {
                optionLabel(
                    "Audio",
                    detail: contents.audioUnavailableReason
                        ?? "\(Self.size(contents.audioBytes)) \u{2014} lets them play back any line"
                )
            }
            .disabled(contents.audioUnavailableReason != nil)
        }
        .toggleStyle(.checkbox)
    }

    private func optionLabel(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Text(estimate)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Export\u{2026}") { export() }
                .keyboardShortcut(.defaultAction)
                .disabled(contents == nil)
        }
        .padding()
    }

    private var estimate: String {
        guard let contents else { return "" }
        var bytes: UInt64 = 0
        if options.includeScreenshots { bytes += contents.screenshotBytes }
        if options.includeAudio { bytes += contents.audioBytes }
        return bytes > 0 ? "About \(Self.size(bytes))" : "Under 1 MB"
    }

    /// Save panel first, then dismiss and run the export behind the status
    /// bar, so a large file doesn't hold the sheet open.
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [MeetingArchive.utType]
        panel.nameFieldStringValue = ExportFilename.suggested(
            title: meeting.title,
            date: meeting.date,
            suffix: "shared",
            fileExtension: MeetingArchive.fileExtension
        )
        panel.title = "Export Meeting"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let meeting = meeting
        let options = options
        dismiss()
        Task { @MainActor in
            do {
                try await TransientActivityCoordinator.shared.runAsync("Exporting \u{201C}\(meeting.title)\u{201D}\u{2026}") {
                    try await MeetingExporter.export(meeting, options: options, to: url)
                }
                TransientActivityCoordinator.shared.flash("Exported \u{201C}\(meeting.title)\u{201D}")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                LogManager.send("Meeting export failed: \(error.localizedDescription)", category: .general, level: .error, meetingID: meeting.id)
                let alert = NSAlert()
                alert.messageText = "Couldn\u{2019}t export the meeting"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
