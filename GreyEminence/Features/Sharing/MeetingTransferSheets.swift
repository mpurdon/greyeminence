import SwiftUI

/// The export and import sheets, on a main window's root view. Requests come
/// through `MeetingTransferCenter`; only the window it names presents them.
struct MeetingTransferSheets: ViewModifier {
    /// Select a meeting in this window: a new import, or the copy already
    /// in the library.
    let onOpenMeeting: (Meeting) -> Void

    @State private var hostingWindow: ObjectIdentifier?
    private var transfer = MeetingTransferCenter.shared

    init(onOpenMeeting: @escaping (Meeting) -> Void) {
        self.onOpenMeeting = onOpenMeeting
    }

    func body(content: Content) -> some View {
        content
            .background(HostingWindowReader { window in
                hostingWindow = ObjectIdentifier(window)
                transfer.registerMainWindow(ObjectIdentifier(window))
            })
            // A file opened from Finder comes to this window (via
            // AppLifecycleCoordinator) instead of SwiftUI opening another.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .sheet(item: exportTarget) { meeting in
                MeetingExportSheet(meeting: meeting)
            }
            .sheet(item: pendingImport) { pending in
                MeetingImportSheet(url: pending.url, onOpen: onOpenMeeting)
            }
            .sheet(item: pendingRecording) { pending in
                RecordingImportSheet(url: pending.url, onOpen: onOpenMeeting)
            }
    }

    private var exportTarget: Binding<Meeting?> {
        Binding(
            get: { transfer.presents(in: hostingWindow) ? transfer.exportTarget : nil },
            set: { if $0 == nil { transfer.finishExport() } }
        )
    }

    private var pendingImport: Binding<PendingImport?> {
        Binding(
            get: {
                guard transfer.presents(in: hostingWindow) else { return nil }
                return transfer.pendingImports.first.map(PendingImport.init)
            },
            set: { if $0 == nil { transfer.finishCurrentImport() } }
        )
    }

    private var pendingRecording: Binding<PendingImport?> {
        Binding(
            get: {
                guard transfer.presents(in: hostingWindow),
                      transfer.pendingImports.isEmpty else { return nil }
                return transfer.pendingRecordings.first.map(PendingImport.init)
            },
            set: { if $0 == nil { transfer.finishCurrentRecordingImport() } }
        )
    }

    /// A file waiting in `pendingImports`, as a sheet item.
    struct PendingImport: Identifiable {
        let url: URL
        var id: URL { url }
    }
}
