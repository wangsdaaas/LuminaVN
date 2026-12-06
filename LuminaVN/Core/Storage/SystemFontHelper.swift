import Foundation
import CoreText
import UIKit

enum SystemFontHelper {
    /// Returns candidate CJK fallback font paths in priority order:
    /// 1) App-bundled open-source WenQuanYi Micro Hei (`fallback_cjk.ttc`, guaranteed FreeType-readable)
    /// 2) CoreText-resolved system CJK font
    /// 3) Known iOS system CJK font paths
    static func resolveCJKFallbackFontPaths() -> [String] {
        var paths: [String] = []
        let fm = FileManager.default

        func appendIfExists(_ p: String?) {
            guard let p, !p.isEmpty, fm.fileExists(atPath: p), !paths.contains(p) else { return }
            paths.append(p)
        }

        // 1. Bundled open-source CJK fallback font inside LuminaVN.app
        appendIfExists(Bundle.main.path(forResource: "fallback_cjk", ofType: "ttc"))
        appendIfExists(Bundle.main.path(forResource: "fallback_cjk", ofType: "ttf"))
        appendIfExists(Bundle.main.path(forResource: "fallback_cjk", ofType: "otf"))

        // 2. CoreText CJK system font resolution
        let baseFont = CTFontCreateUIFontForLanguage(.system, 24.0, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("PingFangSC-Regular" as CFString, 24.0, nil)
        let sample = "中文日本語" as CFString
        let cjkFont = CTFontCreateForString(baseFont, sample, CFRange(location: 0, length: CFStringGetLength(sample)))
        if let url = CTFontCopyAttribute(cjkFont, kCTFontURLAttribute) as? URL {
            appendIfExists(url.path)
        }

        // 3. Known iOS system font locations
        let fallbackCandidates = [
            "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
            "/System/Library/Fonts/Core/PingFang.ttc",
            "/System/Library/Fonts/Core/STHeiti-Light.ttc",
            "/System/Library/Fonts/Core/HiraginoSans-W3.ttc",
            "/System/Library/Fonts/CoreUI/SFUI.ttf"
        ]
        for path in fallbackCandidates {
            appendIfExists(path)
        }

        return paths
    }

    static func resolveCJKFallbackFontPath() -> String? {
        resolveCJKFallbackFontPaths().first
    }
}
