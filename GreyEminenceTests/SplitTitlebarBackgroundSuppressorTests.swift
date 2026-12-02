import AppKit
import XCTest
@testable import Grey_Eminence

@MainActor
final class SplitTitlebarBackgroundSuppressorTests: XCTestCase {
    private func makeBackground() throws -> NSView {
        let cls = try XCTUnwrap(NSClassFromString("NSTitlebarBackgroundView") as? NSView.Type,
                                "NSTitlebarBackgroundView is macOS 26+")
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
