import Foundation
import Observation

/// Voice-dynamics reports on disk and the one analysis in flight.
///
/// An experiment, off unless turned on in Settings → Audio. Nothing here
/// runs by itself: the analysis starts from the button in a meeting's
/// Voice Dynamics section, one meeting at a time, and refuses to start, or
/// stops, while a recording is live so a call keeps the machine.
@Observable
@MainActor
final class VoiceDynamicsStore {
    static let shared = VoiceDynamicsStore()

    static let enabledKey = "experiment.voiceDynamics"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// The meeting being analysed, and how far through its audio.
    private(set) var running: (meetingID: UUID, fraction: Double)?
    private(set) var errors: [UUID: String] = [:]
    private(set) var revision = 0

    @ObservationIgnored private var reports: [UUID: VoiceDynamicsReport?] = [:]
    @ObservationIgnored private var task: Task<VoiceDynamicsReport, any Error>?
    @ObservationIgnored private weak var recordingViewModel: RecordingViewModel?

    private init() {}

    func configure(recordingViewModel: RecordingViewModel) {
        self.recordingViewModel = recordingViewModel
    }

    var isRecordingLive: Bool { (recordingViewModel?.state ?? .idle) != .idle }

    func report(for meetingID: UUID) -> VoiceDynamicsReport? {
        _ = revision
        if let cached = reports[meetingID] { return cached }
        let loaded = StorageManager.shared.loadVoiceDynamics(for: meetingID)
        reports[meetingID] = loaded
        return loaded
    }

    func isRunning(_ meetingID: UUID) -> Bool { running?.meetingID == meetingID }
    func progress(for meetingID: UUID) -> Double? { running?.meetingID == meetingID ? running?.fraction : nil }
    func error(for meetingID: UUID) -> String? { errors[meetingID] }

    /// Whether the report was measured on the transcript as it is now.
    func isStale(_ report: VoiceDynamicsReport, meeting: Meeting) -> Bool {
        report.fingerprint != VoiceDynamicsReport.fingerprint(of: Self.lines(for: meeting))
    }

    func analyse(_ meeting: Meeting) {
        let meetingID = meeting.id
        guard running == nil else { return }
        guard !isRecordingLive else {
            errors[meetingID] = "A recording is running. Voice dynamics waits until the call is over."
            return
        }
        let lines = Self.lines(for: meeting)
        guard !lines.isEmpty else {
            errors[meetingID] = "This meeting has no transcript to measure."
            return
        }
        let storage = StorageManager.shared
        let sourceID = meeting.audioSourceMeetingID ?? meetingID
        let input = VoiceDynamicsAnalyzer.Input(
            meetingID: meetingID,
            lines: lines,
            micBase: storage.micAudioURL(for: sourceID),
            systemBase: storage.systemAudioURL(for: sourceID),
            audioOffset: meeting.audioStartOffset,
            meetingDuration: meeting.duration
        )
        errors[meetingID] = nil
        running = (meetingID, 0)
        LogManager.send("Voice dynamics: analysing \(lines.count) lines", category: .audio, meetingID: meetingID)

        // Detached at utility priority: the work is CPU-bound and must not
        // inherit the main actor or compete with anything the user is doing.
        let work = Task.detached(priority: .utility) {
            try await VoiceDynamicsAnalyzer.run(
                input,
                progress: { fraction in
                    Task { @MainActor in VoiceDynamicsStore.shared.updateProgress(fraction, for: meetingID) }
                },
                shouldStop: { await MainActor.run { VoiceDynamicsStore.shared.isRecordingLive } }
            )
        }
        task = work
        Task {
            defer {
                running = nil
                task = nil
            }
            do {
                let report = try await work.value
                StorageManager.shared.saveVoiceDynamics(report, for: meetingID)
                reports[meetingID] = report
                revision += 1
            } catch {
                errors[meetingID] = error.localizedDescription
                LogManager.send("Voice dynamics stopped: \(error.localizedDescription)", category: .audio, level: .warning, meetingID: meetingID)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func dismissError(for meetingID: UUID) { errors[meetingID] = nil }

    func forget(_ meetingID: UUID) {
        try? FileManager.default.removeItem(at: StorageManager.shared.voiceDynamicsURL(for: meetingID))
        reports[meetingID] = nil
        errors[meetingID] = nil
    }

    private func updateProgress(_ fraction: Double, for meetingID: UUID) {
        guard running?.meetingID == meetingID else { return }
        running = (meetingID, fraction)
    }

    static func lines(for meeting: Meeting) -> [VoiceDynamicsReport.Line] {
        meeting.segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.endTime > $0.startTime }
            .sorted { $0.startTime < $1.startTime }
            .map { segment in
                let speaker = segment.speaker
                return VoiceDynamicsReport.Line(
                    id: segment.id,
                    speakerName: speaker.displayName,
                    isMe: speaker.isMe,
                    start: segment.startTime,
                    end: segment.endTime,
                    text: segment.text
                )
            }
    }
}
