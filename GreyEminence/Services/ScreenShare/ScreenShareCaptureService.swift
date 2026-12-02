import CoreGraphics
import Foundation
import ImageIO
// @preconcurrency: CI's older SDK lacks Sendable annotations on
// SCShareableContent — without this the release build rejects every
// `try await SCShareableContent...` call from actor-isolated code.
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

// MARK: - Events & value types

enum SessionEndReason: String, Sendable {
    case windowGone
    case recordingStopped
    case capReached
    /// The window showed Teams' "Content sharing has ended" placeholder.
    case shareEnded

    /// Human-readable phrase for the activity log.
    var logReason: String {
        switch self {
        case .windowGone: "the shared window closed or was no longer detected"
        case .recordingStopped: "the recording stopped"
        case .capReached: "the per-recording frame cap was reached"
        case .shareEnded: "the presenter ended the share (\"Content sharing has ended\")"
        }
    }
}

/// A window the picker can offer. `score` reflects the Teams pop-out
/// heuristics; the picker sorts by it and badges high scorers.
struct WindowCandidate: Sendable, Identifiable, Equatable {
    let id: CGWindowID
    let title: String
    let appName: String
    let bundleID: String
    let frame: CGRect
    let score: Int
    /// CoreGraphics window level. Purely diagnostic — it is logged so a window
    /// that fails to show up can be told apart from one that scored badly,
    /// which is exactly what went missing when Zoom's pop-out was invisible.
    var windowLayer: Int = 0
}

/// One frame that survived change detection, already written to disk.
struct KeptFrame: Sendable {
    let id: UUID
    let sessionID: UUID
    let sequence: Int
    let capturedAt: Date
    /// Relative to the meeting's recording directory.
    let relativeImagePath: String
    /// Retained so the analysis service can upload without re-reading disk.
    let jpegData: Data
    let dHash: UInt64
    let ocrText: String?
    let isVisualOnlyChange: Bool
    let windowTitle: String
}

enum ScreenCaptureEvent: Sendable {
    case sessionStarted(sessionID: UUID, windowTitle: String, appBundleID: String)
    case frameKept(KeptFrame)
    case frameDropped(sessionID: UUID)
    case sessionEnded(sessionID: UUID, reason: SessionEndReason)
    /// Emitted once per recording; capture goes inert afterwards.
    case permissionDenied
    /// Auto-detect found multiple plausible share windows; the UI can offer
    /// the picker. Sorted by score, best first.
    case candidatesChanged([WindowCandidate])
}

// MARK: - Frame gate

/// What happens to each screenshot of the watched window — pure, so the
/// share lifecycle is testable without ScreenCaptureKit.
///
/// A share is content, not a window: watching a window opens nothing, the
/// first frame of real content opens a share, and the app's "sharing has
/// ended" placeholder closes it. The placeholder is skipped, never captured,
/// and the window stays watched — presenters stop to share something else
/// or to hand over, and the next share often lands in the same pop-out.
struct ShareFrameGate: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        /// The placeholder seen before, by image alone — no OCR needed.
        case stillPlaceholder
        /// Too like the last kept frame to keep.
        case unchanged
        /// Read the text, then call `decide`.
        case readText
    }

    enum Outcome: Equatable, Sendable {
        /// The placeholder: drop the frame; `closesShare` when a share was open.
        case placeholder(closesShare: Bool)
        /// Nothing shared on screen — blank, loading, a notification over an
        /// empty pop-out. Dropped, never kept; closes an open share only
        /// once it persists (`emptyFramesToClose`).
        case empty(closesShare: Bool)
        /// Content: keep the frame; `opensShare` when it starts a new share.
        case keep(opensShare: Bool)
    }

    /// What a read frame shows; see `ScreenFrameTriage.hasNoSharedContent`.
    enum Verdict: Equatable, Sendable {
        case content
        /// The app's own "sharing has ended" screen — ends the share at once.
        case placeholder
        case empty

        /// The placeholder wins over emptiness (it also ends a share at
        /// once); otherwise the image/OCR rule decides.
        static func classify(ocrText: String?, ocrAvailable: Bool, coverage: Double, phrases: [String]) -> Verdict {
            if ScreenFrameTriage.isShareEndedPlaceholder(ocrText: ocrText, phrases: phrases) { return .placeholder }
            if ScreenFrameTriage.hasNoSharedContent(coverage: coverage, ocrText: ocrText, ocrAvailable: ocrAvailable) { return .empty }
            return .content
        }
    }

    /// An empty frame mid-share can be a slide transition or a re-render; two
    /// checks in a row (≥ 6 s apart at the waiting cadence) is a real end.
    static let emptyFramesToClose = 2

    let threshold: Int
    private(set) var shareOpen = false
    private(set) var lastKeptHash: UInt64?
    /// The placeholder's (or empty screen's) image while it's showing, so the
    /// wait for the next share costs a screenshot and a hash, not OCR.
    private(set) var placeholderHash: UInt64?
    /// Consecutive empty checks while a share is open.
    private(set) var emptyStreak = 0

    init(threshold: Int) { self.threshold = threshold }

    /// Waiting on a placeholder: check often so a new share is caught fast.
    var isWaitingOnPlaceholder: Bool { placeholderHash != nil }

    mutating func precheck(_ hash: UInt64) -> Step {
        if let placeholderHash, ScreenFrameTriage.hammingDistance(hash, placeholderHash) < threshold {
            return .stillPlaceholder
        }
        if shareOpen, !ScreenFrameTriage.shouldKeep(hash: hash, lastKeptHash: lastKeptHash, threshold: threshold) {
            // The shared content is back after an empty blip.
            emptyStreak = 0
            placeholderHash = nil
            return .unchanged
        }
        return .readText
    }

    mutating func decide(_ hash: UInt64, verdict: Verdict) -> Outcome {
        switch verdict {
        case .placeholder:
            placeholderHash = hash
            let closes = shareOpen
            closeShare()
            return .placeholder(closesShare: closes)
        case .empty:
            placeholderHash = hash
            return .empty(closesShare: stillEmpty())
        case .content:
            placeholderHash = nil
            emptyStreak = 0
            let opens = !shareOpen
            shareOpen = true
            lastKeptHash = hash
            return .keep(opensShare: opens)
        }
    }

    /// The same empty screen again (`precheck` said `.stillPlaceholder`).
    /// Returns true when this closes the open share.
    mutating func stillEmpty() -> Bool {
        guard shareOpen else { return false }
        emptyStreak += 1
        guard emptyStreak >= Self.emptyFramesToClose else { return false }
        closeShare()
        return true
    }

    /// A different window, or none: nothing is open or remembered.
    mutating func reset() {
        shareOpen = false
        lastKeptHash = nil
        placeholderHash = nil
        emptyStreak = 0
    }

    /// The share closed for another reason (the window went, the cap).
    mutating func closeShare() {
        shareOpen = false
        lastKeptHash = nil
        emptyStreak = 0
    }
}

// MARK: - Capture service

/// Watches for a popped-out Teams screen-share window during a recording and
/// periodically screenshots it. Owns all ScreenCaptureKit access, change
/// detection, OCR, and JPEG writing; emits `Sendable` events for the
/// recording view model to consume. No SwiftData, no AI — track 1 only.
actor ScreenShareCaptureService {

    struct Config: Sendable {
        var intervalSeconds: Double = ScreenShareSettings.defaultIntervalSeconds
        var autoDetect: Bool = true
        var changeThreshold: Int = ScreenShareSettings.defaultChangeThreshold
        var maxKeptFrames: Int = ScreenShareSettings.defaultMaxKeptFrames
        /// ~1.15 MP — Claude vision's cost/quality sweet spot; plenty for OCR.
        var targetPixelCount: Int = 1_150_000
        var jpegQuality: Double = 0.7
        /// Snapshot every meeting-app window every `diagnosticsInterval`
        /// (developer setting) — see `captureDiagnostics`.
        var diagnostics: Bool = false
    }

    static let diagnosticsInterval: Double = 30
    /// Two hours of snapshots at the interval.
    static let diagnosticsCap = 240

    /// Per-app share-window heuristics live in `ShareAppProfiles` — data-driven
    /// so adapting to a Teams or Discord UI change is an edit there, not here.

    /// Facts about the wider window list that a single window can't reveal on
    /// its own, but which strongly indicate a share.
    struct ScoringContext: Sendable {
        /// How many windows the same app currently has on screen.
        var sameAppWindowCount: Int = 1
        /// Frames of the attached displays, for spotting a fullscreened window.
        var displayFrames: [CGRect] = []
    }

    private static let discoveryInterval: Double = 3.0
    /// How often the watched window is checked while it shows the
    /// placeholder — the gap between one share and the next.
    static let placeholderCheckInterval: Double = 3.0
    /// Consecutive failed polls before the session is declared over
    /// (~6–10s grace for compositor hiccups and brief occlusion).
    private static let missedPollLimit = 2

    // MARK: State

    private var continuation: AsyncStream<ScreenCaptureEvent>.Continuation?
    private var loopTask: Task<Void, Never>?
    private var meetingID: UUID?
    private var config = Config()
    private var suspended = false
    private var permissionDenied = false
    private var frameCapReached = false

    /// Manual picker override; wins over auto-detect. `nil` = auto.
    private var manualWindowID: CGWindowID?
    /// The window being watched. A share (`currentSessionID`) is open only
    /// while it shows content — see `ShareFrameGate`.
    private var currentWindowID: CGWindowID?
    private var currentWindowCandidate: WindowCandidate?
    private var currentSessionID: UUID?
    private var currentWindowTitle: String = ""
    /// Profile of the app owning the watched window, so share-ended
    /// detection uses that app's placeholder wording.
    private var currentProfile: ShareAppProfile?
    private var gate = ShareFrameGate(threshold: ScreenShareSettings.defaultChangeThreshold)
    private var sequence = 0
    /// The last kept frame's OCR text. nil = unknown (no frame yet, or its OCR
    /// threw); `.some(nil)` = OCR worked and found no text.
    private var lastKeptOCR: String??
    /// Consecutive OCR failures; at `ocrDownAfter` the outage is logged once
    /// as an error.
    private var ocrFailureStreak = 0
    static let ocrDownAfter = 3
    private var keptCount = 0
    private var missedPolls = 0
    private var lastCaptureAt: Date?
    private var lastReportedCandidateIDs: [CGWindowID] = []
    private var lastDiagnosticsAt: Date?
    private var diagnosticsCount = 0
    private var diagnosticsRunning = false
    // MARK: Lifecycle

    func start(meetingID: UUID, config: Config) -> AsyncStream<ScreenCaptureEvent> {
        stopInternal(reason: .recordingStopped)  // defensive: clear any stale run
        self.meetingID = meetingID
        self.config = config
        self.suspended = false
        self.permissionDenied = false
        self.frameCapReached = false
        self.manualWindowID = nil
        self.keptCount = 0
        self.lastDiagnosticsAt = nil
        self.diagnosticsCount = 0
        self.ocrFailureStreak = 0
        self.gate = ShareFrameGate(threshold: config.changeThreshold)

        let (stream, continuation) = AsyncStream.makeStream(of: ScreenCaptureEvent.self)
        self.continuation = continuation
        loopTask = Task { await self.runLoop() }
        LogManager.send("Screen-share capture watching (interval \(Int(config.intervalSeconds))s)", category: .screen, meetingID: meetingID)
        return stream
    }

    func stop() {
        stopInternal(reason: .recordingStopped)
    }

    func suspend() {
        suspended = true
        LogManager.send("Screen-share capture suspended", category: .screen, meetingID: meetingID)
    }

    func resume() {
        suspended = false
        LogManager.send("Screen-share capture resumed", category: .screen, meetingID: meetingID)
    }

    /// Manual window selection from the picker. `nil` returns to auto-detect.
    func selectWindow(_ windowID: CGWindowID?) {
        manualWindowID = windowID
        LogManager.send(
            windowID.map { "Manual window selected (id \($0))" } ?? "Returned to auto-detect",
            category: .screen,
            meetingID: meetingID
        )
        // Force re-evaluation: let go of the current window so the next
        // poll watches the newly selected one.
        if windowID != currentWindowID {
            detach(reason: .windowGone)
        }
    }

    /// All plausible windows for the manual picker, best-scored first.
    func currentCandidates() async -> [WindowCandidate] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: false
        ) else { return [] }
        return Self.candidates(from: content.windows, displayFrames: content.displays.map(\.frame))
            .sorted { $0.score > $1.score }
    }

    /// Small one-off screenshot of a candidate window for the picker grid.
    func thumbnail(for windowID: CGWindowID, maxPixel: CGFloat = 400) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let window = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = min(1, maxPixel / max(window.frame.width, window.frame.height, 1))
        configuration.width = max(Int(window.frame.width * scale), 1)
        configuration.height = max(Int(window.frame.height * scale), 1)
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private func stopInternal(reason: SessionEndReason) {
        detach(reason: reason)
        loopTask?.cancel()
        loopTask = nil
        continuation?.finish()
        continuation = nil
        meetingID = nil
    }

    // MARK: Main loop

    /// Single loop, 1s granularity: discovery every 3s, capture whenever the
    /// configured interval has elapsed while a window is selected. One place
    /// owns the state machine — no cross-task coordination.
    private func runLoop() async {
        var lastDiscoveryAt = Date.distantPast
        while !Task.isCancelled {
            if !suspended && !permissionDenied && !frameCapReached {
                let now = Date()
                if now.timeIntervalSince(lastDiscoveryAt) >= Self.discoveryInterval {
                    lastDiscoveryAt = now
                    await discoverWindow()
                }
                let interval = gate.isWaitingOnPlaceholder ? Self.placeholderCheckInterval : config.intervalSeconds
                if currentWindowID != nil,
                   now.timeIntervalSince(lastCaptureAt ?? .distantPast) >= interval {
                    lastCaptureAt = now
                    await captureFrame()
                }
                if config.diagnostics, !diagnosticsRunning, diagnosticsCount < Self.diagnosticsCap,
                   now.timeIntervalSince(lastDiagnosticsAt ?? .distantPast) >= Self.diagnosticsInterval {
                    lastDiagnosticsAt = now
                    diagnosticsRunning = true
                    // Off the poll loop: N windows of OCR must not delay the
                    // next frame check.
                    Task { await self.runDiagnostics() }
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: Discovery

    private func discoverWindow() async {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        } catch {
            // Most common cause is TCC denial; SCK throws the same way for
            // transient failures, so only latch denial when we've never
            // captured anything (a mid-recording revoke also lands here).
            handleDiscoveryFailure(error)
            return
        }
        // The recording may have stopped while we were suspended on the
        // SCShareableContent fetch — a session started now would be a
        // zombie logged after "recording stopped".
        guard continuation != nil else { return }

        let candidates = Self.candidates(
            from: content.windows,
            displayFrames: content.displays.map(\.frame)
        )
        reportCandidatesIfChanged(candidates)

        let selected: WindowCandidate?
        if let manualID = manualWindowID {
            selected = candidates.first { $0.id == manualID }
        } else if config.autoDetect {
            selected = candidates
                .filter { $0.score >= 100 }
                .max { $0.score < $1.score }
        } else {
            selected = nil
        }

        if let selected {
            missedPolls = 0
            if selected.id != currentWindowID {
                detach(reason: .windowGone)
                attach(to: selected)
            }
        } else if currentWindowID != nil {
            missedPolls += 1
            if missedPolls >= Self.missedPollLimit {
                detach(reason: .windowGone)
            }
        }
    }

    private func handleDiscoveryFailure(_ error: Error) {
        guard !permissionDenied else { return }
        permissionDenied = true
        detach(reason: .windowGone)
        continuation?.yield(.permissionDenied)
        LogManager.send("Screen-share capture disabled: \(error.localizedDescription)", category: .screen, level: .warning, meetingID: meetingID)
    }

    /// Watch a window. Nothing is announced: a share opens on its first
    /// frame of content, so a pop-out that only ever shows the placeholder —
    /// Teams tears it down and rebuilds it under new ids — opens nothing.
    private func attach(to candidate: WindowCandidate) {
        currentWindowID = candidate.id
        currentWindowCandidate = candidate
        currentWindowTitle = candidate.title
        currentProfile = ShareAppProfiles.profile(for: candidate.bundleID)
        gate.reset()
        missedPolls = 0
        lastCaptureAt = nil  // look at it on the next tick
        LogManager.send("Watching window \"\(candidate.title)\" (\(candidate.appName), window \(candidate.id))", category: .screen, meetingID: meetingID)
    }

    /// Stop watching the window, closing its share if one is open.
    private func detach(reason: SessionEndReason) {
        if let sessionID = currentSessionID {
            endSession(sessionID, reason: reason)
        }
        currentWindowID = nil
        currentWindowCandidate = nil
        currentWindowTitle = ""
        currentProfile = nil
        missedPolls = 0
        gate.reset()
    }

    private func startSession() {
        guard let candidate = currentWindowCandidate else { return }
        let sessionID = UUID()
        currentSessionID = sessionID
        sequence = 0
        lastKeptOCR = nil
        continuation?.yield(.sessionStarted(
            sessionID: sessionID,
            windowTitle: candidate.title,
            appBundleID: candidate.bundleID
        ))
        LogManager.send("Share session started: \"\(candidate.title)\" (\(candidate.appName), window \(candidate.id))", category: .screen, meetingID: meetingID)
    }

    /// Close the open share; the window stays watched unless `detach` is
    /// what called this.
    private func endSession(_ sessionID: UUID, reason: SessionEndReason) {
        currentSessionID = nil
        gate.closeShare()
        continuation?.yield(.sessionEnded(sessionID: sessionID, reason: reason))
        LogManager.send("Screen capture stopped: \(reason.logReason)", category: .screen, meetingID: meetingID)
    }

    /// The pop-out has shown nothing for `ShareFrameGate.emptyFramesToClose`
    /// checks in a row: the share is over, the window stays watched.
    /// Tracks consecutive OCR failures: quiet warnings, one loud line when it
    /// stays down (the week of 2026-10-30 lost placeholder detection to this
    /// unnoticed), one line when it comes back.
    private func noteOCR(failure error: Error?) {
        guard let error else {
            if ocrFailureStreak >= Self.ocrDownAfter {
                LogManager.send("Frame OCR working again after \(ocrFailureStreak) failures", category: .screen, meetingID: meetingID)
            }
            ocrFailureStreak = 0
            return
        }
        ocrFailureStreak += 1
        if ocrFailureStreak == Self.ocrDownAfter {
            LogManager.send("Frame OCR is down (\(ocrFailureStreak) failures in a row: \(error.localizedDescription)) — empty frames are now judged from the image alone; text and share-ended detection are unavailable until it recovers", category: .screen, level: .error, meetingID: meetingID)
        } else if ocrFailureStreak < Self.ocrDownAfter {
            LogManager.send("Frame OCR failed: \(error.localizedDescription)", category: .screen, level: .warning, meetingID: meetingID)
        }
    }

    private func closeEmptyShare(_ sessionID: UUID) {
        LogManager.send("Nothing shared in \"\(currentWindowTitle)\" (window \(currentWindowID.map(String.init) ?? "?")) for \(ShareFrameGate.emptyFramesToClose) checks — share closed, still watching the window for the next share", category: .screen, meetingID: meetingID)
        endSession(sessionID, reason: .shareEnded)
    }

    private func reportCandidatesIfChanged(_ candidates: [WindowCandidate]) {
        let plausible = candidates.filter { $0.score > 0 }.sorted { $0.score > $1.score }
        let ids = plausible.map(\.id)
        guard ids != lastReportedCandidateIDs else { return }
        lastReportedCandidateIDs = ids
        continuation?.yield(.candidatesChanged(plausible))
        // Spike diagnostics: log what each app exposes so the title heuristics
        // can be tuned from real data (remove once patterns are confirmed).
        // The layer is here because a pop-out that never appears is the hard
        // failure to diagnose — Zoom's sat above the normal level unseen.
        for candidate in plausible {
            LogManager.send(
                "Share candidate: \"\(candidate.title)\" (\(candidate.appName), \(Int(candidate.frame.width))×\(Int(candidate.frame.height)), layer \(candidate.windowLayer), score \(candidate.score))",
                category: .screen,
                meetingID: meetingID
            )
        }
    }

    // MARK: Scoring (pure — unit-tested via scoreWindow)

    /// `displayFrames` comes from the same `SCShareableContent` the windows
    /// came from — no separate display query, and no reach for `NSScreen`,
    /// which is MainActor-isolated and unreachable from this actor.
    static func candidates(
        from windows: [SCWindow],
        displayFrames: [CGRect]
    ) -> [WindowCandidate] {
        let displays = displayFrames
        // Eligible windows first, so the per-app window counts below reflect
        // what the user can actually see rather than hidden helper windows.
        let eligible = windows.compactMap { window -> (SCWindow, SCRunningApplication)? in
            guard let app = window.owningApplication else { return nil }
            // Real, visible windows only — this drops hidden Electron helper
            // windows and the desktop's own negative-layer surfaces.
            //
            // We deliberately do NOT require `windowLayer == 0`. That check
            // was added on 2026-07-16 to shut out Teams' red screen-share
            // border (a full-screen transparent overlay that captures blank),
            // but it also hides every window an app pins above the normal
            // level — and Zoom pins plenty: its floating video window sits at
            // layer 26 (measured 2026-08-12), and its popped-out shared
            // content never reached the picker at all. The Teams overlay is
            // titled "Microsoft Teams", so the main-window scoring rule
            // already keeps it picker-only; that is the check doing the real
            // work here, and it costs us nothing on elevated windows.
            guard window.isOnScreen, window.windowLayer >= 0 else { return nil }
            // Windows failing the size floor are never candidates at all.
            guard window.frame.width >= 300, window.frame.height >= 200 else { return nil }
            guard !isNotificationSurface(appName: app.applicationName, bundleID: app.bundleIdentifier) else { return nil }
            return (window, app)
        }

        var windowCounts: [String: Int] = [:]
        for (_, app) in eligible {
            windowCounts[app.bundleIdentifier, default: 0] += 1
        }

        return eligible.map { window, app in
            let title = window.title ?? ""
            let context = ScoringContext(
                sameAppWindowCount: windowCounts[app.bundleIdentifier] ?? 1,
                displayFrames: displays
            )
            return WindowCandidate(
                id: window.windowID,
                title: title,
                appName: app.applicationName,
                bundleID: app.bundleIdentifier,
                frame: window.frame,
                score: scoreWindow(
                    title: title,
                    bundleID: app.bundleIdentifier,
                    frame: window.frame,
                    context: context
                ),
                windowLayer: window.windowLayer
            )
        }
    }

    /// Teams posts its toasts from a helper — "Microsoft Teams (Notification
    /// Center)" — whose window, titled just "Window", scored as a share and
    /// was captured for a minute at the start of most meetings.
    static func isNotificationSurface(appName: String, bundleID: String) -> Bool {
        appName.localizedCaseInsensitiveContains("notification center")
            || bundleID.lowercased().contains("notificationcenter")
    }

    /// Heuristic score for "is this window the shared content".
    /// ≥100 auto-captures; 1–99 shows in the picker as plausible; 0 is
    /// picker-only filler.
    ///
    /// Apps with no profile score 0 — they stay manually selectable but are
    /// never auto-captured, which is how unknown apps have always behaved.
    static func scoreWindow(
        title: String,
        bundleID: String,
        frame: CGRect,
        context: ScoringContext = ScoringContext()
    ) -> Int {
        guard frame.width >= 300, frame.height >= 200 else { return 0 }
        guard let profile = ShareAppProfiles.profile(for: bundleID) else { return 0 }

        let lower = title.lowercased().trimmingCharacters(in: .whitespaces)
        let isMainWindow = lower.isEmpty
            || profile.mainWindowPatterns.contains(where: { lower.contains($0) })
            || profile.mainWindowExactTitles.contains(lower)
        var score = 60  // any adequately-sized window of a known app is plausible

        if profile.shareTitlePatterns.contains(where: { lower.contains($0) }) {
            score += 100
        } else if profile.secondaryWindowIsShare
                    && context.sameAppWindowCount >= 2
                    && !isMainWindow {
            // A second, differently-titled window of an app that pops its
            // share out — this is the Discord pop-out.
            score += 100
        } else if profile.fullscreenIsShare
                    && !isMainWindow
                    && isFullscreen(frame, in: context.displayFrames) {
            // The !isMainWindow guard matters as much here as in the branch
            // above: a fullscreened Discord *chat* window is an ordinary thing
            // to have on screen, and capturing it would screenshot the channel
            // sidebar and member list — exactly what the profile exists to avoid.
            score += 100
        } else if isMainWindow {
            // The main meeting/chat window, or an untitled window (overlays,
            // placeholders) — plausible for the picker, never auto-selected.
            score -= 40
        } else if profile.unbrandedTitleIsShare {
            // Known app with an unrecognized real title: the pop-out content
            // window often carries just the shared app/monitor name, so an
            // unbranded title is itself a share signal.
            score += 40
        }
        // Otherwise plausible for the picker, never auto-captured.
        return score
    }

    /// True when the window covers a whole display, within a tolerance that
    /// absorbs the menu bar, Dock, and rounding.
    static func isFullscreen(_ frame: CGRect, in displayFrames: [CGRect]) -> Bool {
        displayFrames.contains { display in
            abs(frame.width - display.width) <= 2
                && abs(frame.height - display.height) <= 80
                && frame.width > 0
        }
    }

    // MARK: Capture

    /// A window screenshot at the capture resolution (retina, scaled to the
    /// configured pixel budget).
    private func screenshot(of window: SCWindow) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let size = ScreenFrameTriage.scaledSize(
            for: CGSize(width: window.frame.width * 2, height: window.frame.height * 2),
            targetPixelCount: config.targetPixelCount
        )
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
        )
    }

    private func captureFrame() async {
        guard let windowID = currentWindowID, let meetingID else { return }

        // Fresh SCWindow each time — stale references go invalid when the
        // window server recycles state.
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let window = content.windows.first(where: { $0.windowID == windowID }) else {
            missedPolls += 1
            if missedPolls >= Self.missedPollLimit {
                detach(reason: .windowGone)
            }
            return
        }

        let image: CGImage
        do {
            image = try await screenshot(of: window)
        } catch {
            missedPolls += 1
            LogManager.send("Frame capture failed: \(error.localizedDescription)", category: .screen, level: .warning, meetingID: meetingID)
            if missedPolls >= Self.missedPollLimit {
                detach(reason: .windowGone)
            }
            return
        }
        missedPolls = 0

        let hash = ScreenFrameTriage.dHash(image)
        let distance = gate.lastKeptHash.map { ScreenFrameTriage.hammingDistance(hash, $0) }
        switch gate.precheck(hash) {
        case .stillPlaceholder:
            if gate.stillEmpty(), let sessionID = currentSessionID {
                closeEmptyShare(sessionID)
            }
            return
        case .unchanged:
            if let sessionID = currentSessionID { continuation?.yield(.frameDropped(sessionID: sessionID)) }
            LogManager.send("Frame dropped: unchanged (Δ\(distance ?? 0) < \(config.changeThreshold))", category: .screen, meetingID: meetingID)
            return
        case .readText:
            break
        }

        let coverage = ScreenFrameTriage.nonBackgroundFraction(image)
        var ocrText: String?
        var ocrAvailable = true
        do {
            ocrText = try await ScreenFrameTriage.recognizeText(in: image)
            noteOCR(failure: nil)
        } catch {
            ocrAvailable = false
            noteOCR(failure: error)
        }
        // The window may have changed while OCR ran.
        guard windowID == currentWindowID else { return }

        // Neither the app's "sharing has ended" placeholder nor an empty
        // pop-out is content: the frame is never kept, and the window stays
        // watched — the next presenter, or the next thing shared, often
        // lands in the same pop-out, and it's checked every few seconds
        // until it does.
        let verdict = ShareFrameGate.Verdict.classify(
            ocrText: ocrText,
            ocrAvailable: ocrAvailable,
            coverage: coverage,
            phrases: currentProfile?.shareEndedPhrases ?? ScreenFrameTriage.shareEndedPhrases
        )
        switch gate.decide(hash, verdict: verdict) {
        case .placeholder(let closesShare):
            if closesShare, let sessionID = currentSessionID {
                continuation?.yield(.frameDropped(sessionID: sessionID))
                LogManager.send("Share-ended placeholder in \"\(currentWindowTitle)\" (window \(windowID)) — share closed, frame dropped, still watching the window for the next share", category: .screen, meetingID: meetingID)
                endSession(sessionID, reason: .shareEnded)
            } else {
                LogManager.send("Placeholder showing in \"\(currentWindowTitle)\" (window \(windowID)) — waiting for content", category: .screen, meetingID: meetingID)
            }
            return
        case .empty(let closesShare):
            if let sessionID = currentSessionID {
                continuation?.yield(.frameDropped(sessionID: sessionID))
                if closesShare {
                    closeEmptyShare(sessionID)
                    return
                }
            }
            LogManager.send("Nothing shared in \"\(currentWindowTitle)\" (window \(windowID), \(String(format: "%.1f", coverage * 100))% non-background, OCR \(ocrAvailable ? "\(ocrText?.count ?? 0) chars" : "down")) — frame dropped, watching for content", category: .screen, meetingID: meetingID)
            return
        case .keep(let opensShare):
            if opensShare { startSession() }
        }
        guard let sessionID = currentSessionID else { return }

        // Without OCR there is no telling a visual-only change from a new
        // slide; marking every frame visual-only starved analysis while OCR
        // was down (91 of 161 frames skipped).
        let visualOnly = sequence > 0
            && ocrAvailable
            && lastKeptOCR.map { ScreenFrameTriage.isVisualOnlyChange(previousOCR: $0, currentOCR: ocrText) } == true

        guard let jpeg = Self.encodeJPEG(image, quality: config.jpegQuality) else {
            LogManager.send("Frame JPEG encode failed", category: .screen, level: .warning, meetingID: meetingID)
            return
        }

        let relativePath: String
        do {
            relativePath = try StorageManager.shared.writeFrame(
                jpeg, meetingID: meetingID, sessionID: sessionID, sequence: sequence
            )
        } catch {
            LogManager.send("Frame write failed: \(error.localizedDescription)", category: .screen, level: .error, meetingID: meetingID)
            return
        }

        let frame = KeptFrame(
            id: UUID(),
            sessionID: sessionID,
            sequence: sequence,
            capturedAt: Date(),
            relativeImagePath: relativePath,
            jpegData: jpeg,
            dHash: hash,
            ocrText: ocrText,
            isVisualOnlyChange: visualOnly,
            windowTitle: currentWindowTitle
        )
        sequence += 1
        keptCount += 1
        lastKeptOCR = ocrAvailable ? .some(ocrText) : nil
        continuation?.yield(.frameKept(frame))
        LogManager.send(
            "Frame kept #\(frame.sequence) (Δ\(distance.map(String.init) ?? "first"), \(jpeg.count / 1024) KB, OCR \(ocrText?.count ?? 0) chars\(visualOnly ? ", visual-only" : ""))",
            category: .screen,
            meetingID: meetingID
        )

        if keptCount >= config.maxKeptFrames {
            frameCapReached = true
            detach(reason: .capReached)
            LogManager.send("Frame cap reached (\(keptCount)) — capture stopped for this recording", category: .screen, level: .warning, meetingID: meetingID)
        }
    }

    // MARK: Diagnostics

    /// One line of `share-diagnostics/index.jsonl`.
    struct DiagnosticsEntry: Codable {
        let at: Date
        let windowID: CGWindowID
        let title: String
        let app: String
        let bundleID: String
        let frame: [Double]
        let layer: Int
        let score: Int
        /// The window capture is watching, and whether a share is open in it.
        let watched: Bool
        let shareOpen: Bool
        let ocrCharacters: Int
        let image: String
        /// `ScreenFrameTriage.nonBackgroundFraction` — for tuning the
        /// empty-frame thresholds against what the window really showed.
        let coverage: Double?
        /// The OCR error, when it threw (otherwise the text file is empty
        /// for no visible reason).
        let ocrError: String?
    }

    /// Developer diagnostic: a screenshot, its OCR text and its metadata for
    /// every on-screen window of a known meeting app — the meeting window
    /// included, popped out or not — so what Teams shows during an in-window
    /// share can be studied rather than guessed. Written next to the
    /// recording under `share-diagnostics/`, never analysed or uploaded.
    private func runDiagnostics() async {
        await captureDiagnostics()
        diagnosticsRunning = false
    }

    private func captureDiagnostics() async {
        guard let meetingID,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = Self.candidates(from: content.windows, displayFrames: content.displays.map(\.frame))
            .filter { ShareAppProfiles.profile(for: $0.bundleID) != nil }
        guard !candidates.isEmpty else { return }

        let stamp = Self.diagnosticsStamp.string(from: Date())
        let base = StorageManager.shared.recordingDirectory(for: meetingID)
            .appendingPathComponent("share-diagnostics", isDirectory: true)
        let folder = base.appendingPathComponent(stamp, isDirectory: true)
        var folderReady = false   // created on the first window that captures, so a failed tick leaves no empty folder
        diagnosticsCount += 1

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var lines: [String] = []
        for candidate in candidates {
            guard let window = windows[candidate.id] else { continue }
            guard let image = try? await screenshot(of: window),
                  let jpeg = Self.encodeJPEG(image, quality: config.jpegQuality) else { continue }
            if !folderReady {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    folderReady = true
                } catch {
                    LogManager.send("Share diagnostics: can't create \(folder.lastPathComponent): \(error.localizedDescription)", category: .screen, level: .warning, meetingID: meetingID)
                    return
                }
            }
            var ocr = ""
            var ocrError: String?
            do {
                ocr = try await ScreenFrameTriage.recognizeText(in: image) ?? ""
            } catch {
                ocrError = error.localizedDescription
            }
            let name = "window-\(candidate.id)"
            try? jpeg.write(to: folder.appendingPathComponent("\(name).jpg"), options: .atomic)
            try? ocr.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            let entry = DiagnosticsEntry(
                at: Date(), windowID: candidate.id, title: candidate.title, app: candidate.appName,
                bundleID: candidate.bundleID,
                frame: [candidate.frame.minX, candidate.frame.minY, candidate.frame.width, candidate.frame.height].map(Double.init),
                layer: candidate.windowLayer, score: candidate.score,
                watched: candidate.id == currentWindowID, shareOpen: candidate.id == currentWindowID && currentSessionID != nil,
                ocrCharacters: ocr.count, image: "\(stamp)/\(name).jpg",
                coverage: ScreenFrameTriage.nonBackgroundFraction(image), ocrError: ocrError
            )
            if let data = try? encoder.encode(entry), let line = String(data: data, encoding: .utf8) { lines.append(line) }
        }
        let index = base.appendingPathComponent("index.jsonl")
        let text = lines.map { $0 + "\n" }.joined()
        if let handle = try? FileHandle(forWritingTo: index) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: index, atomically: true, encoding: .utf8)
        }
        LogManager.send("Share diagnostics: \(lines.count) window(s) → share-diagnostics/\(stamp)", category: .screen, meetingID: meetingID)
    }

    private static let diagnosticsStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HHmmss"
        return formatter
    }()

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
