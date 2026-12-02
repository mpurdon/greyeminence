import SwiftUI
import SwiftData

/// Imports an audio or video recording as a meeting: shows what the file
/// holds, lets the title and date be corrected, then extracts the audio
/// (and, for a video, optionally screenshots) and queues transcription.
struct RecordingImportSheet: View {
    let url: URL
    /// Select the new meeting in the main window.
    let onOpen: (Meeting) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    /// The same switch as Settings → Screen Share → Imported Video.
    @AppStorage(ScreenShareSettings.importVideoFramesKey) private var includeFrames = false

    private enum Phase {
        case loading
        case ready(RecordingMedia.Info)
        case importing(RecordingMedia.Info)
        case failed(String)
    }

    @State private var phase: Phase = .loading
    @State private var title = ""
    @State private var date = Date.now
    @State private var progress = "Importing\u{2026}"

    var body: some View {
        VStack(spacing: 0) {
            Text("Import Recording")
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
        .frame(width: 460, height: 440)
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
        case .ready(let info), .importing(let info):
            details(info)
                .disabled(isImporting)
        }
    }

    private func details(_ info: RecordingMedia.Info) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Title", text: $title)
                    .textFieldStyle(.roundedBorder)
                DatePicker("Recorded", selection: $date)
                Text(summary(info))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if info.hasVideo {
                Toggle(isOn: $includeFrames) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keep screenshots from the video")
                        Text("Samples the picture and keeps the frames that changed, with on-device text recognition. Off by default (Settings \u{2192} Screen Share). Frames aren\u{2019}t sent to Claude until you choose Analyze in the meeting.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }

            VStack(alignment: .leading, spacing: 6) {
                note(
                    "The audio is transcribed on this Mac, which takes roughly 20 minutes per hour of audio. The summary, open questions and action items are written afterwards, using one analysis call.",
                    systemImage: "waveform"
                )
                note(
                    "A recording is one mixed track, so voices come in as Speaker 1, Speaker 2\u{2026}. Rename them in the meeting.",
                    systemImage: "person.2"
                )
            }
        }
    }

    private func note(_ text: String, systemImage: String) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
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
            case .ready(let info):
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { run(info) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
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

    private func summary(_ info: RecordingMedia.Info) -> String {
        var parts = [info.hasVideo ? "Video" : "Audio"]
        parts.append(Duration.seconds(info.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
        if info.fileSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func load() async {
        phase = .loading
        do {
            let info = try await RecordingMedia.probe(url)
            title = info.title
            date = info.date
            phase = .ready(info)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func run(_ info: RecordingMedia.Info) {
        phase = .importing(info)
        let options = RecordingImporter.Options(
            title: title.trimmingCharacters(in: .whitespaces),
            date: date,
            includeVideoFrames: includeFrames && info.hasVideo
        )
        Task { @MainActor in
            do {
                let meeting = try await RecordingImporter.importRecording(
                    from: url, info: info, options: options, into: modelContext
                ) { stage in
                    switch stage {
                    case .audio(let fraction):
                        progress = "Extracting audio\u{2026} \(Int(fraction * 100))%"
                    case .frames(let fraction):
                        progress = "Capturing screenshots\u{2026} \(Int(fraction * 100))%"
                    case .saving:
                        progress = "Saving\u{2026}"
                    }
                }
                onOpen(meeting)
                dismiss()
                TransientActivityCoordinator.shared.flash("Imported \u{201C}\(meeting.title)\u{201D} \u{2014} transcribing")
            } catch {
                LogManager.send("Recording import failed: \(error.localizedDescription)", category: .general, level: .error)
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
