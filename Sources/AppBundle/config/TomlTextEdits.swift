import Foundation
import TOMLKit

struct ConfigEditError: LocalizedError {
    let url: URL
    var errorDescription: String? {
        "WinMux couldn't change \(url.lastPathComponent) without breaking it, so nothing was saved. Edit the file by hand instead."
    }
}

func writeEditableConfigText(_ text: String, to url: URL) throws {
    let current = try FileManager.default.fileExists(atPath: url.path) ? String(contentsOf: url, encoding: .utf8) : ""
    guard !isValidToml(current) || isValidToml(text) else { throw ConfigEditError(url: url) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

private func isValidToml(_ text: String) -> Bool {
    (try? TOMLTable(string: text)) != nil
}

func tomlSectionHeader(in line: String) -> String? {
    let header = stripTomlInlineComment(line).trimmingCharacters(in: .whitespacesAndNewlines)
    return header.hasPrefix("[") && header.hasSuffix("]") ? header : nil
}

func isTomlSectionHeader(_ line: String) -> Bool {
    tomlSectionHeader(in: line) != nil
}

func tomlAssignmentKey(in line: String) -> String? {
    splitTomlAssignment(line).flatMap { parseTomlKey($0.key) }
}

func splitTomlAssignment(_ line: String) -> (key: String, value: String)? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.hasPrefix("#") else { return nil }
    var quote: Character? = nil
    var isEscaped = false
    for index in trimmed.indices {
        let char = trimmed[index]
        if isEscaped {
            isEscaped = false
        } else if quote == "\"", char == "\\" {
            isEscaped = true
        } else if quote != nil {
            if char == quote { quote = nil }
        } else if char == "\"" || char == "'" {
            quote = char
        } else if char == "=" {
            return (
                key: trimmed[..<index].trimmingCharacters(in: .whitespaces),
                value: trimmed[trimmed.index(after: index)...].trimmingCharacters(in: .whitespaces),
            )
        }
    }
    return nil
}
