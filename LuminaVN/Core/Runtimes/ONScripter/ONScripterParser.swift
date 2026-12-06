import Foundation

struct ONScripterScript {
    let lines: [String]
    let labels: [String: Int] // lowercase label name (without '*') -> line index
}

enum ONScripterParser {
    /// Load ONScripter script from nscript.dat (XOR 0x84), nscr_sec.dat, or 0.txt..99.txt / 00.txt..99.txt.
    static func loadScript(from vfs: VirtualFileSystem, encoding: VNTextEncodingOption) throws -> ONScripterScript {
        var combinedText = ""

        if let dat = vfs.readFile("nscript.dat") {
            let decrypted = Data(dat.map { $0 ^ 0x84 })
            combinedText = EncodingHelper.decodeText(decrypted, preferred: encoding)
        } else if let plain = vfs.readFile("nscript.___") {
            combinedText = EncodingHelper.decodeText(plain, preferred: encoding)
        } else if let utf = vfs.readFile("00.utf") {
            combinedText = EncodingHelper.decodeText(utf, preferred: .utf8)
        } else {
            // Try sequential numbered script files 0.txt..99.txt or 00.txt..99.txt
            var chunks: [String] = []
            for idx in 0...99 {
                let candidates = [String(format: "%02d.txt", idx), "\(idx).txt"]
                for name in candidates {
                    if let data = vfs.readFile(name) {
                        chunks.append(EncodingHelper.decodeText(data, preferred: encoding))
                        break
                    }
                }
            }
            if !chunks.isEmpty {
                combinedText = chunks.joined(separator: "\n")
            }
        }

        if combinedText.isEmpty {
            throw VNRuntimeError.scriptNotFound("未找到 nscript.dat / 0.txt / 00.txt")
        }

        let normalized = combinedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var labels: [String: Int] = [:]
        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("*") {
                let afterStar = trimmed.dropFirst()
                let labelName = afterStar
                    .prefix(while: { !$0.isWhitespace && $0 != ";" && $0 != ":" })
                    .lowercased()
                if !labelName.isEmpty && labels[labelName] == nil {
                    labels[labelName] = index
                }
            }
        }

        return ONScripterScript(lines: lines, labels: labels)
    }

    /// Split a single ONScripter line by top-level `:` separators (ignoring colons inside quotes or comments).
    static func splitStatements(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if !inQuotes && ch == ";" {
                // Comment to end of line
                break
            } else if !inQuotes && ch == ":" {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    result.append(trimmed)
                }
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        let trailing = current.trimmingCharacters(in: .whitespaces)
        if !trailing.isEmpty {
            result.append(trailing)
        }
        return result
    }

    /// Split comma-separated arguments respecting quotes and parentheses.
    static func splitArgs(_ argString: String) -> [String] {
        var args: [String] = []
        var current = ""
        var inQuotes = false
        var parenDepth = 0

        for ch in argString {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if !inQuotes && ch == "(" {
                parenDepth += 1
                current.append(ch)
            } else if !inQuotes && ch == ")" {
                parenDepth = max(0, parenDepth - 1)
                current.append(ch)
            } else if !inQuotes && parenDepth == 0 && ch == "," {
                args.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            args.append(tail)
        }
        return args
    }

    /// Parse ONScripter image tag prefix like `:a;image/bg.png` or `:l/2,100,0;sprite.bmp`.
    static func parseImageTag(_ raw: String) -> (path: String, alphaMode: VNAlphaMode) {
        var str = raw.trimmingCharacters(in: .whitespaces)
        if str.hasPrefix("\"") && str.hasSuffix("\"") && str.count >= 2 {
            str = String(str.dropFirst().dropLast())
        }
        guard str.hasPrefix(":"), let semiIdx = str.firstIndex(of: ";") else {
            return (str, .none)
        }
        let tagBody = str[str.index(after: str.startIndex)..<semiIdx].lowercased()
        let path = String(str[str.index(after: semiIdx)...]).trimmingCharacters(in: .whitespaces)
        let firstChar = tagBody.first
        let mode: VNAlphaMode
        switch firstChar {
        case "a": mode = .splitMask
        case "l": mode = .topLeftKey
        case "r": mode = .topRightKey
        case "c": mode = .copy
        default: mode = .none
        }
        return (path, mode)
    }
}
