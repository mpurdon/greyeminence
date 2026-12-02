import AppKit
import XCTest
@testable import Grey_Eminence

@MainActor
final class SplitTitlebarBackgroundSuppressorTests: XCTestCase {
    private func makeBackground() throws -> NSView {
        // Only macOS 26+ has the view (CI runs macOS 15, where the suppressor
        // has nothing to do), so there it can't be tested.
        guard let cls = NSClassFromString("NSTitlebarBackgroundView") as? NSView.Type else {
            throw XCTSkip("NSTitlebarBackgroundView exists on macOS 26 and later")
        }
        return cls.init(frame: NSRect(x: 0, y: 0, width: 100, height: 52))
    }

    func testHidesTitlebarBackgroundInSplitView() throws {
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let background = try makeBackground()
        splitView.addSubview(background)

        SplitTitlebarBackgroundSuppressor.suppress(in: splitView)

        XCTAssertTrue(background.isHidden)
    }

    func testLeavesOtherSubviewsAlone() throws {
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let ordinary = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 52))
        splitView.addSubview(ordinary)

        SplitTitlebarBackgroundSuppressor.suppress(in: splitView)

        XCTAssertFalse(ordinary.isHidden)
    }
}
