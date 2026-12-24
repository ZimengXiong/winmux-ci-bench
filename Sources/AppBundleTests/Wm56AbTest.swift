@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class Wm56AbTest: XCTestCase {
    private func time(_ count: Int, _ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        for _ in 0 ..< count { body() }
        let elapsed = ContinuousClock.now - start
        return (Double(elapsed.components.seconds) * 1e6 + Double(elapsed.components.attoseconds) / 1e12) / Double(count)
    }

    private func compare(_ name: String, _ count: Int, old: () -> Void, new: () -> Void) {
        old()
        new()
        var a: [Double] = []
        var b: [Double] = []
        for _ in 0 ..< 15 {
            a.append(time(count, old))
            b.append(time(count, new))
        }
        a.sort()
        b.sort()
        print("PROBE \(name) old_us=\(a[7]) [\(a[3])-\(a[11])] new_us=\(b[7]) [\(b[3])-\(b[11])]")
    }

    func testCompare() async throws {
        setUpWorkspacesForTests()
        TrayMenuModel.shared.isEnabled = true
        config.workspaceSidebar.enabled = true
        WorkspaceSidebarPanel.refreshAll()
        let panel = try XCTUnwrap(WorkspaceSidebarPanel.visiblePanels.first)
        compare("fullscreen_update", 10, old: { updateNativeFullscreenChromeSuppression() }, new: { updateNativeFullscreenChromeSuppression(canReuseWindowList: true) })
        compare("sidebar_refresh", 20, old: {
            WorkspaceSidebarPanel.refreshAll()
            panel.orderFrontRegardless()
        }, new: { WorkspaceSidebarPanel.refreshAll() })
        compare("mouse_move_no_left_display", 500, old: {
            WorkspaceSidebarPanel.trapCursorForVisiblePanelsIfNeeded()
            _ = currentSessionModifierFlags()
            _ = isMouseWindowDragInProgress()
        }, new: { WorkspaceSidebarPanel.trapCursorForVisiblePanelsIfNeeded() })
        let root = focus.workspace.rootTilingContainer
        let windows = (0 ..< 20).map { TestWindow.new(id: UInt32(8000 + $0), parent: root) }
        windows[0].lastAppliedLayoutPhysicalRect = Rect(topLeftX: 0, topLeftY: 0, width: 100, height: 500)
        let rect = Rect(topLeftX: 0, topLeftY: 0, width: 140, height: 500)
        compare("resize_preview_20_windows", 10, old: {
            syncClosedWindowsCacheToCurrentWorld()
            updateCompositedResizePreview(windows[0], rect: rect)
        }, new: { updateCompositedResizePreview(windows[0], rect: rect) })
        cancelManipulatedWithMouseState()
        print("PROBE screen_capture_allowed=\(CGPreflightScreenCaptureAccess())")
        let missing: UInt32 = 4_000_000_000
        compare("failed_corner_capture", 10, old: { _ = estimateWindowPreviewCornerRadiusFromImage(windowId: missing) }, new: { _ = estimatedWindowPreviewCornerRadius(for: missing) })
        try await Task.sleep(for: .milliseconds(400))
    }
}
