import Foundation

private let workspaceSidebarSectionHeader = "[workspace-sidebar]"
private let workspaceSidebarMenuBarReserveKey = "menu-bar-reserve-height"
private let workspaceSidebarProjectDeletionActionKey = "project-deletion-action"

func updateWorkspaceSidebarMenuBarReserveConfig(
    in configText: String,
    height: Int,
) -> String {
    updateWorkspaceSidebarScalarConfig(
        in: configText,
        key: workspaceSidebarMenuBarReserveKey,
        renderedValue: "\(height)",
    )
}

func updateWorkspaceSidebarProjectDeletionActionConfig(
    in configText: String,
    action: WorkspaceProjectDeletionAction,
) -> String {
    updateWorkspaceSidebarScalarConfig(
        in: configText,
        key: workspaceSidebarProjectDeletionActionKey,
        renderedValue: "'\(action.rawValue)'",
    )
}

private func updateWorkspaceSidebarScalarConfig(
    in configText: String,
    key: String,
    renderedValue: String,
) -> String {
    let lines = configText.components(separatedBy: "\n")
    guard let sectionIndex = lines.firstIndex(where: { tomlSectionHeader(in: $0) == workspaceSidebarSectionHeader }) else {
        var result = configText
        if !result.isEmpty, !result.hasSuffix("\n") {
            result += "\n"
        }
        if !result.isEmpty {
            result += "\n"
        }
        result += "\(workspaceSidebarSectionHeader)\n"
        result += "    \(key) = \(renderedValue)"
        return result
    }

    let sectionEnd = lines[(sectionIndex + 1)...]
        .firstIndex(where: isTomlSectionHeader) ?? lines.endIndex

    var resultLines = lines
    for lineIndex in (sectionIndex + 1)..<sectionEnd {
        guard tomlAssignmentKey(in: resultLines[lineIndex]) == key else { continue }
        let indentation = String(resultLines[lineIndex].prefix(while: { $0.isWhitespace }))
        let trailingComment = trailingTomlComment(in: resultLines[lineIndex]).map { " " + $0 } ?? ""
        resultLines[lineIndex] = "\(indentation)\(key) = \(renderedValue)\(trailingComment)"
        return resultLines.joined(separator: "\n")
    }

    resultLines.insert("    \(key) = \(renderedValue)", at: sectionIndex + 1)
    return resultLines.joined(separator: "\n")
}

@MainActor
func persistWorkspaceSidebarMenuBarReserveHeight(_ height: Int) throws -> URL {
    let targetUrl = preferredWorkspaceSidebarConfigUrl()
    let currentText = (try? String(contentsOf: targetUrl, encoding: .utf8)) ?? starterConfigText()
    let updatedText = updateWorkspaceSidebarMenuBarReserveConfig(in: currentText, height: height)
    try writeEditableConfigText(updatedText, to: targetUrl)
    return targetUrl
}

@MainActor
func persistWorkspaceSidebarProjectDeletionAction(_ action: WorkspaceProjectDeletionAction) throws -> URL {
    let targetUrl = preferredWorkspaceSidebarConfigUrl()
    let currentText = (try? String(contentsOf: targetUrl, encoding: .utf8)) ?? starterConfigText()
    let updatedText = updateWorkspaceSidebarProjectDeletionActionConfig(in: currentText, action: action)
    try writeEditableConfigText(updatedText, to: targetUrl)
    return targetUrl
}

func updateWorkspaceSidebarLabelConfig(
    in configText: String,
    workspaceName: String,
    label: String?,
) -> String {
    updateWorkspaceSidebarKeyValueSectionConfig(
        in: configText,
        sectionHeader: "[workspace-sidebar.workspace-labels]",
        key: workspaceName,
        value: label,
    )
}

func updateWorkspaceSidebarProjectLabelConfig(
    in configText: String,
    projectId: String,
    label: String?,
) -> String {
    updateWorkspaceSidebarKeyValueSectionConfig(
        in: configText,
        sectionHeader: "[workspace-sidebar.project-labels]",
        key: projectId,
        value: label,
    )
}

func updateWorkspaceSidebarProjectColorConfig(
    in configText: String,
    projectId: String,
    colorHex: String?,
) -> String {
    updateWorkspaceSidebarKeyValueSectionConfig(
        in: configText,
        sectionHeader: "[workspace-sidebar.project-colors]",
        key: projectId,
        value: colorHex,
    )
}

private func updateWorkspaceSidebarKeyValueSectionConfig(
    in configText: String,
    sectionHeader: String,
    key: String,
    value: String?,
) -> String {
    let lines = configText.components(separatedBy: "\n")
    guard let sectionIndex = lines.firstIndex(where: { tomlSectionHeader(in: $0) == sectionHeader }) else {
        guard let value else { return configText }
        var result = configText
        if !result.isEmpty, !result.hasSuffix("\n") {
            result += "\n"
        }
        if !result.isEmpty {
            result += "\n"
        }
        result += "\(sectionHeader)\n"
        result += tomlWorkspaceSidebarKeyValueLine(key: key, value: value)
        return result
    }

    let sectionEnd = lines[(sectionIndex + 1)...]
        .firstIndex(where: isTomlSectionHeader) ?? lines.endIndex

    var resultLines = Array(lines[..<sectionIndex])
    resultLines.append(lines[sectionIndex])

    var wroteValue = false
    var bodyLines: [String] = []
    for line in lines[(sectionIndex + 1)..<sectionEnd] {
        if tomlAssignmentKey(in: line) == key {
            if let value, !wroteValue {
                bodyLines.append(tomlWorkspaceSidebarKeyValueLine(key: key, value: value))
                wroteValue = true
            }
            continue
        }
        bodyLines.append(line)
    }
    if let value, !wroteValue {
        bodyLines.append(tomlWorkspaceSidebarKeyValueLine(key: key, value: value))
    }

    let hasAnyEntries = bodyLines.contains(where: { tomlAssignmentKey(in: $0) != nil })
    if hasAnyEntries {
        resultLines.append(contentsOf: bodyLines)
    } else {
        resultLines.removeLast()
        if !resultLines.isEmpty, resultLines.last?.isEmpty == false {
            resultLines.append("")
        }
    }
    resultLines.append(contentsOf: lines[sectionEnd...])
    return resultLines.joined(separator: "\n")
}

@MainActor
func persistWorkspaceSidebarLabel(workspaceName: String, label: String?) throws {
    let targetUrl = preferredWorkspaceSidebarConfigUrl()
    let currentText = (try? String(contentsOf: targetUrl, encoding: .utf8)) ?? ""
    let updatedText = updateWorkspaceSidebarLabelConfig(
        in: currentText,
        workspaceName: workspaceName,
        label: label,
    )
    try writeEditableConfigText(updatedText, to: targetUrl)
}

@MainActor
func persistWorkspaceSidebarProjectLabel(projectId: String, label: String?) throws {
    let targetUrl = preferredWorkspaceSidebarConfigUrl()
    let currentText = (try? String(contentsOf: targetUrl, encoding: .utf8)) ?? ""
    let updatedText = updateWorkspaceSidebarProjectLabelConfig(
        in: currentText,
        projectId: projectId,
        label: label,
    )
    try writeEditableConfigText(updatedText, to: targetUrl)
}

@MainActor
func persistWorkspaceSidebarProjectColor(projectId: String, colorHex: String?) throws {
    let targetUrl = preferredWorkspaceSidebarConfigUrl()
    let currentText = (try? String(contentsOf: targetUrl, encoding: .utf8)) ?? ""
    let updatedText = updateWorkspaceSidebarProjectColorConfig(
        in: currentText,
        projectId: projectId,
        colorHex: colorHex,
    )
    try writeEditableConfigText(updatedText, to: targetUrl)
}

@MainActor
private func preferredWorkspaceSidebarConfigUrl() -> URL {
    preferredEditableConfigUrl()
}

private func trailingTomlComment(in line: String) -> String? {
    guard let hashIndex = line.firstIndex(of: "#") else { return nil }
    return String(line[hashIndex...]).trimmingCharacters(in: .whitespaces)
}

private func tomlWorkspaceSidebarKeyValueLine(key: String, value: String) -> String {
    "\"\(tomlDoubleQuoteEscape(key))\" = \"\(tomlDoubleQuoteEscape(value))\""
}
