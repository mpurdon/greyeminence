import AppKit
import ObjectiveC

/// Keeps macOS 26+ from painting a 52pt gray band across the top of a
/// `NavigationSplitView`'s detail column.
///
/// AppKit gives every split-view item an `NSTitlebarBackgroundView` at the
/// top of its content, sized to the titlebar, so a full-height split view's
/// content can scroll under the toolbar with a blur. Our split views are laid
/// out *below* the toolbar (the sidebar rail and the status bars share the
/// window, and `ignoresSafeArea` doesn't move them), so that region lands on
/// the screen's header instead: its `windowBackground` fill showed as a band
/// that smeared the meeting title and ID.
///
/// There is no public switch for it — `allowsFullHeightLayout`,
/// `automaticallyAdjustsSafeAreaInsets` and `titlebarSeparatorStyle` were all
/// tried and none removes it — so the detail column's copy is hidden. The
/// sidebar's copy is left alone: it belongs to the sidebar glass, and the
/// list's own scroll-edge blur under its sticky section headers is separate
/// and unaffected.
///
/// AppKit adds the view after the split view's first layout, and again when a
/// screen change builds a new split view, so split views are remembered (weakly)
/// when they first lay out and re-checked on each window update. Matching is by
/// class name and by direct children of an `NSSplitView`; if AppKit renames or
/// restructures this the band simply comes back and nothing crashes.
@MainActor
enum SplitTitlebarBackgroundSuppressor {
    private static var observers: [NSObjectProtocol] = []
    private static let splitViews = NSHashTable<NSSplitView>.weakObjects()
    private static let backgroundClass: AnyClass? = NSClassFromString("NSTitlebarBackgroundView")

    static func install() {
        guard observers.isEmpty, backgroundClass != nil else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main) { note in
            guard let splitView = note.object as? NSSplitView else { return }
            MainActor.assumeIsolated {
                splitViews.add(splitView)
                suppress(in: splitView)
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for splitView in splitViews.allObjects { suppress(in: splitView) }
            }
        })
    }

    static func suppress(in splitView: NSSplitView) {
        guard let backgroundClass else { return }
        for view in splitView.subviews where !view.isHidden && view.isKind(of: backgroundClass) && !belongsToSidebar(view) {
            view.isHidden = true
        }
    }

    /// The titlebar background of a sidebar item sits over its glass; the
    /// detail's does not. Read through the private ivar only if it exists.
    private static func belongsToSidebar(_ background: NSView) -> Bool {
        guard class_getInstanceVariable(type(of: background), "_associatedSplitViewItemView") != nil,
              let wrapper = background.value(forKey: "_associatedSplitViewItemView") as? NSView else { return false }
        return wrapper.subviews.contains { String(describing: type(of: $0)) == "NSGlassEffectView" }
    }
}
