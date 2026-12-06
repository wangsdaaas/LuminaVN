import Foundation

/// Unified Virtual File System for visual novel runtimes.
/// Resolves loose files first (case-insensitive), then mounted archives (patch*.xp3 > data.xp3 / 00.ns2 / arc*.nsa / arc.sar).
final class VirtualFileSystem {
    let rootURL: URL
    private var looseFiles: [String: URL] = [:]
    private var looseBasenameIndex: [String: URL] = [:]
    private var archives: [VNArchive] = []
    private var extraSearchPrefixes: [String] = []

    init(rootURL: URL) {
        self.rootURL = rootURL
        scanLooseFiles()
        mountArchives()
    }

    var mountedArchiveSummary: [String] {
        archives.map { "\($0.sourceURL.lastPathComponent) (\($0.allNormalizedPaths.count) entries)" }
    }

    var looseFileCount: Int {
        looseFiles.count
    }

    func addSearchPrefix(_ dir: String) {
        let norm = VNPathNormalizer.normalize(dir)
        guard !norm.isEmpty else { return }
        let withSlash = norm.hasSuffix("/") ? norm : (norm + "/")
        if !extraSearchPrefixes.contains(withSlash) {
            extraSearchPrefixes.insert(withSlash, at: 0)
        }
    }

    /// Read raw file bytes by relative path (case-insensitive, supports slash/backslash & optional extension probing).
    func readFile(_ path: String, candidateExtensions: [String] = []) -> Data? {
        let norm = VNPathNormalizer.normalize(path)
        if norm.isEmpty { return nil }

        var candidates = [norm]
        if !candidateExtensions.isEmpty {
            let ext = (norm as NSString).pathExtension
            if ext.isEmpty {
                for candExt in candidateExtensions {
                    candidates.append("\(norm).\(candExt.lowercased())")
                }
            }
        }

        // 1. Exact loose file match
        for cand in candidates {
            if let url = looseFiles[cand], let data = try? Data(contentsOf: url) {
                return data
            }
        }

        // 2. Archive match
        for cand in candidates {
            for archive in archives {
                if let data = archive.readData(normalizedPath: cand) {
                    return data
                }
            }
        }

        // 3. Common KiriKiri / ONScripter subdirectory prefixes
        let commonPrefixes = extraSearchPrefixes + [
            "data/", "scenario/", "data/scenario/",
            "bgimage/", "data/bgimage/",
            "fgimage/", "data/fgimage/",
            "image/", "data/image/", "img/", "cg/", "bg/", "fg/", "sys/", "system/",
            "bgm/", "data/bgm/", "music/",
            "sound/", "data/sound/", "se/",
            "voice/", "data/voice/",
            "assets/"
        ]
        for cand in candidates {
            for prefix in commonPrefixes {
                let prefixed = prefix + cand
                if let url = looseFiles[prefixed], let data = try? Data(contentsOf: url) {
                    return data
                }
                for archive in archives {
                    if let data = archive.readData(normalizedPath: prefixed) {
                        return data
                    }
                }
            }
        }

        // 4. Loose basename fallback
        for cand in candidates {
            let base = (cand as NSString).lastPathComponent
            if let url = looseBasenameIndex[base], let data = try? Data(contentsOf: url) {
                return data
            }
        }

        return nil
    }

    func listAllFiles(withExtension ext: String) -> [String] {
        let lowerExt = "." + ext.lowercased()
        var found = Set<String>()
        for key in looseFiles.keys where key.hasSuffix(lowerExt) {
            found.insert(key)
        }
        for archive in archives {
            for key in archive.allNormalizedPaths where key.hasSuffix(lowerExt) {
                found.insert(key)
            }
        }
        return found.sorted()
    }

    private func scanLooseFiles() {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let rootPath = rootURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(rootPath) else { continue }
            var rel = String(fullPath.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            let norm = VNPathNormalizer.normalize(rel)
            looseFiles[norm] = fileURL
            let base = (norm as NSString).lastPathComponent
            if looseBasenameIndex[base] == nil {
                looseBasenameIndex[base] = fileURL
            }
        }
    }

    private func mountArchives() {
        var xp3URLs: [URL] = []
        var ns2URLs: [URL] = []
        var nsaURLs: [URL] = []
        var sarURLs: [URL] = []

        for (norm, url) in looseFiles {
            if norm.hasSuffix(".xp3") {
                xp3URLs.append(url)
            } else if norm.hasSuffix(".ns2") {
                ns2URLs.append(url)
            } else if norm.hasSuffix(".nsa") || norm.hasSuffix(".ns3") {
                nsaURLs.append(url)
            } else if norm.hasSuffix(".sar") {
                sarURLs.append(url)
            }
        }

        // XP3: patch9 > patch2 > patch > other > data.xp3
        xp3URLs.sort { a, b in
            xp3Priority(a.lastPathComponent.lowercased()) > xp3Priority(b.lastPathComponent.lowercased())
        }
        // NS2: 00.ns2, 01.ns2, 02.ns2... (ascending)
        ns2URLs.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        // NSA: arc.nsa, arc1.nsa, arc2.nsa... (ascending)
        nsaURLs.sort { a, b in
            nsaSortKey(a.lastPathComponent.lowercased()) < nsaSortKey(b.lastPathComponent.lowercased())
        }
        sarURLs.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }

        for url in xp3URLs {
            if let xp3 = XP3Archive(url: url) { archives.append(xp3) }
        }
        for url in ns2URLs {
            if let ns2 = NS2Archive(url: url) { archives.append(ns2) }
        }
        for url in nsaURLs {
            if let nsa = NSAArchive(url: url, isSAR: false) {
                archives.append(nsa)
            } else if let ns2 = NS2Archive(url: url) {
                archives.append(ns2)
            }
        }
        for url in sarURLs {
            if let sar = NSAArchive(url: url, isSAR: true) { archives.append(sar) }
        }
    }

    private func xp3Priority(_ name: String) -> Int {
        if name.hasPrefix("patch") {
            let digits = name.filter(\.isNumber)
            return 1000 + (Int(digits) ?? 1)
        }
        if name == "data.xp3" { return 10 }
        return 100
    }

    private func nsaSortKey(_ name: String) -> (Int, String) {
        if name == "arc.nsa" { return (0, name) }
        let digits = name.filter(\.isNumber)
        if let n = Int(digits) { return (n + 1, name) }
        return (999, name)
    }
}
