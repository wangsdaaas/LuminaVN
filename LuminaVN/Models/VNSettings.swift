import Foundation

enum VNOrientationPreference: String, Codable, CaseIterable, Identifiable {
    case landscape = "landscape"
    case auto = "auto"
    case portrait = "portrait"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .landscape: return "锁定横屏（推荐）"
        case .auto: return "跟随系统旋转"
        case .portrait: return "锁定竖屏"
        }
    }
}

struct VNSettings: Codable, Equatable {
    /// Internal schema version so v2.0.1 upgrades cleanly reset stretchFullscreen back to natural aspect ratio
    var settingsSchemaVersion: Int = 2
    /// Characters per second for typewriter effect (120+ means instant)
    var textSpeedCPS: Double = 45.0
    /// Delay in seconds before auto-advancing after line finishes
    var autoPlayDelay: Double = 2.0
    /// Master BGM volume (0.0 ... 1.0)
    var bgmVolume: Double = 0.85
    /// Sound effects & voice volume (0.0 ... 1.0)
    var seVolume: Double = 0.90
    /// Dialogue box background opacity (0.25 ... 0.95)
    var dialogueOpacity: Double = 0.78
    /// Dialogue font size in points
    var fontSize: Double = 18.0
    /// Default text encoding fallback
    var defaultEncoding: VNTextEncodingOption = .auto
    /// Preferred screen orientation during gameplay
    var playerOrientation: VNOrientationPreference = .landscape
    /// Keep screen awake while playing
    var keepScreenAwake: Bool = true
    /// Show virtual shortcut controls overlay
    var showControlBar: Bool = true
    /// Stretch game canvas edge-to-edge (false by default to preserve natural game aspect ratio)
    var stretchFullscreen: Bool = false
    /// Enable Virtual Mouse trackpad mode by default when launching ONScripter games
    var virtualMouseEnabled: Bool = true

    static let `default` = VNSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let savedSchema = try c.decodeIfPresent(Int.self, forKey: .settingsSchemaVersion) ?? 1
        settingsSchemaVersion = 2
        textSpeedCPS = try c.decodeIfPresent(Double.self, forKey: .textSpeedCPS) ?? 45.0
        autoPlayDelay = try c.decodeIfPresent(Double.self, forKey: .autoPlayDelay) ?? 2.0
        bgmVolume = try c.decodeIfPresent(Double.self, forKey: .bgmVolume) ?? 0.85
        seVolume = try c.decodeIfPresent(Double.self, forKey: .seVolume) ?? 0.90
        dialogueOpacity = try c.decodeIfPresent(Double.self, forKey: .dialogueOpacity) ?? 0.78
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 18.0
        defaultEncoding = try c.decodeIfPresent(VNTextEncodingOption.self, forKey: .defaultEncoding) ?? .auto
        playerOrientation = try c.decodeIfPresent(VNOrientationPreference.self, forKey: .playerOrientation) ?? .landscape
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        showControlBar = try c.decodeIfPresent(Bool.self, forKey: .showControlBar) ?? true
        if savedSchema < 2 {
            // Migrate v2.0.0 users back to natural game resolution aspect ratio by default
            stretchFullscreen = false
        } else {
            stretchFullscreen = try c.decodeIfPresent(Bool.self, forKey: .stretchFullscreen) ?? false
        }
        virtualMouseEnabled = try c.decodeIfPresent(Bool.self, forKey: .virtualMouseEnabled) ?? true
    }
}
