import Foundation

enum EncodingHelper {
    static let gbkEncoding: String.Encoding = {
        let cfEnc = CFStringEncodings.GB_18030_2000
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue)))
    }()

    static let shiftJISEncoding: String.Encoding = {
        let cfEnc = CFStringEncodings.shiftJIS
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue)))
    }()

    static func decodeText(_ data: Data, preferred: VNTextEncodingOption = .auto) -> String {
        if data.isEmpty { return "" }

        // Check BOMs first
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            return String(data: data.dropFirst(3), encoding: .utf8) ?? ""
        }
        if data.count >= 2, data[0] == 0xFF, data[1] == 0xFE {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        }
        if data.count >= 2, data[0] == 0xFE, data[1] == 0xFF {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        }

        switch preferred {
        case .utf8:
            if let s = String(data: data, encoding: .utf8) { return s }
        case .gbk:
            if let s = String(data: data, encoding: gbkEncoding) { return s }
        case .shiftJIS:
            if let s = String(data: data, encoding: shiftJISEncoding) { return s }
        case .utf16LE:
            if let s = String(data: data, encoding: .utf16LittleEndian) { return s }
        case .auto:
            break
        }

        // Strict UTF-8 check first (UTF-8 has very low false-positive rate on non-ASCII streams)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }

        // Heuristic: distinguish Shift-JIS vs GB18030 by scoring kana/valid CJK characters
        let sjis = String(data: data, encoding: shiftJISEncoding)
        let gbk = String(data: data, encoding: gbkEncoding)

        if let s = sjis, let g = gbk {
            let sScore = japaneseScore(s)
            let gScore = chineseScore(g)
            return sScore > gScore ? s : g
        }
        return gbk ?? sjis ?? String(decoding: data, as: UTF8.self)
    }

    /// Decode ZIP / archive entry filenames (handles legacy Japanese Shift-JIS and Chinese GBK ZIPs).
    static func decodeFilename(_ rawBytes: Data, isUTF8Flag: Bool) -> String {
        if isUTF8Flag, let utf8 = String(data: rawBytes, encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: rawBytes, encoding: .utf8) {
            return utf8
        }
        let gbk = String(data: rawBytes, encoding: gbkEncoding)
        let sjis = String(data: rawBytes, encoding: shiftJISEncoding)
        if let g = gbk, let s = sjis {
            return japaneseScore(s) > chineseScore(g) ? s : g
        }
        return gbk ?? sjis ?? String(decoding: rawBytes, as: UTF8.self)
    }

    /// Return all plausible decoded filename variants (UTF-8, GB18030/GBK, Shift-JIS) for archive lookup indexing.
    static func allDecodedFilenameVariants(_ rawBytes: Data) -> [String] {
        var variants: [String] = []
        if let u = String(data: rawBytes, encoding: .utf8), !u.isEmpty {
            variants.append(u)
        }
        if let g = String(data: rawBytes, encoding: gbkEncoding), !g.isEmpty, !variants.contains(g) {
            variants.append(g)
        }
        if let s = String(data: rawBytes, encoding: shiftJISEncoding), !s.isEmpty, !variants.contains(s) {
            variants.append(s)
        }
        if variants.isEmpty {
            variants.append(String(decoding: rawBytes, as: UTF8.self))
        }
        return variants
    }

    private static func japaneseScore(_ text: String) -> Int {
        var score = 0
        for scalar in text.unicodeScalars.prefix(2000) {
            let v = scalar.value
            // Hiragana & Katakana are strong Japanese signals
            if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                score += 6
            } else if (0x4E00...0x9FFF).contains(v) {
                score += 1
            } else if v == 0xFFFD {
                score -= 10
            }
        }
        return score
    }

    private static func chineseScore(_ text: String) -> Int {
        var score = 0
        for scalar in text.unicodeScalars.prefix(2000) {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) {
                score += 2
            } else if (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) {
                score += 2
            } else if v == 0xFFFD {
                score -= 10
            }
        }
        return score
    }
}
