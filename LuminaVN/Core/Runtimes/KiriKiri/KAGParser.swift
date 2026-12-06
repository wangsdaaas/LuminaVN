import Foundation

enum KAGToken: Equatable {
    case label(name: String, caption: String)
    case tag(name: String, attrs: [String: String])
    case text(String)
    case iscript(String)
}

struct KAGScenario {
    let storage: String
    let tokens: [KAGToken]
    let labels: [String: Int] // lowercase label name without '*' -> token index
}

enum KAGParser {
    static func parse(storage: String, source: String) -> KAGScenario {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var tokens: [KAGToken] = []
        var labels: [String: Int] = [:]
        var inIScript = false
        var iscriptBuffer: [String] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if inIScript {
                if trimmed.lowercased() == "@endscript" || trimmed.lowercased() == "[endscript]" {
                    tokens.append(.iscript(iscriptBuffer.joined(separator: "\n")))
                    iscriptBuffer.removeAll()
                    inIScript = false
                } else {
                    iscriptBuffer.append(rawLine)
                }
                continue
            }

            if trimmed.isEmpty || trimmed.hasPrefix(";") {
                continue
            }

            if trimmed.hasPrefix("*") {
                let body = String(trimmed.dropFirst())
                let parts = body.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                let labelName = String(parts[0]).trimmingCharacters(in: .whitespaces)
                let caption = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                let idx = tokens.count
                tokens.append(.label(name: labelName, caption: caption))
                let lower = labelName.lowercased()
                if !lower.isEmpty && labels[lower] == nil {
                    labels[lower] = idx
                }
                continue
            }

            if trimmed.hasPrefix("@") {
                let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                let (name, attrs) = parseTagBody(body)
                if name == "iscript" {
                    inIScript = true
                    iscriptBuffer.removeAll()
                } else if !name.isEmpty {
                    tokens.append(.tag(name: name, attrs: attrs))
                }
                continue
            }

            // Inline text and [tag ...] elements
            var i = rawLine.startIndex
            var textBuf = ""

            while i < rawLine.endIndex {
                let ch = rawLine[i]
                if ch == "[" {
                    let nextIdx = rawLine.index(after: i)
                    if nextIdx < rawLine.endIndex && rawLine[nextIdx] == "[" {
                        // Escaped `[[` -> literal `[`
                        textBuf.append("[")
                        i = rawLine.index(after: nextIdx)
                        continue
                    }
                    if !textBuf.isEmpty {
                        tokens.append(.text(textBuf))
                        textBuf = ""
                    }
                    // Scan until matching `]` respecting quotes
                    var j = nextIdx
                    var inQuote: Character?
                    while j < rawLine.endIndex {
                        let c = rawLine[j]
                        if let q = inQuote {
                            if c == q { inQuote = nil }
                        } else if c == "\"" || c == "'" {
                            inQuote = c
                        } else if c == "]" {
                            break
                        }
                        j = rawLine.index(after: j)
                    }
                    let tagContent = String(rawLine[nextIdx..<j])
                    let (name, attrs) = parseTagBody(tagContent)
                    if name == "iscript" {
                        inIScript = true
                        iscriptBuffer.removeAll()
                    } else if !name.isEmpty {
                        tokens.append(.tag(name: name, attrs: attrs))
                    }
                    i = (j < rawLine.endIndex) ? rawLine.index(after: j) : rawLine.endIndex
                } else {
                    textBuf.append(ch)
                    i = rawLine.index(after: i)
                }
            }

            if !textBuf.isEmpty {
                let cleaned = textBuf.trimmingCharacters(in: .newlines)
                if !cleaned.isEmpty {
                    tokens.append(.text(cleaned))
                }
            }
        }

        return KAGScenario(storage: storage, tokens: tokens, labels: labels)
    }

    static func parseTagBody(_ raw: String) -> (name: String, attrs: [String: String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return ("", [:]) }

        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && !trimmed[idx].isWhitespace {
            idx = trimmed.index(after: idx)
        }
        let name = String(trimmed[..<idx]).lowercased()
        var attrs: [String: String] = [:]

        while idx < trimmed.endIndex {
            // Skip whitespace
            while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }
            guard idx < trimmed.endIndex else { break }

            // Check wildcard macro forward `*`
            if trimmed[idx] == "*" {
                attrs["*"] = "true"
                idx = trimmed.index(after: idx)
                continue
            }

            // Read attribute key
            let keyStart = idx
            while idx < trimmed.endIndex && trimmed[idx] != "=" && !trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }
            let key = String(trimmed[keyStart..<idx]).lowercased()
            guard !key.isEmpty else { break }

            // Skip spaces before '='
            while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }

            if idx < trimmed.endIndex && trimmed[idx] == "=" {
                idx = trimmed.index(after: idx)
                while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                    idx = trimmed.index(after: idx)
                }
                guard idx < trimmed.endIndex else {
                    attrs[key] = ""
                    break
                }

                let val: String
                let quote = trimmed[idx]
                if quote == "\"" || quote == "'" {
                    idx = trimmed.index(after: idx)
                    let valStart = idx
                    while idx < trimmed.endIndex && trimmed[idx] != quote {
                        idx = trimmed.index(after: idx)
                    }
                    val = String(trimmed[valStart..<idx])
                    if idx < trimmed.endIndex { idx = trimmed.index(after: idx) }
                } else {
                    let valStart = idx
                    while idx < trimmed.endIndex && !trimmed[idx].isWhitespace {
                        idx = trimmed.index(after: idx)
                    }
                    val = String(trimmed[valStart..<idx])
                }
                attrs[key] = val
            } else {
                // Boolean shorthand attribute like [image visible]
                attrs[key] = "true"
            }
        }

        return (name, attrs)
    }
}
