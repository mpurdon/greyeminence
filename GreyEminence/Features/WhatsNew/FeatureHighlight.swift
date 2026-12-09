import SwiftUI

/// One curated, user-facing feature worth surfacing after an update. Drives
/// BOTH the What's New sheet (filtered by `version`) and the in-context "NEW"
/// badge (keyed by `id`). Keep this list SHORT and benefit-oriented — it's the
/// trailer, not the changelog. The exhaustive history lives in ChangelogView.
struct FeatureHighlight: Identifiable, Sendable {
    /// Stable key — also the badge-tracking id. Never reuse or rename once
    /// shipped, or a badge/seen-state will resurface or leak across features.
    let id: String
    /// MARKETING_VERSION this shipped in. The sheet shows highlights newer than
    /// the user's last-seen version.
    let version: String
    let title: String
    let summary: String
    let systemImage: String
    let tint: Color
    /// Where "Try it" takes the user. `nil` hides the button.
    let destination: SidebarDestination?
}

enum FeatureHighlightCatalog {
    /// Newest first. Add an entry when a release ships something worth a nudge;
    /// set its `version` to that release's MARKETING_VERSION.
    static let all: [FeatureHighlight] = [
        FeatureHighlight(
            id: "spec-versions",
            version: "0.58.0",
            title: "Specs with versions, and a Deferred box",
            summary: "Acceptance criteria have a new Deferred box for what you want, just not in this version; the spec lists them under Deferred to a Later Version. When a later meeting refines the same feature, choose Versions \u{2192} Continue an Earlier Spec\u{2026} (or accept the suggestion) and that report becomes v2: it starts with v1\u{2019}s deferred criteria to sort again, its open questions and its constraints, while v1 stays exactly as it was. Constraints & Assumptions now come before Decisions, since the decisions were made with them in mind.",
            systemImage: "square.stack.3d.up",
            tint: .teal,
            destination: .refinements
        ),
        FeatureHighlight(
            id: "import-recording",
            version: "0.57.0",
            title: "Import a recording as a meeting",
            summary: "File \u{2192} Import Recording\u{2026} turns a Teams recording, a voice memo or any audio or video file into a meeting: transcribed on this Mac, speakers separated, then summarised with action items, and searchable in Ask. For a video you can also keep screenshots of the picture; that is off by default and lives in Settings \u{2192} Screen Share.",
            systemImage: "waveform.badge.plus",
            tint: .blue,
            destination: .meetings
        ),
        FeatureHighlight(
            id: "meeting-sharing",
            version: "0.56.0",
            title: "Share a meeting with another Grey Eminence user",
            summary: "Right-click a meeting and choose Export Meeting\u{2026} to save it as one file: the transcript, participants and screen-share recaps, plus the screenshots and audio if you want them. Whoever opens it in Grey Eminence gets a meeting of their own, searchable in Ask, and analysed with their settings so the summary and action items are theirs. Your lines go out under your name, and theirs come in as \u{201C}Me\u{201D}. Bring one in with File \u{2192} Import Meeting\u{2026} or a double-click.",
            systemImage: "square.and.arrow.up.on.square",
            tint: .purple,
            destination: .meetings
        ),
        FeatureHighlight(
            id: "dark-mode",
            version: "0.54.0",
            title: "Dark mode",
            summary: "Choose Match System, Light or Dark in Settings \u{2192} General or the View menu. It covers every window, sheet and menu; exports stay light for paper.",
            systemImage: "circle.lefthalf.filled",
            tint: .indigo,
            destination: .settings
        ),
        FeatureHighlight(
            id: "diagrams",
            version: "0.54.0",
            title: "Meetings, drawn",
            summary: "When a meeting walks through a sequence of steps, or sets out deliverables with dates, it now shows up in the new Diagrams view. Draw it as a flow — steps, decisions, loops, who does what — or as a timeline of deliverables and milestones, with \u{201C}next Friday\u{201D} worked out from the meeting date. Click any step or deliverable to fix it or see where it was said; export as PDF or PNG, or copy as Mermaid for Jira and Confluence.",
            systemImage: "flowchart",
            tint: .teal,
            destination: .diagrams
        ),
        FeatureHighlight(
            id: "rationale-review",
            version: "0.53.0",
            title: "Work the rationale, then write the spec",
            summary: "Refinement reports are now something you review, not just read. Drag acceptance criteria into Must, Should, Could, Won\u{2019}t or Ignore, and constraints into Confirmed, To verify or Doesn\u{2019}t apply; reword any item, add notes, answer open questions, add what the meeting missed. When it says what was decided, Accept Rationale writes the spec from your review \u{2014} then verify it. Statuses follow along: New, In Progress, Accepted, Verified.",
            systemImage: "checklist",
            tint: .teal,
            destination: .refinements
        ),
        FeatureHighlight(
            id: "topic-categories",
            version: "0.52.0",
            title: "Topics sorted by what they are",
            summary: "Every meeting topic now has a category \u{2014} People, Organizations, Projects, Services, Technology, Concepts, Places \u{2014} and other names for the same thing count as one: \u{201C}Carlos\u{201D} under his full name, \u{201C}dynamo\u{201D} under DynamoDB. Hide a kind with the chips on the Topic Map, and hover them for the legend. Right-click a topic to recategorise it or separate a wrong match; your choices stick.",
            systemImage: "square.grid.3x3.topleft.filled",
            tint: .indigo,
            destination: .topicMap
        ),
        FeatureHighlight(
            id: "refinement-review",
            version: "0.52.0",
            title: "Review refinements like an inbox",
            summary: "Group Refinements by Date, Meeting, Status or Topic, and track each report: New, Read, Follow-up, Approved, Filed in Jira or Rejected. Building a report marks it New, opening it marks it Read, filing its ticket marks it Filed \u{2014} set the rest from the Status menu. While recording, the new Prep button shows what\u{2019}s carried over from the last occurrence.",
            systemImage: "tray.full",
            tint: .teal,
            destination: .refinements
        ),
        FeatureHighlight(
            id: "refinement-report",
            version: "0.51.0",
            title: "Turn refinement meetings into specs",
            summary: "The new Refinements view lists meetings where you worked through a feature \u{2014} spotted by the analysis, including older meetings \u{2014} with a Possibly / Likely / Definitely slider. Build a report to see what the meeting actually decided: a Rationale tab with acceptance criteria labelled explicit, emergent or inferred, decisions and their reasons, each cited to the transcript lines behind it, and an Effective Spec tab ready for a ticket. Export it as a PDF or Markdown, or create a Jira ticket from it once you\u{2019}ve connected Jira in Settings.",
            systemImage: "compass.drawing",
            tint: .teal,
            destination: .refinements
        ),
        FeatureHighlight(
            id: "ai-settings-consolidated",
            version: "0.50.0",
            title: "Every AI model and account, in one place",
            summary: "Settings \u{2192} AI now holds all of it: the meeting-analysis model, the screen-frame model, and the search-embedding method \u{2014} each with its own AWS account picker. Pick the main account, follow another feature, or name a profile. Ask and Screen Share keep their behaviour settings and link back here. The embedding account you had chosen carries over.",
            systemImage: "brain",
            tint: .purple,
            destination: .settings
        ),
        FeatureHighlight(
            id: "ai-task-tidy",
            version: "0.48.0",
            title: "Let AI tidy your task list",
            summary: "Tasks pulled from transcripts pile up: the same request phrased three ways, discussion points that were never tasks. Tidy with AI in the Tasks view rates every open task High, Medium or Low, merges duplicates and drops what isn\u{2019}t a task \u{2014} right away. Nothing is deleted: dropped and merged items go to Won\u{2019}t Do with the reason, one click from restored. To have it run on its own once a day, turn on Tidy tasks automatically in Settings \u{2192} General. It\u{2019}s off until you do.",
            systemImage: "sparkles",
            tint: .orange,
            destination: .tasks
        ),
        FeatureHighlight(
            id: "pinned-meetings-highlight",
            version: "0.47.0",
            title: "Pin the meetings you keep going back to",
            summary: "Right-click a meeting and choose Pin. It moves to a Pinned section at the top of the list and stays out of the archive however old it gets. Right-click a transcript line and Save Audio Clip\u{2026} writes that moment to an .m4a \u{2014} the same audio the play button plays, from the same track.",
            systemImage: "pin.fill",
            tint: .yellow,
            destination: nil
        ),
        FeatureHighlight(
            id: "speaker-separation",
            version: "0.32.0",
            title: "Transcripts tell people apart",
            summary: "Everyone but you used to show as a single \"Speaker\", however many were on the call — the accuracy pass that rewrites each transcript was labelling lines by which microphone they came from. Voices are now separated, and you can put a name to one from the bar above the transcript. Name someone once and Grey Eminence recognises their voice in later meetings on its own. Settings \u{2192} Audio can go back and separate older recordings too, while their audio is still around.",
            systemImage: "person.2.wave.2",
            tint: .orange,
            destination: .settings
        ),
        FeatureHighlight(
            id: "ask-better-search",
            version: "0.31.0",
            title: "Ask can find what you meant",
            summary: "Search can now run on a real embedding model through your own AWS account, so a question phrased nothing like the conversation still finds it — \"what couldn\u{2019}t we process because of cost\" matches \"there\u{2019}s no way we can turn this on\". Name someone and it narrows to meetings they were in or were mentioned in, instead of hunting for their name. Settings \u{2192} Ask, and Help \u{2192} Setting Up Ask walks through it.",
            systemImage: "sparkle.magnifyingglass",
            tint: .teal,
            destination: .settings
        ),
        FeatureHighlight(
            id: "ask-conversations",
            version: "0.31.0",
            title: "Ask is a conversation now",
            summary: "Ask keeps the thread: follow up, dig in, change your mind, and it carries the context — including a follow-up like \"what did she say about that?\", which it works out before searching. Name someone and it narrows to the meetings they were in rather than hunting for their name. The snippets behind every answer sit in the side panel, numbered to match the citations, so you can tap [3] and land on the moment it came from.",
            systemImage: "bubble.left.and.text.bubble.right",
            tint: .purple,
            destination: .ask
        ),
        FeatureHighlight(
            id: "discord-calls",
            version: "0.24.0",
            title: "Record Discord calls",
            summary: "Grey Eminence now recognizes Discord. Because Discord holds the mic the whole time you're in a voice channel, it asks before recording rather than starting on its own — answer from the menu bar without leaving the call. Popped-out or fullscreened streams get captured like any other shared screen.",
            systemImage: "phone.badge.waveform.fill",
            tint: .blue,
            destination: .settings
        ),
        FeatureHighlight(
            id: "meeting-prep-panel",
            version: "0.23.13",
            title: "Meeting Prep, beside the transcript",
            summary: "While recording a recurring meeting, flip the side panel to Prep to see carried-over tasks, open questions, and prior topics — your talking points, right where you need them.",
            systemImage: "doc.text.magnifyingglass",
            tint: .indigo,
            destination: .recording
        ),
        FeatureHighlight(
            id: "screen-capture",
            version: "0.23.13",
            title: "Screen-share capture",
            summary: "Grey Eminence now watches for shared screens during a meeting and folds what it sees into the notes and summary — works with Teams, Zoom, Meet, anything.",
            systemImage: "rectangle.inset.filled.and.person.filled",
            tint: .cyan,
            destination: .settings
        ),
    ]

    /// The running app's marketing version (e.g. "0.23.13").
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// Cap on how many highlights any one presentation shows — a user who
    /// skipped many releases gets the headline set, not an endless scroll (the
    /// rest stay in the changelog).
    private static let defaultLimit = 4

    /// Highlights newer than `lastSeenVersion`, newest first, capped.
    static func pending(since lastSeenVersion: String, limit: Int = defaultLimit) -> [FeatureHighlight] {
        let newer = all.filter { SemVer.compare($0.version, lastSeenVersion) == .orderedDescending }
        return Array(newer.prefix(limit))
    }

    /// The newest highlights regardless of what the user has already seen — for
    /// Help → What's New, where `pending` would be empty (the post-update sheet
    /// records the current version on dismissal, so nothing is ever pending once
    /// it has been shown). Every shipped highlight postdates "0.0.0", so this is
    /// `pending` with the floor removed — one selection policy, not two.
    static func headline(limit: Int = defaultLimit) -> [FeatureHighlight] {
        pending(since: "0.0.0", limit: limit)
    }
}

/// Numeric, dot-separated version comparison ("0.23.13" vs "0.9.2"). Leading
/// non-digits (a "v" prefix) and trailing build/pre-release tags are ignored;
/// missing components read as 0, so "0.24" == "0.24.0".
enum SemVer {
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let ac = parts(a), bc = parts(b)
        for i in 0..<Swift.max(ac.count, bc.count) {
            let x = i < ac.count ? ac[i] : 0
            let y = i < bc.count ? bc[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func parts(_ v: String) -> [Int] {
        v.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
    }
}
