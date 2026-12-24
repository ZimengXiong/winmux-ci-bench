@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class LayoutStateTest: XCTestCase {
    private var windows: [UInt32: TestWindow] = [:]

    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        config.windowTabs.enabled = true
        config.gaps = .zero
        config.workspaceSidebar.enabled = false
        setMonitorsForTests([display(width: 1920, height: 1080)])
        windows = [:]
        for child in macosMinimizedWindowsContainer.children { child.unbindFromParent() }
    }

    override func tearDown() async throws {
        windowRegistryForTests = nil
        setUpWorkspacesForTests()
    }

    private var root: TilingContainer { focus.workspace.rootTilingContainer }

    private func display(width: CGFloat, height: CGFloat) -> TestMonitor {
        let rect = Rect(topLeftX: 0, topLeftY: 0, width: width, height: height)
        return TestMonitor(monitorAppKitNsScreenScreensId: 1, name: "display", rect: rect, visibleRect: rect, isMain: true)
    }

    @discardableResult
    private func open(_ id: UInt32, in parent: NonLeafTreeNodeObject? = nil) -> TestWindow {
        let window = TestWindow.new(id: id, parent: parent ?? root, adaptiveWeight: WEIGHT_AUTO)
        windows[id] = window
        windowRegistryForTests = windows
        _ = window.focusWindow()
        return window
    }

    private func openLikeTheApp(_ id: UInt32) {
        let binding = bindingDataForNewRegularWindow(focus.workspace, window: nil)
        let window = open(id, in: binding.parent)
        window.bind(to: binding.parent, adaptiveWeight: binding.adaptiveWeight, index: binding.index)
    }

    private func run(_ command: String, on id: UInt32) async throws {
        _ = windows[id]?.focusWindow()
        _ = try await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
    }

    private func assertEveryWindowHasOnePlace(line: UInt = #line) {
        let placed = (focus.workspace.allLeafWindowsRecursive.map(\.windowId) +
            macosMinimizedWindowsContainer.children.compactMap { ($0 as? Window)?.windowId }).sorted()
        XCTAssertEqual(placed, windows.keys.sorted(), line: line)
        XCTAssertEqual(focus.workspace.children.count { $0 is TilingContainer }, 1, line: line)
    }

    private func layoutSizes() async throws -> [CGFloat] {
        try await focus.workspace.layoutWorkspace()
        return root.children.compactMap(\.lastAppliedLayoutPhysicalRect).map { $0.getDimension(root.orientation) }
    }

    private func assertUsable(_ sizes: [CGFloat], total: CGFloat, line: UInt = #line) {
        XCTAssertTrue(sizes.allSatisfy { $0 >= minimumTiledResizeWeight - 0.001 }, "\(sizes)", line: line)
        XCTAssertEqual(sizes.reduce(0, +), total, accuracy: 0.001, "\(sizes)", line: line)
    }

    func testOpeningAWindowKeepsNarrowTilesOnScreen() async throws {
        open(1)
        open(2)
        _ = try await layoutSizes()
        try await run("resize width -5000", on: 1)
        assertUsable(try await layoutSizes(), total: 1920)
        openLikeTheApp(3)
        assertUsable(try await layoutSizes(), total: 1920)
    }

    func testChangingOrientationKeepsNarrowTilesOnScreen() async throws {
        open(1)
        open(2)
        _ = try await layoutSizes()
        try await run("resize width -5000", on: 1)
        _ = try await layoutSizes()
        try await run("layout horizontal vertical", on: 1)
        assertUsable(try await layoutSizes(), total: 1079)
    }

    func testMovingToASmallerDisplayKeepsNarrowTilesOnScreen() async throws {
        setMonitorsForTests([display(width: 3840, height: 2160)])
        open(1)
        open(2)
        _ = try await layoutSizes()
        try await run("resize width -5000", on: 1)
        _ = try await layoutSizes()
        setMonitorsForTests([display(width: 1512, height: 982)])
        assertUsable(try await layoutSizes(), total: 1512)
    }

    func testDroppingATabOnItsOwnGroupIsNotASwap() async throws {
        let group = TilingContainer(parent: root, adaptiveWeight: WEIGHT_AUTO, .v, .tabGroup, index: INDEX_BIND_LAST)
        open(3)
        let target = open(2, in: group)
        let source = open(1, in: group)
        try await focus.workspace.layoutWorkspace()
        let groupRect = group.lastAppliedLayoutPhysicalRect.orDie()
        source.recordAuthoritativeActualRect(source.lastAppliedLayoutPhysicalRect)
        source.lastAppliedLayoutPhysicalRect = nil

        let destination = currentWindowDragIntentDestination(
            sourceWindow: source,
            mouseLocation: groupRect.center,
            subject: .window,
            detachOrigin: .window,
        )
        XCTAssertNotEqual(destination?.kind, .swap(targetWindowId: target.windowId))
        XCTAssertFalse(applyWindowSwapDragIntent(sourceWindow: source, sourceSubject: .window, targetWindow: target))
        assertEveryWindowHasOnePlace()
    }

    func testSwapBetweenATabAndAWindowNestedInItsGroup() async throws {
        open(1)
        open(2)
        open(3)
        try await run("join-with right", on: 1)
        try await run("layout tab-group", on: 3)
        XCTAssertTrue(windows[1]?.parent?.parent === windows[3]?.parent)
        let nested = windows[1]?.parent
        try await run("swap right", on: 1)
        assertEveryWindowHasOnePlace()
        XCTAssertTrue(windows[3]?.parent === nested)
        XCTAssertEqual((windows[1]?.parent as? TilingContainer)?.layout, .tabGroup)
    }

    func testSwapBetweenAFloatingWindowAndATab() async throws {
        open(1)
        open(2)
        open(3)
        open(4)
        try await run("stack-with right", on: 1)
        try await run("layout floating", on: 4)
        try await run("swap --wrap-around right", on: 4)
        assertEveryWindowHasOnePlace()
        XCTAssertTrue(windows[4]?.parent is TilingContainer)
    }

    func testSwapLeavesNativeFullscreenWindowsAlone() async throws {
        let first = open(1)
        open(2)
        first.nativeIsMacosFullscreen = true
        try await normalizeLayoutReason()
        swapNodes(first, windows[2].orDie())
        refreshModel()
        try await normalizeLayoutReason()
        XCTAssertTrue(first.isInMacosFullscreenContainer)
        XCTAssertTrue(windows[2]?.parent is TilingContainer)
    }

    func testTabbingOntoAFloatingWindow() async throws {
        open(1)
        let floating = open(2)
        try await run("layout floating", on: 2)
        createOrAppendWindowTabStack(sourceWindow: windows[1].orDie(), onto: floating)
        refreshModel()
        assertEveryWindowHasOnePlace()
        XCTAssertTrue(floating.parent === windows[1]?.parent)
        XCTAssertEqual((floating.parent as? TilingContainer)?.layout, .tabGroup)
    }

    func testTabbingOntoANativeFullscreenWindow() async throws {
        let first = open(1)
        open(2)
        first.nativeIsMacosFullscreen = true
        try await normalizeLayoutReason()
        createOrAppendWindowTabStack(sourceWindow: windows[2].orDie(), onto: first)
        refreshModel()
        assertEveryWindowHasOnePlace()
    }

    func testPlacingAPaneNextToAFloatingWindow() async throws {
        open(1)
        let floating = open(2)
        try await run("layout floating", on: 2)
        let path = try writeAgentJson("""
            { "schemaVersion": 1, "edit": { "operations": [
                { "type": "placePane", "pane": { "windowId": 1 }, "relation": "rightOf", "target": { "windowId": 2 } }
            ] } }
            """)
        _ = try await parseCommand("agent apply --path \(path.path)").cmdOrDie.run(.defaultEnv, .emptyStdin)
        refreshModel()
        assertEveryWindowHasOnePlace()
        XCTAssertTrue(floating.isFloating)
    }

    func testAgentLayoutKeepsWindowsItDoesNotMention() async throws {
        open(1)
        open(2)
        open(3)
        let path = try writeAgentJson("""
            { "schemaVersion": 1, "edit": { "layout": { "workspaces": [
                { "name": "\(focus.workspace.name)", "layout": { "kind": "split", "direction": "horizontal", "children": [
                    { "kind": "window", "windowId": 1 }, { "kind": "window", "windowId": 2 }
                ] } }
            ] } } }
            """)
        let result = try await parseCommand("agent apply --path \(path.path)").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertEqual(result.exitCode, 0, result.stderr.joined(separator: "\n"))
        assertEveryWindowHasOnePlace()
    }

    func testAgentLayoutKeepsAFloatingTabGroup() async throws {
        open(1)
        open(2)
        open(3)
        open(4)
        try await run("stack-with right", on: 1)
        let group = (windows[1]?.parent as? TilingContainer).orDie()
        let path = try writeAgentJson("""
            { "schemaVersion": 1, "edit": { "layout": { "workspaces": [
                { "name": "\(focus.workspace.name)", "floating": [{ "tabGroupId": "\(agentTabGroupId(group))" }],
                  "layout": { "kind": "split", "direction": "horizontal", "children": [
                    { "kind": "window", "windowId": 3 }, { "kind": "window", "windowId": 4 }
                ] } }
            ] } } }
            """)
        let result = try await parseCommand("agent apply --path \(path.path)").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertEqual(result.exitCode, 0, result.stderr.joined(separator: "\n"))
        assertEveryWindowHasOnePlace()
        XCTAssertEqual(windows.values.filter(\.isFloating).map(\.windowId).sorted(), [1, 2])
    }

    func testCancelledRestoreKeepsEveryWindow() async throws {
        let first = open(1)
        open(2)
        first.nativeIsMacosFullscreen = true
        try await normalizeLayoutReason()
        let frozen = snapshotCurrentFrozenWorld()
        first.nativeIsMacosFullscreen = false
        try await normalizeLayoutReason()
        XCTAssertTrue(first.parent is TilingContainer)

        let queries = QueryCount()
        first.axFault = { query in
            if query == .fullscreen {
                queries.count += 1
                if queries.count == 2 { throw CancellationError() }
            }
            return .answer
        }
        do {
            _ = try await restoreFrozenWorldIfNeeded(frozen, newlyDetectedWindow: windows[2].orDie())
            XCTFail("the restore was not cancelled")
        } catch is CancellationError {}
        first.axFault = nil
        refreshModel()
        try await normalizeLayoutReason()
        assertEveryWindowHasOnePlace()
    }

    func testSavedProjectsKeepTheirOrder() {
        let names = (1 ... 12).map { "project-\($0)" }
        config.workspaceSidebar.projectLabels = Dictionary(uniqueKeysWithValues: names.map { ($0, "Label \($0)") })
        XCTAssertEqual(workspaceProjects().map(\.id.rawValue), ["default"] + names)
    }
}

@MainActor
private final class QueryCount {
    var count = 0
}
