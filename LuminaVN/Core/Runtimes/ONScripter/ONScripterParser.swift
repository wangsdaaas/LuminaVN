import Foundation

struct ONScripterScript {
    let lines: [String]
    let labels: [String: Int]      // lowercase label name (without '*') -> line index
    let jumpAnchors: [Int]         // sorted line indices of `~` jumpb/jumpf markers
    let virtualWidth: CGFloat
    let virtualHeight: CGFloat
    let sourceName: String
}

struct ONSImageTagSpec {
    enum Kind {
        case file(path: String, alphaMode: VNAlphaMode, cellCount: Int)
        case colorRect(width: Int, height: Int, hex: String)
        case textSprite(text: String, fontSize: CGFloat, colorHex: String)
    }
    let kind: Kind
}

enum ONScripterParser {
    /// Load ONScripter script from nscript.dat (XOR 0x84), nscr_sec.dat, 00.utf, or 0.txt..99.txt / 00.txt..99.txt.
    static func loadScript(from vfs: VirtualFileSystem, encoding: VNTextEncodingOption) throws -> ONScripterScript {
        var combinedText = ""
        var sourceName = ""

        if let dat = vfs.readFile("nscript.dat") {
            let decrypted = Data(dat.map { $0 ^ 0x84 })
            combinedText = EncodingHelper.decodeText(decrypted, preferred: encoding)
            sourceName = "nscript.dat"
        } else if let plain = vfs.readFile("nscript.___") {
            combinedText = EncodingHelper.decodeText(plain, preferred: encoding)
            sourceName = "nscript.___"
        } else if let utf = vfs.readFile("00.utf") {
            combinedText = EncodingHelper.decodeText(utf, preferred: .utf8)
            sourceName = "00.utf"
        } else {
            var chunks: [String] = []
            for idx in 0...99 {
                let candidates = [String(format: "%02d.txt", idx), "\(idx).txt"]
                for name in candidates {
                    if let data = vfs.readFile(name) {
                        chunks.append(EncodingHelper.decodeText(data, preferred: encoding))
                        if sourceName.isEmpty { sourceName = name }
                        break
                    }
                }
            }
            if !chunks.isEmpty {
                combinedText = chunks.joined(separator: "\n")
            }
        }

        if combinedText.isEmpty {
            throw VNRuntimeError.scriptNotFound("未找到 nscript.dat / 0.txt / 00.txt / 00.utf")
        }

        let normalized = combinedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        // Detect screen resolution from leading `;mode800` / `;mode1024` / `;mode1280` / `;mode400` / `;mode320`
        var width: CGFloat = 800
        var height: CGFloat = 600
        for line in lines.prefix(12) {
            let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
            if lower.contains("mode1280") { width = 1280; height = 720; break }
            if lower.contains("mode1024") { width = 1024; height = 768; break }
            if lower.contains("mode800") { width = 800; height = 600; break }
            if lower.contains("mode400") { width = 400; height = 300; break }
            if lower.contains("mode320") { width = 320; height = 240; break }
        }

        var labels: [String: Int] = [:]
        var jumpAnchors: [Int] = []

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "~" {
                jumpAnchors.append(index)
            } else if trimmed.hasPrefix("*") {
                let afterStar = trimmed.dropFirst()
                let labelName = afterStar
                    .prefix(while: { !$0.isWhitespace && $0 != ";" && $0 != ":" })
                    .lowercased()
                if !labelName.isEmpty && labels[labelName] == nil {
                    labels[labelName] = index
                }
            }
        }

        return ONScripterScript(
            lines: lines,
            labels: labels,
            jumpAnchors: jumpAnchors,
            virtualWidth: width,
            virtualHeight: height,
            sourceName: sourceName
        )
    }

    /// Split a command line by top-level `:` separators.
    /// IMPORTANT:
    /// 1) Once an `if` / `notif` statement begins, ALL remaining `:`-separated commands on the line
    ///    belong to that conditional's body and are NOT split out prematurely!
    /// 2) `;` strips trailing comments ONLY when outside quotes and NOT part of an image tag (`:a;`, `:c;`, `:l;`, `:r;`, `:s;`).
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
                i += 1
                continue
            }

            if !inQuotes && ch == ";" {
                // Comment to end of line
                break
            }

            if !inQuotes && ch == ":" {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    // Check if `current` is an `if` or `notif` statement; if so, keep the ENTIRE rest of the line intact!
                    let lower = trimmed.lowercased()
                    if lower.hasPrefix("if ") || lower.hasPrefix("if\t")
                        || lower.hasPrefix("notif ") || lower.hasPrefix("notif\t") {
                        // Append rest of line up to unquoted comment `;`
                        var rem = ""
                        var q = false
                        var k = i
                        while k < chars.count {
                            let c = chars[k]
                            if c == "\"" { q.toggle(); rem.append(c) }
                            else if !q && c == ";" { break }
                            else { rem.append(c) }
                            k += 1
                        }
                        result.append((trimmed + " " + rem).trimmingCharacters(in: .whitespaces))
                        return result
                    }
                    result.append(trimmed)
                }
                current = ""
                i += 1
                continue
            }

            current.append(ch)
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

    /// Parse ONScripter image specification:
    /// - `:a;path`, `:a/3,100,0;path`, `:c;path`, `:l;path`, `:r;path`
    /// - `:s/24,24,0;#FFFFFFText` or `:s;Text`
    /// - `>800,600,#000000` or `:a;>800,600,#000000`
    static func parseImageSpec(_ raw: String) -> ONSImageTagSpec {
        var str = raw.trimmingCharacters(in: .whitespaces)
        if str.hasPrefix("\"") && str.hasSuffix("\"") && str.count >= 2 {
            str = String(str.dropFirst().dropLast())
        }

        var alphaMode: VNAlphaMode = .none
        var cellCount = 1
        var body = str

        if str.hasPrefix(":"), let semiIdx = str.firstIndex(of: ";") {
            let tagHeader = String(str[str.index(after: str.startIndex)..<semiIdx])
            body = String(str[str.index(after: semiIdx)...]).trimmingCharacters(in: .whitespaces)
            let lowerHeader = tagHeader.lowercased()

            if lowerHeader.hasPrefix("s") {
                // String-as-sprite: `:s/w,h,pitch;#RRGGBBtext` or `:s;text`
                var fontSize: CGFloat = 24
                if let slash = lowerHeader.firstIndex(of: "/") {
                    let nums = lowerHeader[lowerHeader.index(after: slash)...]
                        .split(separator: ",")
                        .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    if let firstNum = nums.first, firstNum >= 8 {
                        fontSize = CGFloat(firstNum)
                    }
                }
                var colorHex = "#FFFFFF"
                var text = body
                if text.hasPrefix("#") && text.count >= 7 {
                    colorHex = String(text.prefix(7))
                    text = String(text.dropFirst(7))
                }
                return ONSImageTagSpec(kind: .textSprite(text: text, fontSize: fontSize, colorHex: colorHex))
            }

            switch lowerHeader.first {
            case "a": alphaMode = .splitMask
            case "l": alphaMode = .topLeftKey
            case "r": alphaMode = .topRightKey
            case "c": alphaMode = .copy
            default: alphaMode = .none
            }

            if let slash = lowerHeader.firstIndex(of: "/") {
                let animParams = lowerHeader[lowerHeader.index(after: slash)...].split(separator: ",")
                if let firstParam = animParams.first, let count = Int(firstParam.trimmingCharacters(in: .whitespaces)), count > 1 {
                    cellCount = count
                }
            }
        }

        // Synthetic solid color rectangle: `>width,height,#RRGGBB`
        if body.hasPrefix(">") {
            let parts = body.dropFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 3, let w = Int(parts[0]), let h = Int(parts[1]) {
                return ONSImageTagSpec(kind: .colorRect(width: w, height: h, hex: parts[2]))
            }
        }

        return ONSImageTagSpec(kind: .file(path: body, alphaMode: alphaMode, cellCount: cellCount))
    }
}
