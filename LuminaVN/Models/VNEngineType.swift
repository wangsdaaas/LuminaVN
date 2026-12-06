import Foundation
import SwiftUI

enum VNEngineType: String, Codable, CaseIterable, Identifiable {
    case kirikiri = "kirikiri"
    case onscripter = "onscripter"
    case webVN = "webvn"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .kirikiri: return "KiriKiri / KAG3"
        case .onscripter: return "ONScripter"
        case .webVN: return "HTML5 / Tyrano"
        }
    }

    var shortBadge: String {
        switch self {
        case .kirikiri: return "KRKR"
        case .onscripter: return "ONS"
        case .webVN: return "WEB"
        }
    }

    var badgeColor: Color {
        switch self {
        case .kirikiri: return Color(red: 0.49, green: 0.52, blue: 0.98)
        case .onscripter: return Color(red: 0.95, green: 0.56, blue: 0.34)
        case .webVN: return Color(red: 0.27, green: 0.78, blue: 0.65)
        }
    }

    var iconName: String {
        switch self {
        case .kirikiri: return "sparkles.rectangle.stack"
        case .onscripter: return "scroll.fill"
        case .webVN: return "globe"
        }
    }
}

enum VNTextEncodingOption: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case utf8 = "utf8"
    case gbk = "gbk"
    case shiftJIS = "shift_jis"
    case utf16LE = "utf16le"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动检测"
        case .utf8: return "UTF-8"
        case .gbk: return "简体中文 (GBK / GB18030)"
        case .shiftJIS: return "日文 (Shift-JIS)"
        case .utf16LE: return "UTF-16 LE"
        }
    }
}

struct VNEngineDetector {
    /// Detect the most likely visual novel engine for a given game directory.
    static func detectEngine(at directory: URL) -> (engine: VNEngineType, resolvedRoot: URL)? {
        let root = unwrapSingleSubfolderIfNeeded(directory)
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let lowerNames = Set(items.map { $0.lastPathComponent.lowercased() })

        // 1. ONScripter signature files
        let onsIndicators: [String] = [
            "nscript.dat", "nscr_sec.dat", "nscript.___",
            "0.txt", "00.txt", "00.utf", "arc.nsa", "arc.sar", "arc1.nsa", "00.ns2", "arc.ns2"
        ]
        if onsIndicators.contains(where: { lowerNames.contains($0) })
            || lowerNames.contains(where: { $0.hasSuffix(".nsa") || $0.hasSuffix(".ns2") || $0.hasSuffix(".sar") }) {
            return (.onscripter, root)
        }

        // 2. KiriKiri / KAG3 signature files
        let hasXP3 = lowerNames.contains { $0.hasSuffix(".xp3") }
        let hasKS = lowerNames.contains { $0.hasSuffix(".ks") }
        let hasStartupTJS = lowerNames.contains("startup.tjs")
        let hasDataDirWithKS: Bool = {
            let dataDir = root.appendingPathComponent("data", isDirectory: true)
            let scenarioDir = dataDir.appendingPathComponent("scenario", isDirectory: true)
            for candidate in [dataDir, scenarioDir, root.appendingPathComponent("scenario", isDirectory: true)] {
                if let sub = try? fm.contentsOfDirectory(atPath: candidate.path),
                   sub.contains(where: {
                       let l = $0.lowercased()
                       return l.hasSuffix(".ks") || l.hasSuffix(".xp3") || l == "startup.tjs"
                   }) {
                    return true
                }
            }
            return false
        }()

        if hasXP3 || hasKS || hasStartupTJS || hasDataDirWithKS {
            return (.kirikiri, root)
        }

        // 3. HTML5 / TyranoScript / Web-based VN
        if lowerNames.contains("index.html") || lowerNames.contains("index.htm") {
            return (.webVN, root)
        }
        // Check inside www/ subfolder (RPGMaker MV/MZ / Tyrano packages)
        let wwwDir = root.appendingPathComponent("www", isDirectory: true)
        if fm.fileExists(atPath: wwwDir.appendingPathComponent("index.html").path) {
            return (.webVN, wwwDir)
        }

        // Deep scan fallback (depth 2) for nested ZIP structures
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if let nested = detectEngine(at: item) {
                    return nested
                }
            }
        }

        return nil
    }

    static func unwrapSingleSubfolderIfNeeded(_ directory: URL) -> URL {
        let fm = FileManager.default
        var current = directory
        for _ in 0..<3 {
            guard let items = try? fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                break
            }
            let meaningful = items.filter { $0.lastPathComponent != "__MACOSX" }
            if meaningful.count == 1,
               let first = meaningful.first,
               ((try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) {
                current = first
            } else {
                break
            }
        }
        return current
    }
}
