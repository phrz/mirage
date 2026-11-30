import XCTest
@testable import MirageCore

final class StreamScaleTests: XCTestCase {
    func testSnapsOnlyNearNative() {
        XCTAssertTrue(StreamScale.snapsToNative(requestedWidth: 3022, nativeWidth: 3200))   // mac-daddy from a full-screen MacBook
        XCTAssertTrue(StreamScale.snapsToNative(requestedWidth: 3200, nativeWidth: 3200))
        XCTAssertFalse(StreamScale.snapsToNative(requestedWidth: 2560, nativeWidth: 3200), "20 % off: no snap, and never to another fraction")
        XCTAssertFalse(StreamScale.snapsToNative(requestedWidth: 1600, nativeWidth: 3200))
    }
}

final class NativeStreamTests: XCTestCase {
    /// iOS asks for `StreamScale.nativeRequest`: whatever the display, the host resolves it to the display's own pixels,
    /// in either orientation of the phone (the request does not depend on it).
    func testNativeRequestResolvesToNativePixels() {
        for native in [(3024.0, 1964.0), (3200.0, 1800.0), (6016.0, 3384.0), (2560.0, 1600.0), (1440.0, 2560.0), (7680.0, 4320.0)] {
            let r = StreamScale.resolve(requested: StreamScale.nativeRequest, nativePixels: native, snapNative: true)
            XCTAssertEqual(r.width, Int(native.0) & ~1); XCTAssertEqual(r.height, Int(native.1) & ~1)
            let off = StreamScale.resolve(requested: StreamScale.nativeRequest, nativePixels: native, snapNative: false)
            XCTAssertEqual(off.width, Int(native.0) & ~1, "never beyond native, so no snap is needed")
        }
    }

    /// The old fit-sized iOS stream (an iPhone 17 Pro's portrait safe area, 1206×2334 px) was a third of a MacBook's pixels
    /// and changed with the orientation; requests near native still snap to it (the Mac viewer's full-screen window).
    func testFitRequestsAndSnap() {
        let mac = (3024.0, 1964.0)
        let portrait = StreamScale.resolve(requested: (1206, 2334), nativePixels: mac, snapNative: true)
        XCTAssertEqual(portrait.width, 1206); XCTAssertEqual(portrait.height, 782)
        let landscape = StreamScale.resolve(requested: (2622, 1206), nativePixels: mac, snapNative: true)
        XCTAssertNotEqual(landscape.width, portrait.width, "a fit-sized stream re-streams on rotation")
        let window = StreamScale.resolve(requested: (2880, 1800), nativePixels: mac, snapNative: true)
        XCTAssertEqual(window.width, 3024, "within 15 % of native: the Mac viewer's snap")
    }
}

final class FitScaleTests: XCTestCase {
    func testOneHostPixelPerViewerPixel() {
        // The open Duo (951x669 pt at 3x): 1426x1003 host points at 2x, its own 2853x2007 pixels.
        XCTAssertEqual(FitScale.hostPointsPerPoint(size: (951, 669), screenScale: 3), 1.5)
        // A 2x iPad: its own points.
        XCTAssertEqual(FitScale.hostPointsPerPoint(size: (1194, 834), screenScale: 2), 1)
        // Never fewer host points than the viewer's.
        XCTAssertEqual(FitScale.hostPointsPerPoint(size: (1194, 834), screenScale: 1), 1)
    }

    func testSmallScreensGetAViableDesktop() {
        // A phone upright (466x678 pt at 3x): 699 pt wide pixel-exact; drawn 1024 wide and scaled down instead.
        let k = FitScale.hostPointsPerPoint(size: (466, 678), screenScale: 3)
        XCTAssertEqual(466 * k, 1024, accuracy: 0.001)
        // Landscape and short: the height decides.
        let s = FitScale.hostPointsPerPoint(size: (900, 300), screenScale: 3)
        XCTAssertEqual(300 * s, 640, accuracy: 0.001)
        // Unified: pixel-exact alone.
        XCTAssertEqual(FitScale.hostPointsPerPoint(size: (466, 678), screenScale: 3, minimum: nil), 1.5)
    }
}
