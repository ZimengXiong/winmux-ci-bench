@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class Wm56FixedTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        TrayMenuModel.shared.isEnabled = true
    }

    func testWindowListIsReusedOnlyForTheSameKeyAndTime() {
        var cache = FullscreenWindowListCache()
        let now = ContinuousClock.now
        let key = FullscreenWindowListKey(frontmostPid: 1, managedWindowIds: [1, 2], frameGeneration: 5)
        XCTAssertNil(cache.reusable(for: key, now: now))
        cache.store([], for: key, now: now)
        XCTAssertNotNil(cache.reusable(for: key, now: now + .milliseconds(249)))
        XCTAssertNil(cache.reusable(for: key, now: now + .milliseconds(250)))
        XCTAssertNil(cache.reusable(for: FullscreenWindowListKey(frontmostPid: 2, managedWindowIds: [1, 2], frameGeneration: 5), now: now))
        XCTAssertNil(cache.reusable(for: FullscreenWindowListKey(frontmostPid: 1, managedWindowIds: [1, 2, 3], frameGeneration: 5), now: now))
        XCTAssertNil(cache.reusable(for: FullscreenWindowListKey(frontmostPid: 1, managedWindowIds: [1, 2], frameGeneration: 6), now: now))
        cache.invalidate()
        XCTAssertNil(cache.reusable(for: key, now: now))
    }

    func testFrameGenerationMovesOnlyWhenTheFrameChanges() {
        let id: UInt32 = 990_001
        var record = AxFrameRecord(requestedTopLeft: .zero, requestedSize: CGSize(width: 10, height: 10), observed: nil, isSizeAcknowledged: false, requestSerial: 1, writtenAt: .now)
        AxFrameRecords[id] = record
        let first = AxFrameRecords.generation
        record.requestSerial = 2
        AxFrameRecords[id] = record
        _ = AxFrameRecords.registerRequest(id)
        XCTAssertEqual(AxFrameRecords.generation, first)
        record.observed = Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10)
        AxFrameRecords[id] = record
        XCTAssertGreaterThan(AxFrameRecords.generation, first)
        AxFrameRecords.remove(id)
    }

    func testMeasureReuse() async throws {
        func time(_ name: String, _ reuse: Bool) {
            updateNativeFullscreenChromeSuppression()
            let start = ContinuousClock.now
            for _ in 0 ..< 20 { updateNativeFullscreenChromeSuppression(canReuseWindowList: reuse) }
            let elapsed = ContinuousClock.now - start
            print("PROBE \(name) us=\(Double(elapsed.components.attoseconds) / 1e12 / 20)")
        }
        for _ in 0 ..< 3 {
            time("suppression_fresh", false)
            time("suppression_reused", true)
        }
        try await Task.sleep(for: .milliseconds(400))
    }
}
