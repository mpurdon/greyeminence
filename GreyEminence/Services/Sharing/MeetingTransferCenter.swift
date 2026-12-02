import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Requests to export or import a meeting, from wherever they start — a
/// context menu, the File menu, a `.greymeeting` file opened in Finder — to
/// the root view, which presents the sheet. A context menu can't own a sheet,
/// and a file opened at launch arrives before any view exists to show it.
///
/// Every main window's root view watches this, so each request names the one
/// window that presents it: otherwise a second window (File → New Window)
/// shows the same sheet twice.
@Observable
@MainActor
final class MeetingTransferCenter {
    static let shared = MeetingTransferCenter()

    /// The meeting whose export sheet is showing.
    private(set) var exportTarget: Meeting?

    /// Files waiting to be imported, oldest first. The import sheet shows the
    /// first and drops it when done.
    private(set) var pendingImports: [URL] = []

    /// Audio and video files waiting to be imported as meetings, oldest
    /// first, shown by `RecordingImportSheet`.
    private(set) var pendingRecordings: [URL] = []

    /// The main window that presents the current request. `nil` until one
    /// is known — at launch, a file can arrive first — in which case the
    /// first main window to appear takes it. Identity rather than
    /// `windowNumber`, which is not assigned until a window is on screen.
    private(set) var presenter: ObjectIdentifier?

    /// Main windows whose root view has appeared. Closed windows linger here
    /// but never match: they drop out of `NSApp.orderedWindows`.
    private var mainWindows: Set<ObjectIdentifier> = []

    private init() {}

    func requestExport(_ meeting: Meeting) {
        choosePresenter()
        exportTarget = meeting
    }

    func finishExport() {
        exportTarget = nil
    }

    func requestImport(_ urls: [URL]) {
        let meetingFiles = urls.filter { $0.pathExtension.lowercased() == MeetingArchive.fileExtension }
        let recordings = urls.filter(RecordingMedia.isMediaFile)
        guard !meetingFiles.isEmpty || !recordings.isEmpty else { return }
        if pendingImports.isEmpty, pendingRecordings.isEmpty { choosePresenter() }
        pendingImports.append(contentsOf: meetingFiles.filter { !pendingImports.contains($0) })
        pendingRecordings.append(contentsOf: recordings.filter { !pendingRecordings.contains($0) })
    }

    func finishCurrentRecordingImport() {
        guard !pendingRecordings.isEmpty else { return }
        pendingRecordings.removeFirst()
    }

    func finishCurrentImport() {
        guard !pendingImports.isEmpty else { return }
        pendingImports.removeFirst()
    }

    /// Imported meetings to analyse as soon as they are shown. The meeting
    /// view runs the analysis — the same pass as Reanalyze — so an import
    /// just asks for it here.
    private var analysisRequests: Set<UUID> = []

    func requestAnalysis(of meetingID: UUID) {
        analysisRequests.insert(meetingID)
    }

    /// True once per request: the view that takes it runs the analysis.
    func takeAnalysisRequest(for meetingID: UUID) -> Bool {
        analysisRequests.remove(meetingID) != nil
    }

    /// File → Import Meeting…
    func chooseFilesToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [MeetingArchive.utType]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "Import Meeting"
        panel.message = "Choose a meeting exported from Grey Eminence (.\(MeetingArchive.fileExtension))"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        requestImport(panel.urls)
    }

    /// File → Import Recording…
    func chooseRecordingsToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = RecordingMedia.contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "Import Recording"
        panel.message = "Choose an audio or video recording, such as a Teams call, to transcribe and analyze"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        requestImport(panel.urls)
    }

    // MARK: - Windows

    /// A root view's window, once it has one.
    func registerMainWindow(_ window: ObjectIdentifier) {
        mainWindows.insert(window)
        let waiting = exportTarget != nil || !pendingImports.isEmpty || !pendingRecordings.isEmpty
        if presenter == nil, waiting { presenter = window }
    }

    /// Whether the root view in `window` shows the sheets.
    func presents(in window: ObjectIdentifier?) -> Bool {
        guard let presenter else { return true }
        return presenter == window
    }

    /// The frontmost main window: where the context menu or File menu was
    /// used, or where a file opened from Finder is most likely to be seen.
    private func choosePresenter() {
        presenter = NSApp.orderedWindows.first { mainWindows.contains(ObjectIdentifier($0)) }.map(ObjectIdentifier.init)
    }
}

/// Reports the window a view is in, for `MeetingTransferCenter`.
struct HostingWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        ReaderView(onWindow: onWindow)
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        let onWindow: (NSWindow) -> Void

        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
