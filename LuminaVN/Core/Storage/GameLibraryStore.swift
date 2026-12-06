import Foundation
import SwiftUI
import UIKit

@MainActor
final class GameLibraryStore: ObservableObject {
    @Published var games: [VNGame] = []
    @Published var settings: VNSettings = .default
    @Published var isImporting: Bool = false
    @Published var importStatusText: String = ""
    @Published var alertMessage: String?

    private let fm = FileManager.default

    var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var gamesRootURL: URL {
        documentsURL.appendingPathComponent("Games", isDirectory: true)
    }

    var savesRootURL: URL {
        documentsURL.appendingPathComponent("Saves", isDirectory: true)
    }

    var coversRootURL: URL {
        documentsURL.appendingPathComponent("Covers", isDirectory: true)
    }

    private var libraryIndexURL: URL {
        documentsURL.appendingPathComponent("library.json")
    }

    private var settingsURL: URL {
        documentsURL.appendingPathComponent("settings.json")
    }

    init() {
        ensureDirectories()
        loadSettings()
        loadLibrary()
        ensureBuiltinDemoExistsIfEmpty()
        rescanDocumentsGamesDirectory()
    }

    private func ensureDirectories() {
        for dir in [gamesRootURL, savesRootURL, coversRootURL] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Persistence

    func loadSettings() {
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(VNSettings.self, from: data) {
            settings = decoded
        }
    }

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func loadLibrary() {
        if let data = try? Data(contentsOf: libraryIndexURL),
           let decoded = try? JSONDecoder().decode([VNGame].self, from: data) {
            games = decoded
        }
    }

    func saveLibrary() {
        if let data = try? JSONEncoder().encode(games) {
            try? data.write(to: libraryIndexURL, options: .atomic)
        }
    }

    func ensureBuiltinDemoExistsIfEmpty() {
        guard !games.contains(where: { $0.isBuiltinDemo }) else { return }
        guard builtinDemoURL() != nil else { return }
        let demo = VNGame(
            title: "星尘之夜 · LuminaVN 演示",
            engine: .kirikiri,
            relativePath: "BUILTIN_DEMO",
            coverFileName: nil,
            encoding: .utf8,
            isBuiltinDemo: true,
            isFavorite: true
        )
        games.insert(demo, at: 0)
        saveLibrary()
    }

    func restoreBuiltinDemo() {
        if !games.contains(where: { $0.isBuiltinDemo }) {
            ensureBuiltinDemoExistsIfEmpty()
        }
    }

    func builtinDemoURL() -> URL? {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("BuiltinDemo", isDirectory: true),
           fm.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    func resolveGameRootURL(for game: VNGame) -> URL? {
        if game.isBuiltinDemo {
            return builtinDemoURL()
        }
        let dir = gamesRootURL.appendingPathComponent(game.relativePath, isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { return nil }
        return VNEngineDetector.unwrapSingleSubfolderIfNeeded(dir)
    }

    func coverImage(for game: VNGame) -> UIImage? {
        if let custom = game.coverFileName {
            let customURL = coversRootURL.appendingPathComponent(custom)
            if let data = try? Data(contentsOf: customURL), let img = UIImage(data: data) {
                return img
            }
        }
        guard let root = resolveGameRootURL(for: game) else { return nil }
        let candidates = [
            "cover.png", "cover.jpg", "cover.jpeg", "cover.webp",
            "assets/cover.png", "assets/bg_night.png",
            "title.png", "title.jpg", "bg.png", "bg.jpg"
        ]
        for rel in candidates {
            let url = root.appendingPathComponent(rel)
            if let data = try? Data(contentsOf: url), let img = VNImageLoader.decodeRawImage(data) {
                return img
            }
        }
        return nil
    }

    func setCustomCover(for gameID: UUID, imageData: Data) {
        guard let idx = games.firstIndex(where: { $0.id == gameID }) else { return }
        let filename = "\(gameID.uuidString).jpg"
        let dest = coversRootURL.appendingPathComponent(filename)
        if let img = UIImage(data: imageData), let jpeg = img.jpegData(compressionQuality: 0.85) {
            try? jpeg.write(to: dest, options: .atomic)
            games[idx].coverFileName = filename
            saveLibrary()
        }
    }

    func updateGame(_ updated: VNGame) {
        guard let idx = games.firstIndex(where: { $0.id == updated.id }) else { return }
        games[idx] = updated
        saveLibrary()
    }

    func recordPlaySession(gameID: UUID, durationSeconds: Double) {
        guard let idx = games.firstIndex(where: { $0.id == gameID }) else { return }
        games[idx].lastPlayedAt = Date()
        games[idx].playTimeSeconds += max(0, durationSeconds)
        saveLibrary()
    }

    func toggleFavorite(gameID: UUID) {
        guard let idx = games.firstIndex(where: { $0.id == gameID }) else { return }
        games[idx].isFavorite.toggle()
        saveLibrary()
    }

    func deleteGame(_ game: VNGame) {
        games.removeAll { $0.id == game.id }
        if !game.isBuiltinDemo {
            let folder = gamesRootURL.appendingPathComponent(game.relativePath, isDirectory: true)
            try? fm.removeItem(at: folder)
        }
        if let cover = game.coverFileName {
            try? fm.removeItem(at: coversRootURL.appendingPathComponent(cover))
        }
        let saveDir = savesRootURL.appendingPathComponent(game.id.uuidString, isDirectory: true)
        try? fm.removeItem(at: saveDir)
        saveLibrary()
    }

    // MARK: - Importing & Scanning

    /// Scan `Documents/Games/` for any folders dropped directly via the iOS Files app.
    func rescanDocumentsGamesDirectory() {
        ensureDirectories()
        guard let items = try? fm.contentsOfDirectory(
            at: gamesRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let existingRelPaths = Set(games.map(\.relativePath))
        var addedAny = false

        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rel = item.lastPathComponent
            if isDir && !existingRelPaths.contains(rel) {
                if let detected = VNEngineDetector.detectEngine(at: item) {
                    let game = VNGame(
                        title: rel,
                        engine: detected.engine,
                        relativePath: rel,
                        encoding: settings.defaultEncoding
                    )
                    games.append(game)
                    addedAny = true
                }
            }
        }

        // Remove stale entries whose folders were deleted externally via Files app
        let validGames = games.filter { game in
            if game.isBuiltinDemo { return true }
            let url = gamesRootURL.appendingPathComponent(game.relativePath, isDirectory: true)
            return fm.fileExists(atPath: url.path)
        }
        if validGames.count != games.count {
            games = validGames
            addedAny = true
        }

        if addedAny {
            saveLibrary()
        }
    }

    func importFromURL(_ url: URL) {
        isImporting = true
        importStatusText = "正在读取 \(url.lastPathComponent)..."
        let defaultEnc = settings.defaultEncoding
        let destRoot = gamesRootURL

        Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }

            let fileManager = FileManager.default
            let rawBaseName = url.deletingPathExtension().lastPathComponent
            let cleanFolderName = Self.uniqueFolderName(base: rawBaseName, in: destRoot)
            let destFolder = destRoot.appendingPathComponent(cleanFolderName, isDirectory: true)

            do {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    await MainActor.run {
                        self.importStatusText = "正在复制游戏文件夹..."
                    }
                    try fileManager.copyItem(at: url, to: destFolder)
                } else if url.pathExtension.lowercased() == "zip" {
                    await MainActor.run {
                        self.importStatusText = "正在解压 ZIP（自动修复中日文文件名编码）..."
                    }
                    try ZipArchiveExtractor.extract(zipURL: url, to: destFolder)
                } else {
                    throw NSError(
                        domain: "LuminaVN",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "请选择游戏文件夹或 .zip 压缩包。"]
                    )
                }

                guard let detected = VNEngineDetector.detectEngine(at: destFolder) else {
                    try? fileManager.removeItem(at: destFolder)
                    throw NSError(
                        domain: "LuminaVN",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "未在导入目录中检测到受支持的视觉小说脚本（KiriKiri .xp3/.ks、ONScripter nscript.dat/0.txt、或 HTML5 index.html）。"]
                    )
                }

                let newGame = VNGame(
                    title: rawBaseName.isEmpty ? cleanFolderName : rawBaseName,
                    engine: detected.engine,
                    relativePath: cleanFolderName,
                    encoding: defaultEnc
                )

                await MainActor.run {
                    self.games.insert(newGame, at: 0)
                    self.saveLibrary()
                    self.isImporting = false
                    self.importStatusText = ""
                }
            } catch {
                try? fileManager.removeItem(at: destFolder)
                await MainActor.run {
                    self.isImporting = false
                    self.importStatusText = ""
                    self.alertMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    nonisolated private static func uniqueFolderName(base: String, in root: URL) -> String {
        let sanitized = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = sanitized.isEmpty ? "Game" : sanitized
        let fm = FileManager.default
        var candidate = prefix
        var counter = 2
        while fm.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            candidate = "\(prefix)_\(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: - Save / Load Slots

    func loadSaveSlots(for gameID: UUID) -> [Int: VNSaveSlot] {
        let dir = savesRootURL.appendingPathComponent(gameID.uuidString, isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var result: [Int: VNSaveSlot] = [:]
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let slot = try? JSONDecoder().decode(VNSaveSlot.self, from: data) {
                result[slot.slotIndex] = slot
            }
        }
        return result
    }

    func writeSaveSlot(_ slot: VNSaveSlot, for gameID: UUID) {
        let dir = savesRootURL.appendingPathComponent(gameID.uuidString, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("slot_\(slot.slotIndex).json")
        if let data = try? JSONEncoder().encode(slot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func deleteSaveSlot(_ slotIndex: Int, for gameID: UUID) {
        let fileURL = savesRootURL
            .appendingPathComponent(gameID.uuidString, isDirectory: true)
            .appendingPathComponent("slot_\(slotIndex).json")
        try? fm.removeItem(at: fileURL)
    }
}
