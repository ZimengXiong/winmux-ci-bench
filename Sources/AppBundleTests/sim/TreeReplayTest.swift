@testable import AppBundle
import AppKit
import Common
import XCTest

private struct Snapshot: Decodable {
    let root: String
    let places: [String: String]
}

private struct Step: Decodable {
    let action: [String]
    let root: String
    let places: [String: String]
}

private struct Trace: Decodable {
    let windows: Int
    let normalize: Bool
    let start: Snapshot
    let steps: [Step]
}

@MainActor
final class TreeReplayTest: XCTestCase {
    private var windows: [String: TestWindow] = [:]

    override func tearDown() async throws {
        windowRegistryForTests = nil
        setUpWorkspacesForTests()
    }

    func testModelAndAppAgree() async throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "tree_traces_\(ProcessInfo.processInfo.environment["SHARD"] ?? "0").json")
        let traces = try JSONDecoder().decode([Trace].self, from: Data(contentsOf: file))
        var steps = 0
        var mismatches = 0
        for (number, trace) in traces.enumerated() {
            setUpWorkspacesForTests()
            config.enableNormalizationFlattenContainers = trace.normalize
            config.enableNormalizationOppositeOrientationForNestedContainers = trace.normalize
            config.autoAddNewWindowsToTabGroup = false
            for child in macosMinimizedWindowsContainer.children { child.unbindFromParent() }
            windows = [:]
            windowRegistryForTests = [:]
            for id in 1 ... trace.windows {
                let binding = bindingDataForNewRegularWindow(focus.workspace, window: nil)
                let window = TestWindow.new(id: UInt32(id), parent: binding.parent)
                window.bind(to: binding.parent, adaptiveWeight: binding.adaptiveWeight, index: binding.index)
                windows[String(id)] = window
                windowRegistryForTests?[UInt32(id)] = window
                refreshModel()
            }
            XCTAssertEqual(describe(focus.workspace.rootTilingContainer), trace.start.root)
            for step in trace.steps {
                try await apply(step.action)
                refreshModel()
                try await normalizeLayoutReason()
                refreshModel()
                steps += 1
                let root = describe(focus.workspace.rootTilingContainer)
                let places = windows.mapValues(place)
                guard root == step.root, places == step.places else {
                    mismatches += 1
                    let history = trace.steps.map(\.action).map { $0.joined(separator: " ") }
                    XCTFail("trace \(number) \(step.action): app \(root) \(places) model \(step.root) \(step.places) history \(history)")
                    break
                }
            }
            if mismatches > 5 { return }
        }
        print("REPLAY \(traces.count) traces, \(steps) steps, \(mismatches) mismatches")
    }

    private func place(_ window: TestWindow) -> String {
        switch window.parent?.cases {
            case .tilingContainer: "tiled"
            case .workspace: "floating"
            case .macosFullscreenWindowsContainer: "fullscreen"
            case .macosMinimizedWindowsContainer: "minimized"
            default: "lost"
        }
    }

    private func describe(_ node: TreeNode) -> String {
        guard let container = node as? TilingContainer else { return (node as? Window)?.windowId.description ?? "?" }
        let layout = container.layout == .tiles ? "tiles" : "tab_group"
        return "\(container.orientation == .h ? "h" : "v")_\(layout)[\(container.children.map(describe).joined(separator: " "))]"
    }

    private func command(_ text: String) async throws {
        _ = try await parseCommand(text).cmdOrDie.run(.defaultEnv, .emptyStdin)
    }

    private func apply(_ action: [String]) async throws {
        let id = action[1]
        let window = windows[id].orDie()
        let other = action.count > 2 ? windows[action[2]] : nil
        let positions: [String: WindowStackSplitPosition] = ["left": .left, "right": .right, "up": .above, "down": .below]
        let relations: [String: AgentPaneRelationKind] = ["left": .leftOf, "right": .rightOf, "up": .above, "down": .below]
        if action[0].hasPrefix("drop_") {
            window.markAsMostRecentChild()
            _ = window.focusWindow()
        }
        switch action[0] {
            case "join": try await command("join-with --window-id \(id) \(action[2])")
            case "swap": try await command("swap --window-id \(id) \(action[2])")
            case "swap_wrap": try await command("swap --window-id \(id) --wrap-around \(action[2])")
            case "move": try await command("move --window-id \(id) \(action[2])")
            case "stack": try await command("stack-with --window-id \(id) \(action[2])")
            case "layout": try await command("layout --window-id \(id) \(action[2])")
            case "orientation": try await command("layout --window-id \(id) \(action[2] == "h" ? "horizontal" : "vertical")")
            case "float":
                if window.isFloating {
                    try await window.relayoutWindow(on: focus.workspace, forceTile: true)
                } else {
                    try await command("layout --window-id \(id) floating")
                }
            case "native":
                let isNormal = !window.nativeIsMacosFullscreen && !window.nativeIsMacosMinimized
                window.nativeIsMacosFullscreen = isNormal && action[2] == "fullscreen"
                window.nativeIsMacosMinimized = isNormal && action[2] == "minimized"
            case "drop_tab", "agent_stack":
                createOrAppendWindowTabStack(sourceWindow: window, onto: other.orDie())
            case "drop_swap":
                _ = applyWindowSwapDragIntent(sourceWindow: window, sourceSubject: action[3] == "True" ? .group : .window, targetWindow: other.orDie())
            case "drop_split":
                _ = applyWindowStackSplitDragIntent(sourceWindow: window, sourceSubject: .window, targetWindow: other.orDie(), position: positions[action[3]].orDie())
            case "agent_swap":
                swapNodes(action[3] == "True" ? window.moveNode : window, other.orDie())
            case "agent_place":
                placeAgentPane(window, relation: relations[action[3]].orDie(), target: other.orDie())
            default:
                XCTFail("unknown action \(action)")
        }
    }
}
