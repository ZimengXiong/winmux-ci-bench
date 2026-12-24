@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class Wm56ProbeTest: XCTestCase {
    private var dir: URL { generatedConfigUrl().deletingLastPathComponent() }

    override func setUp() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setUpWorkspacesForTests()
        TrayMenuModel.shared.isEnabled = true
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    }

    private let badBytes = Data("# caf".utf8) + Data([0xE9]) + Data("\nstart-at-login = false\n[gaps]\ninner.horizontal = 9\n".utf8)

    func testBugNonUtf8ConfigSurvivesRenamesAndColors() throws {
        try badBytes.write(to: generatedConfigUrl())
        XCTAssertEqual(preferredEditableConfigUrl().path, generatedConfigUrl().path)
        try? persistWorkspaceSidebarLabel(workspaceName: "1", label: "One")
        XCTAssertEqual(try Data(contentsOf: generatedConfigUrl()), badBytes)
        try? persistWorkspaceSidebarProjectLabel(projectId: "p", label: "P")
        XCTAssertEqual(try Data(contentsOf: generatedConfigUrl()), badBytes)
        try? persistWorkspaceSidebarProjectColor(projectId: "p", colorHex: "#60A5FA")
        XCTAssertEqual(try Data(contentsOf: generatedConfigUrl()), badBytes)
    }

    func testBugFailedConfigWriteKeepsTheWholeProject() throws {
        try Data("start-at-login = false\n".utf8).write(to: generatedConfigUrl())
        let project = createWorkspaceProject()
        let workspace = try XCTUnwrap(Workspace.all.first { $0.projectId == project.id })
        let window = TestWindow.new(id: 7001, parent: workspace.rootTilingContainer)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        XCTAssertThrowsError(try deleteWorkspaceProject(project.id))
        XCTAssertNotNil(winMuxWorkspaceState.projectsById[project.id])
        XCTAssertNotNil(config.workspaceSidebar.projectLabels[project.id.rawValue])
        XCTAssertTrue(window.nodeWorkspace === workspace)
    }

    func testBugFailedConfigWriteDoesNotCloseWindows() async throws {
        try Data("start-at-login = false\n".utf8).write(to: generatedConfigUrl())
        let project = createWorkspaceProject()
        let workspace = try XCTUnwrap(Workspace.all.first { $0.projectId == project.id })
        let window = TestWindow.new(id: 7002, parent: workspace.rootTilingContainer)
        config.workspaceSidebar.projectDeletionAction = .closeWindows
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        do {
            try await deleteWorkspaceProjectFromSidebar(project.id)
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(window.nodeWorkspace === workspace)
        XCTAssertNotNil(winMuxWorkspaceState.projectsById[project.id])
    }

    func testDeletingStillRemovesLabelAndColorFromDisk() throws {
        try Data("start-at-login = false\n".utf8).write(to: generatedConfigUrl())
        let project = createWorkspaceProject()
        try persistWorkspaceSidebarProjectColor(projectId: project.id.rawValue, colorHex: "#60A5FA")
        config.workspaceSidebar.projectColors[project.id.rawValue] = "#60A5FA"
        XCTAssertTrue(try String(contentsOf: generatedConfigUrl(), encoding: .utf8).contains("60A5FA"))
        try deleteWorkspaceProject(project.id)
        let text = try String(contentsOf: generatedConfigUrl(), encoding: .utf8)
        XCTAssertFalse(text.contains("60A5FA"))
        XCTAssertFalse(text.contains(project.id.rawValue))
        XCTAssertTrue(text.contains("start-at-login = false"))
        XCTAssertNil(winMuxWorkspaceState.projectsById[project.id])
    }

    func testDeletingAnUnsavedProjectWorksWithAnUnreadableConfig() throws {
        let project = createWorkspaceProject()
        config.workspaceSidebar.projectLabels.removeValue(forKey: project.id.rawValue)
        try badBytes.write(to: generatedConfigUrl())
        try deleteWorkspaceProject(project.id)
        XCTAssertNil(winMuxWorkspaceState.projectsById[project.id])
        XCTAssertEqual(try Data(contentsOf: generatedConfigUrl()), badBytes)
    }

    private func probe(_ name: String, _ count: Int, _ body: () -> Void) {
        body()
        var runs: [Double] = []
        for _ in 0 ..< 5 {
            let start = ContinuousClock.now
            for _ in 0 ..< count { body() }
            let elapsed = ContinuousClock.now - start
            runs.append(Double(elapsed.components.attoseconds) / 1e12 / Double(count) + Double(elapsed.components.seconds) * 1e6 / Double(count))
        }
        print("PROBE \(name) median_us=\(runs.sorted()[2]) runs=\(runs.map { Int($0) })")
    }

    func testMeasure() throws {
        config.workspaceSidebar.enabled = true
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        print("PROBE screens=\(NSScreen.screens.count) onscreen_windows=\(list?.count ?? -1)")
        probe("suppression_update", 50) { updateNativeFullscreenChromeSuppression() }
        WorkspaceSidebarPanel.refreshAll()
        print("PROBE visible_sidebars=\(WorkspaceSidebarPanel.visiblePanels.count)")
        probe("sidebar_refresh_all", 50) { WorkspaceSidebarPanel.refreshAll() }
        probe("edge_check_per_mouse_move", 2000) { WorkspaceSidebarPanel.trapCursorForVisiblePanelsIfNeeded() }
        let root = focus.workspace.rootTilingContainer
        let windows = (0 ..< 20).map { TestWindow.new(id: UInt32(8000 + $0), parent: root) }
        probe("layout_copy_20_windows", 200) { syncClosedWindowsCacheToCurrentWorld() }
        windows[0].lastAppliedLayoutPhysicalRect = Rect(topLeftX: 0, topLeftY: 0, width: 100, height: 500)
        probe("resize_preview_20_windows", 50) { updateCompositedResizePreview(windows[0], rect: Rect(topLeftX: 0, topLeftY: 0, width: 140, height: 500)) }
        cancelManipulatedWithMouseState()
    }

    func testSidebarComesBackAfterBeingHidden() throws {
        config.workspaceSidebar.enabled = true
        WorkspaceSidebarPanel.refreshAll()
        let panel = try XCTUnwrap(WorkspaceSidebarPanel.visiblePanels.first)
        panel.orderOut(nil)
        XCTAssertFalse(panel.isVisible)
        WorkspaceSidebarPanel.refreshAll()
        XCTAssertTrue(panel.isVisible)
        config.workspaceSidebar.stayOnTop.toggle()
        WorkspaceSidebarPanel.refreshAll()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.level, workspaceSidebarPanelLevel(stayOnTop: config.workspaceSidebar.stayOnTop))
    }
}
