import SwiftUI

/// Experimental: how the meeting's voices moved. Shown when the experiment
/// is on in Settings → Audio; measures only when its button is clicked.
struct VoiceDynamicsSection: View {
    let meeting: Meeting
    /// Scrolls the transcript to a line.
    var onJumpToSegment: ((UUID) -> Void)?

    private var store: VoiceDynamicsStore { .shared }
    @State private var isStale = false

    var body: some View {
        let report = store.report(for: meeting.id)
        VStack(alignment: .leading, spacing: 12) {
            header(report)
            if let error = store.error(for: meeting.id) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") { store.dismissError(for: meeting.id) }
                        .font(.caption).buttonStyle(.plain).foregroundStyle(.blue)
                }
            }
            if let report {
                if isStale {
                    Text("The transcript has changed since this was measured. Run it again to match.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                VoiceDynamicsTalkTable(speakers: report.speakers)
                if report.audioMeasured, !report.segments.isEmpty {
                    VoiceDynamicsEnergyChart(report: report)
                    VoiceDynamicsMomentsList(moments: report.moments, speakers: report.speakers, onJump: onJumpToSegment)
                } else if !report.audioMeasured {
                    Text("The audio for this meeting is no longer on disk, so only talk time, pace and turns were measured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                footnote(report)
            } else if !store.isRunning(meeting.id) {
                Text("Measures talk share, pace, turns and interruptions from the transcript, and each speaker's vocal energy (pitch, loudness and pace against their own norm) from the recorded audio. Runs on this Mac's CPU, only when you click.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: "\(meeting.id)|\(meeting.segments.count)|\(report?.generatedAt.timeIntervalSince1970 ?? 0)") {
            isStale = report.map { store.isStale($0, meeting: meeting) } ?? false
        }
    }

    @ViewBuilder
    private func header(_ report: VoiceDynamicsReport?) -> some View {
        HStack(spacing: 8) {
            Label("Voice Dynamics", systemImage: "waveform.path.ecg")
                .font(.headline)
            Text("EXPERIMENT")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(.purple)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.purple.opacity(0.12), in: Capsule())
            Spacer()
            if let fraction = store.progress(for: meeting.id) {
                ProgressView(value: fraction)
                    .frame(width: 90)
                    .controlSize(.small)
                Text("\(Int(fraction * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Cancel") { store.cancel() }
                    .controlSize(.small)
            } else {
                Button {
                    store.analyse(meeting)
                } label: {
                    Label(report == nil ? "Analyse Voices" : "Run Again", systemImage: "waveform.badge.magnifyingglass")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.running != nil || store.isRecordingLive || meeting.segments.isEmpty)
                .help(store.isRecordingLive
                      ? "Waits until the recording ends, so the call keeps the CPU"
                      : store.running != nil ? "Another meeting is being measured" : "Measure this meeting's voices from its audio")
            }
        }
    }

    private func footnote(_ report: VoiceDynamicsReport) -> some View {
        Text("Energy compares each speaker with their own norm, not with each other: 0 is their usual, ±1.5 stands out. It is arousal, not emotion, and the far side's voice has been through the call app's processing. Measured \(report.generatedAt.formatted(date: .abbreviated, time: .shortened)) in \(String(format: "%.0f", report.analysisSeconds)) s.")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum VoiceDynamicsFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        seconds >= 60 ? String(format: "%.1f min", seconds / 60) : String(format: "%.0f s", seconds)
    }
}

// MARK: - Talk table

struct VoiceDynamicsTalkTable: View {
    let speakers: [VoiceDynamicsReport.SpeakerDynamics]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            shareBar
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                GridRow {
                    Text("Speaker")
                    Text("Share").help("Of all talk time in the meeting")
                    Text("Pace").help("Words per minute while talking")
                    Text("Turns")
                    Text("Longest").help("Longest unbroken turn")
                    Text("Cut in").help("Times they started while someone else was still talking")
                    Text("Cut off").help("Times someone started while they were still talking")
                    Text("Pitch").help("Median pitch, and its median spread within a line in semitones: low is flat delivery, high is animated")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(speakers) { speaker in
                    GridRow {
                        HStack(spacing: 5) {
                            Circle().fill(speaker.speaker.color).frame(width: 7, height: 7)
                            Text(speaker.name).lineLimit(1)
                        }
                        Text("\(Int((speaker.share * 100).rounded()))%")
                        Text(speaker.wordsPerMinute.map { "\(Int($0.rounded())) wpm" } ?? "—")
                        Text("\(speaker.turns)")
                        Text(VoiceDynamicsFormat.duration(speaker.longestTurnSeconds))
                        Text("\(speaker.interruptionsMade)")
                        Text("\(speaker.interruptedBy)")
                        Text(pitch(speaker))
                    }
                    .font(.caption.monospacedDigit())
                }
            }
        }
    }

    private var shareBar: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(speakers) { speaker in
                    Rectangle()
                        .fill(speaker.speaker.color.gradient)
                        .frame(width: max(2, geo.size.width * speaker.share))
                        .help("\(speaker.name): \(Int((speaker.share * 100).rounded()))%")
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
    }

    private func pitch(_ speaker: VoiceDynamicsReport.SpeakerDynamics) -> String {
        guard let hz = speaker.medianPitchHz else { return "—" }
        let range = speaker.pitchRangeSemitones.map { String(format: " · %.1f st", $0) } ?? ""
        return "\(Int(hz.rounded())) Hz\(range)"
    }
}

// MARK: - Energy chart

/// Drawn with paths rather than Swift Charts: importing Charts exposes its
/// View extensions to the whole module, and that pushed ContentView's body
/// past the type checker's time limit.
struct VoiceDynamicsEnergyChart: View {
    let report: VoiceDynamicsReport

    private static let limit = 3.0
    private static let axisWidth: CGFloat = 40

    var body: some View {
        let points = VoiceDynamicsScoring.timeline(report.segments, duration: report.meetingDuration)
        let speakers = report.speakers.filter { s in points.contains { $0.speakerName == s.name } }
        let end = max(report.meetingDuration, points.map(\.time).max() ?? 0, 60)
        VStack(alignment: .leading, spacing: 4) {
            Text("Energy over the meeting")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if points.isEmpty {
                Text("Not enough measured speech for a baseline: a speaker needs at least \(VoiceDynamicsScoring.minBaselineLines) lines with audible voice.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 4) {
                    VStack(alignment: .trailing) {
                        Text("raised")
                        Spacer()
                        Text("norm")
                        Spacer()
                        Text("flat")
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: Self.axisWidth, alignment: .trailing)
                    .padding(.vertical, 12)
                    VoiceDynamicsEnergyPlot(points: points, speakers: speakers, end: end, limit: Self.limit)
                }
                .frame(height: 140)
                HStack(spacing: 0) {
                    Color.clear.frame(width: Self.axisWidth + 4, height: 1)
                    GeometryReader { geo in
                        ForEach(ticks(end: end), id: \.self) { minute in
                            Text("\(minute)m")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .fixedSize()
                                .position(x: geo.size.width * Double(minute * 60) / end, y: 6)
                        }
                    }
                    .frame(height: 12)
                }
                HStack(spacing: 12) {
                    Color.clear.frame(width: Self.axisWidth - 8, height: 1)
                    ForEach(speakers) { speaker in
                        HStack(spacing: 4) {
                            Capsule().fill(speaker.speaker.color).frame(width: 12, height: 3)
                            Text(speaker.name).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// About five minute marks, on round numbers.
    private func ticks(end: TimeInterval) -> [Int] {
        let minutes = end / 60
        let step = [1, 2, 5, 10, 15, 20, 30, 60].first { Double($0) * 5 >= minutes } ?? 60
        return Array(stride(from: 0, to: Int(minutes.rounded(.up)), by: step))
    }
}


/// The lines of the energy chart, one per speaker, on a ±limit scale.
private struct VoiceDynamicsEnergyPlot: View {
    let points: [VoiceDynamicsScoring.TimelinePoint]
    let speakers: [VoiceDynamicsReport.SpeakerDynamics]
    let end: TimeInterval
    let limit: Double

    var body: some View {
        GeometryReader { geo in
            ZStack {
                guide(at: 2, size: geo.size, dashed: false)
                guide(at: -2, size: geo.size, dashed: false)
                guide(at: 0, size: geo.size, dashed: true)
                ForEach(speakers) { speaker in
                    line(for: speaker, size: geo.size)
                }
            }
        }
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }

    private func y(_ energy: Double, height: CGFloat) -> CGFloat {
        let clamped = max(-limit, min(limit, energy))
        return height * CGFloat(0.5 - clamped / (2 * limit))
    }

    private func positions(for speaker: VoiceDynamicsReport.SpeakerDynamics, size: CGSize) -> [CGPoint] {
        points.filter { $0.speakerName == speaker.name }.map { point in
            CGPoint(x: size.width * CGFloat(point.time / end), y: y(point.energy, height: size.height))
        }
    }

    private func guide(at level: Double, size: CGSize, dashed: Bool) -> some View {
        let lineY = y(level, height: size.height)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: lineY))
        path.addLine(to: CGPoint(x: size.width, y: lineY))
        return path.stroke(
            Color.secondary.opacity(dashed ? 0.5 : 0.2),
            style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 3] : [])
        )
    }

    private func line(for speaker: VoiceDynamicsReport.SpeakerDynamics, size: CGSize) -> some View {
        let own = positions(for: speaker, size: size)
        var path = Path()
        if let first = own.first {
            path.move(to: first)
            for point in own.dropFirst() { path.addLine(to: point) }
        }
        var dots = Path()
        for point in own {
            dots.addEllipse(in: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
        }
        let color: Color = speaker.speaker.color
        return ZStack {
            path.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            dots.fill(color)
        }
    }
}

// MARK: - Moments

struct VoiceDynamicsMomentsList: View {
    let moments: [VoiceDynamicsReport.Moment]
    let speakers: [VoiceDynamicsReport.SpeakerDynamics]
    var onJump: ((UUID) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Moments that stand out")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if moments.isEmpty {
                Text("No line stood far from its speaker's norm.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(moments) { moment in
                Button {
                    onJump?(moment.segmentID)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(VoiceDynamicsFormat.clock(moment.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                        Image(systemName: moment.kind == .raised ? "arrow.up.right" : "arrow.down.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(moment.kind == .raised ? .orange : .teal)
                            .help(moment.kind == .raised ? "Raised energy" : "Flat energy")
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Circle().fill(color(moment.speakerName)).frame(width: 6, height: 6)
                                Text(moment.speakerName).font(.caption.weight(.medium))
                                Text(String(format: "%+.1f", moment.energy))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            Text(moment.excerpt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onJump == nil)
                .help("Show in the transcript")
            }
        }
    }

    private func color(_ name: String) -> Color {
        speakers.first { $0.name == name }?.speaker.color ?? .gray
    }
}
