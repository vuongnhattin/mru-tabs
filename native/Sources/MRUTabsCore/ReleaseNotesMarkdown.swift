import Foundation

public enum ReleaseNotesBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case bullet(indent: Int, text: String)
    case numbered(marker: String, indent: Int, text: String)
    case codeBlock(String)
    case divider
    case paragraph(String)
}

public enum ReleaseNotesMarkdown {
    public static func parse(_ markdown: String) -> [ReleaseNotesBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var blocks: [ReleaseNotesBlock] = []
        var paragraphLines: [String] = []
        var activeFence: Character?
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
            paragraphLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = activeFence {
                if isFenceLine(trimmed, matching: fence) {
                    blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    activeFence = nil
                } else {
                    codeLines.append(line)
                }
                continue
            }

            if let fenceChar = openingFenceChar(trimmed) {
                flushParagraph()
                activeFence = fenceChar
                codeLines.removeAll()
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                continue
            }

            if let bullet = parseBullet(line) {
                flushParagraph()
                blocks.append(.bullet(indent: bullet.indent, text: bullet.text))
                continue
            }

            if let numbered = parseNumbered(line) {
                flushParagraph()
                blocks.append(.numbered(marker: numbered.marker, indent: numbered.indent, text: numbered.text))
                continue
            }

            paragraphLines.append(trimmed)
        }

        if activeFence != nil {
            blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }

    private static func openingFenceChar(_ trimmed: String) -> Character? {
        if trimmed.hasPrefix("```") { return "`" }
        if trimmed.hasPrefix("~~~") { return "~" }
        return nil
    }

    private static func isFenceLine(_ trimmed: String, matching fence: Character) -> Bool {
        guard trimmed.count >= 3 else { return false }
        return trimmed.allSatisfy { $0 == fence }
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", level < 6 {
            level += 1
            idx = trimmed.index(after: idx)
        }
        guard level > 0, idx < trimmed.endIndex, trimmed[idx] == " " else {
            return nil
        }
        var content = trimmed[trimmed.index(after: idx)...].trimmingCharacters(in: .whitespaces)
        while content.hasSuffix("#") {
            let withoutTrailing = content.dropLast()
            if withoutTrailing.isEmpty || withoutTrailing.hasSuffix(" ") {
                content = withoutTrailing.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !content.isEmpty else { return nil }
        return (level, content)
    }

    private static func leadingIndentSpaces(_ line: String) -> (spaces: Int, rest: Substring) {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
            idx = line.index(after: idx)
        }
        return (spaces, line[idx...])
    }

    private static func parseBullet(_ line: String) -> (indent: Int, text: String)? {
        let (spaces, rest) = leadingIndentSpaces(line)
        guard rest.count >= 2, let marker = rest.first,
              marker == "-" || marker == "*" || marker == "+" else {
            return nil
        }
        let afterMarker = rest.index(after: rest.startIndex)
        guard rest[afterMarker] == " " || rest[afterMarker] == "\t" else {
            return nil
        }
        let content = rest[rest.index(after: afterMarker)...].trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (spaces / 2, content)
    }

    private static func parseNumbered(_ line: String) -> (marker: String, indent: Int, text: String)? {
        let (spaces, rest) = leadingIndentSpaces(line)
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx].isNumber {
            idx = rest.index(after: idx)
        }
        guard idx > rest.startIndex, idx < rest.endIndex else { return nil }
        let punct = rest[idx]
        guard punct == "." || punct == ")" else { return nil }
        let afterPunct = rest.index(after: idx)
        guard afterPunct < rest.endIndex, rest[afterPunct] == " " || rest[afterPunct] == "\t" else {
            return nil
        }
        let marker = String(rest[rest.startIndex...idx])
        let content = rest[rest.index(after: afterPunct)...].trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (marker, spaces / 2, content)
    }
}
