import XCTest
@testable import Grey_Eminence

/// Search indexing waits for a running job, and must not wait on a failed one:
/// that state never clears by itself.
@MainActor
final class ReProcessingStateTests: XCTestCase {
    func testOnlyARunningJobCountsAsReProcessing() {
        let meeting = Meeting(title: "Test")
        XCTAssertFalse(meeting.isReProcessing)
        for state in ReProcessingState.allCases {
            meeting.reProcessingState = state.rawValue
            XCTAssertEqual(meeting.isReProcessing, state != .failed, state.rawValue)
        }
    }
}
