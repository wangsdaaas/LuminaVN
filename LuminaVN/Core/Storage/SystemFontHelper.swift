import Foundation
import CoreText
import UIKit

enum SystemFontHelper {
    /// Resolves a guaranteed readable CJK font file path on the current iOS device (e.g. PingFang SC)
    /// to pass as fallback font when an ONScripter game folder does not bundle its own `default.ttf`.
    static func resolveCJKFallbackFontPath() -> String? {
        let baseFont = CTFontCreateUIFontForLanguage(.system, 24.0, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("PingFangSC-Regular" as CFString, 24.0, nil)
        let sample = "中文日本語" as CFString
        let cjkFont = CTFontCreateForString(baseFont, sample, CFRange(location: 0, length: CFStringGetLength(sample)))
        if let url = CTFontCopyAttribute(cjkFont, kCTFontURLAttribute) as? URL,
           FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }

        let fallbackCandidates = [
            "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
            "/System/Library/Fonts/Core/PingFang.ttc",
            "/System/Library/Fonts/Core/STHeiti-Light.ttc",
            "/System/Library/Fonts/Core/HiraginoSans-W3.ttc"
        ]
        for path in fallbackCandidates {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }
}
