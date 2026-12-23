import XCTest
@testable import MirageUpdater

final class UpdateWatchdogTests: XCTestCase {
    func testAStepThatStopsFiresOnceAndProgressHoldsItOff() {
        let fired = expectation(description: "stalled")
        fired.assertForOverFulfill = true
        let w = UpdateWatchdog(limit: 0.3, every: 0.1) { phase in XCTAssertEqual(phase, .downloading); fired.fulfill() }
        w.progress(.downloading)
        wait(for: [fired], timeout: 3)
        w.finish()
    }

    func testFinishedOrPastTheSwapNeverFires() {
        let none = expectation(description: "no stall"); none.isInverted = true
        let a = UpdateWatchdog(limit: 0.2, every: 0.05) { _ in none.fulfill() }
        a.finish()
        let b = UpdateWatchdog(limit: 0.2, every: 0.05) { _ in none.fulfill() }
        b.progress(.installing)
        wait(for: [none], timeout: 0.8)
        b.finish()
    }
}
