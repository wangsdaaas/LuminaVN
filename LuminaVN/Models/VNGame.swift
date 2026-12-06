import Foundation

struct VNGame: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var title: String
    var engine: VNEngineType
    /// Relative folder path under Documents/Games (or "BUILTIN_DEMO" for the bundled demo)
    var relativePath: String
    /// Optional relative path to a custom cover image inside the game directory or Covers directory
    var coverFileName: String?
    var encoding: VNTextEncodingOption
    var isBuiltinDemo: Bool
    var isFavorite: Bool
    var addedAt: Date
    var lastPlayedAt: Date?
    var playTimeSeconds: Double

    init(
        id: UUID = UUID(),
        title: String,
        engine: VNEngineType,
        relativePath: String,
        coverFileName: String? = nil,
        encoding: VNTextEncodingOption = .auto,
        isBuiltinDemo: Bool = false,
        isFavorite: Bool = false,
        addedAt: Date = Date(),
        lastPlayedAt: Date? = nil,
        playTimeSeconds: Double = 0
    ) {
        self.id = id
        self.title = title
        self.engine = engine
        self.relativePath = relativePath
        self.coverFileName = coverFileName
        self.encoding = encoding
        self.isBuiltinDemo = isBuiltinDemo
        self.isFavorite = isFavorite
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
        self.playTimeSeconds = playTimeSeconds
    }

    var formattedPlayTime: String {
        let totalMinutes = Int(playTimeSeconds / 60)
        if totalMinutes < 1 {
            return playTimeSeconds > 5 ? "不足 1 分钟" : "尚未游玩"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分钟"
        }
        return "\(minutes) 分钟"
    }
}
