@testable import AppBundle
import Foundation
import XCTest

@MainActor
final class ConfigWatcherTest: XCTestCase {
    func testConfigSurvivesAFileThatIsBrieflyMissing() async throws {
        setUpWorkspacesForTests()
        setScheduledRefreshOverrideForTests { _, _ in }
        TrayMenuModel.shared.isEnabled = true
        let home = URL(filePath: NSTemporaryDirectory()).appending(path: "winmux-\(UUID().uuidString)")
        let file = home.appending(path: "winmux/winmux.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        setenv("XDG_CONFIG_HOME", home.path, 1)
        defer {
            unsetenv("XDG_CONFIG_HOME")
            try? FileManager.default.removeItem(at: home)
            setUpWorkspacesForTests()
            syncConfigFileWatcher()
            setScheduledRefreshOverrideForTests(nil)
        }
        func text(_ padding: Int) -> String {
            "config-version = 2\nauto-reload-config = true\ntab-group-padding = \(padding)\n"
        }
        try text(41).write(to: file, atomically: true, encoding: .utf8)
        let isLoaded = try await reloadConfig()
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(config.tabGroupPadding, 41)

        try FileManager.default.removeItem(at: file)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(config.tabGroupPadding, 41, "the running config was replaced while the file was missing")

        try text(42).write(to: file, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(config.tabGroupPadding, 42, "the saved file was never picked up")
    }
}
