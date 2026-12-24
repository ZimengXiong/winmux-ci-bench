@testable import AppBundle
import Common
import Foundation
import TOMLKit
import XCTest

@MainActor
final class ConfigEditStateTest: XCTestCase {
    private func labels(_ text: String, _ section: String = "workspace-labels") throws -> [String: String] {
        let section = try TOMLTable(string: text)["workspace-sidebar"]?.table?[section]?.table
        var result: [String: String] = [:]
        for key in section?.keys ?? [] {
            result[key] = section?[key]?.string
        }
        return result
    }

    private func rename(_ text: String, _ name: String = "1", to label: String? = "Code") -> String {
        updateWorkspaceSidebarLabelConfig(in: text, workspaceName: name, label: label)
    }

    func testRenameFindsAHeaderWithAComment() throws {
        let updated = rename("[workspace-sidebar.workspace-labels] # names\n\"1\" = \"Old\"\n")
        XCTAssertEqual(try labels(updated), ["1": "Code"])
    }

    func testRenameStopsAtTheNextHeaderWithAComment() throws {
        let updated = rename("[workspace-sidebar.workspace-labels]\n\"2\" = \"Web\"\n\n[mode.main.binding] # keys\nalt-h = 'focus left'\n")
        XCTAssertEqual(try labels(updated), ["1": "Code", "2": "Web"])
        XCTAssertEqual(parseConfig(updated).errors.descriptions, [])
    }

    func testRenameReplacesASingleQuotedKey() throws {
        XCTAssertEqual(try labels(rename("[workspace-sidebar.workspace-labels]\n'1' = 'Old'\n")), ["1": "Code"])
    }

    func testRenamingAWorkspaceWithAnEqualsSignTwice() throws {
        let once = rename("", "a=b", to: "First")
        XCTAssertEqual(try labels(rename(once, "a=b", to: "Second")), ["a=b": "Second"])
    }

    func testRenameEscapesLineBreaks() throws {
        XCTAssertEqual(try labels(rename("", to: "two\nlines\tand tab")), ["1": "two\nlines\tand tab"])
    }

    func testRenameWithWindowsLineEndings() throws {
        let updated = rename("[workspace-sidebar.workspace-labels]\r\n\"1\" = \"Old\"\r\n\r\n[gaps]\r\ninner.horizontal = 4\r\n")
        XCTAssertEqual(try labels(updated), ["1": "Code"])
        XCTAssertEqual(try TOMLTable(string: updated)["gaps"]?.table?["inner"]?.table?["horizontal"]?.int, 4)
    }

    func testSidebarSettingFindsAHeaderWithAComment() throws {
        let updated = updateWorkspaceSidebarMenuBarReserveConfig(in: "[workspace-sidebar] # bar\nmenu-bar-reserve-height = 1\n", height: 9)
        XCTAssertEqual(try TOMLTable(string: updated)["workspace-sidebar"]?.table?["menu-bar-reserve-height"]?.int, 9)
    }

    func testShortcutReplacesACommandList() throws {
        let updated = updateModeBindingConfig(
            in: "[mode.main.binding] # keys\nalt-h = ['focus left', 'balance-sizes']\n",
            managedCommands: ["focus left"],
            assignments: ["alt-h": "focus right"],
        )
        XCTAssertEqual(try TOMLTable(string: updated)["mode"]?.table?["main"]?.table?["binding"]?.table?["alt-h"]?.string, "focus right")
    }

    func testReadingAnInvalidUtf8ConfigFails() throws {
        let url = URL(filePath: NSTemporaryDirectory()).appending(path: "winmux-\(UUID().uuidString).toml")
        try Data([0x61, 0x20, 0x3D, 0x20, 0x22, 0xFF, 0xFE, 0x22]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .failure = readConfig(forceConfigUrl: url) else {
            return XCTFail("an unreadable config was replaced by the defaults without an error")
        }
    }
}
