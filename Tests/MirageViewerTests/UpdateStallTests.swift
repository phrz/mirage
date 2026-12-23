import XCTest
@testable import mirage_viewer
@testable import MirageCore

/// phrz-mbp-m5, 2026-12-23: Update Now said "Updating Mirage…" for good while the host had stopped. A step the host stops
/// answering about ends, and the card offers Update Now again once closed.
@MainActor
final class UpdateStallTests: XCTestCase {
    private let checking = ControlMessage.UpdateStatus(phase: .checking, message: "Checking for the update…", yours: true)

    func testAnUpdateTheHostNeverStartsEndsAfter90Seconds() {
        let m = LocalHostUpdate(), t0 = Date()
        m.apply(event: checking, updating: nil, lastUpdate: nil, now: t0, fromHost: false)
        m.checkStall(now: t0.addingTimeInterval(60))
        XCTAssertEqual(m.step?.phase, .checking)
        m.checkStall(now: t0.addingTimeInterval(91))
        XCTAssertEqual(m.step?.phase, .failed)
        XCTAssertEqual(m.step?.message, "The update didn't start.")
        m.dismissStep()
        XCTAssertNil(m.step)
    }

    func testAnUpdateThatStopsMovingEndsAfter12Minutes() {
        let m = LocalHostUpdate(), t0 = Date()
        m.apply(event: checking, updating: nil, lastUpdate: nil, now: t0, fromHost: false)
        m.apply(event: .init(phase: .downloading, message: "downloading", yours: true), updating: nil, lastUpdate: nil, now: t0.addingTimeInterval(2))
        m.checkStall(now: t0.addingTimeInterval(5 * 60))
        XCTAssertEqual(m.step?.phase, .downloading, "the host answered: it has longer")
        m.checkStall(now: t0.addingTimeInterval(13 * 60))
        XCTAssertEqual(m.step?.message, "The update stopped responding.")
    }

    func testAFinishedUpdateIsLeftAlone() {
        let m = LocalHostUpdate(), t0 = Date()
        m.apply(event: checking, updating: nil, lastUpdate: nil, now: t0, fromHost: false)
        m.apply(event: .init(phase: .done, message: "Up to date", yours: true), updating: nil, lastUpdate: nil, now: t0.addingTimeInterval(1))
        m.checkStall(now: t0.addingTimeInterval(3600))
        XCTAssertNil(m.step)
    }
}
