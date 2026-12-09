import SwiftUI

/// "Spec versions: v1 · v2 · v3" under a report's title: where this report
/// sits in its feature's spec, and a way to the others.
struct RefinementVersionStrip: View {
    let versions: [RefinementReportRef]
    let current: RefinementReportRef
    /// The versions that could be found; a deleted meeting's is shown but
    /// can't be opened.
    let topics: [RefinementReportRef: RefinementTopic]
    let onSelect: (RefinementTopic) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up")
                .font(.caption)
                .foregroundStyle(.teal)
            Text("Spec versions")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(Array(versions.enumerated()), id: \.element) { index, ref in
                let topic = topics[ref]
                Button {
                    if let topic, ref != current { onSelect(topic) }
                } label: {
                    RefinementVersionBadge(number: index + 1, isCurrent: ref == current)
                }
                .buttonStyle(.plain)
                .disabled(topic == nil)
                .help(help(index: index, topic: topic, isCurrent: ref == current))
                if index < versions.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func help(index: Int, topic: RefinementTopic?, isCurrent: Bool) -> String {
        guard let topic else { return "v\(index + 1): its meeting is no longer in the library" }
        let when = topic.meeting.date.formatted(date: .abbreviated, time: .omitted)
        let base = "v\(index + 1) — \(topic.feature), \(topic.meeting.title) (\(when))"
        return isCurrent ? base + " · this version" : base
    }
}

/// Pick the earlier report this one continues. Closest feature name first,
/// so the likely one is at the top; search covers the rest.
struct RefinementContinueSpecSheet: View {
    let topic: RefinementTopic
    let candidates: [RefinementTopicLookup.Candidate]
    let onContinue: (RefinementTopic) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: String?

    private var shown: [RefinementTopicLookup.Candidate] {
        guard let query = query.nonEmpty?.lowercased() else { return candidates }
        return candidates.filter {
            $0.topic.feature.lowercased().contains(query) || $0.topic.meeting.title.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue an Earlier Spec")
                .font(.title3.weight(.semibold))
            Text("This report becomes the next version of the spec you pick. It starts with that version's deferred criteria to sort again, its open questions and its constraints. The version you pick is then kept as it was, so the original spec stays readable.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Search features and meetings", text: $query)
                .textFieldStyle(.roundedBorder)
            if shown.isEmpty {
                ContentUnavailableView(
                    candidates.isEmpty ? "No Earlier Reports" : "No Matches",
                    systemImage: "square.stack.3d.up",
                    description: Text(candidates.isEmpty
                                      ? "Only reports already built, from meetings before this one, can be continued."
                                      : "Try another search.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(shown, selection: $selection) { candidate in
                    row(candidate).tag(candidate.id)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue This Spec") {
                    guard let chosen = candidates.first(where: { $0.id == selection }) else { return }
                    onContinue(chosen.topic)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .onAppear { selection = candidates.first?.id }
    }

    private func row(_ candidate: RefinementTopicLookup.Candidate) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(candidate.topic.feature)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if let position = candidate.position {
                        RefinementVersionBadge(number: position.number)
                    }
                    if candidate.similarity >= RefinementSpecMatch.suggestionThreshold {
                        Text("Similar name")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                    }
                }
                Text("\(candidate.topic.meeting.title) · \(candidate.topic.meeting.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if candidate.deferredCount > 0 {
                Text("\(candidate.deferredCount) deferred")
                    .font(.caption)
                    .foregroundStyle(.purple)
            }
            Label(candidate.report.status.label, systemImage: candidate.report.status.systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
    }
}
