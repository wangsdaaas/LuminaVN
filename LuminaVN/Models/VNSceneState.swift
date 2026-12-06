import Foundation
import UIKit

struct VNChoiceOption: Identifiable, Equatable {
    let id: String
    let text: String
    let targetLabel: String
    let targetStorage: String?
    let payloadIndex: Int

    init(
        id: String = UUID().uuidString,
        text: String,
        targetLabel: String,
        targetStorage: String? = nil,
        payloadIndex: Int = 0
    ) {
        self.id = id
        self.text = text
        self.targetLabel = targetLabel
        self.targetStorage = targetStorage
        self.payloadIndex = payloadIndex
    }
}

struct VNBacklogEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let speaker: String
    let text: String
    let voiceFile: String?

    init(id: UUID = UUID(), speaker: String, text: String, voiceFile: String? = nil) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.voiceFile = voiceFile
    }
}

enum VNLayerAlignment: String, Codable, Equatable {
    case left
    case center
    case right
    case custom
}

struct VNSpriteLayer: Identifiable, Equatable {
    let id: String
    var imagePath: String
    var image: UIImage?
    var alignment: VNLayerAlignment
    /// Normalized or virtual-canvas coordinates (used when alignment == .custom)
    var x: CGFloat
    var y: CGFloat
    var opacity: Double
    var visible: Bool
    var zIndex: Double
    /// Optional interactive button ID (for ONScripter spbtn / KAG button)
    var buttonID: Int?
    var buttonTargetLabel: String?
    var buttonTargetStorage: String?

    static func == (lhs: VNSpriteLayer, rhs: VNSpriteLayer) -> Bool {
        lhs.id == rhs.id &&
        lhs.imagePath == rhs.imagePath &&
        lhs.alignment == rhs.alignment &&
        lhs.x == rhs.x &&
        lhs.y == rhs.y &&
        lhs.opacity == rhs.opacity &&
        lhs.visible == rhs.visible &&
        lhs.zIndex == rhs.zIndex &&
        lhs.buttonID == rhs.buttonID &&
        lhs.buttonTargetLabel == rhs.buttonTargetLabel
    }
}

struct VNHotspotButton: Identifiable, Equatable {
    let id: Int
    /// Coordinates in logical canvas space (virtualWidth x virtualHeight)
    let rect: CGRect
    let label: String?
    let targetLabel: String?
    let targetStorage: String?
}

struct VNSceneState: Equatable {
    var virtualWidth: CGFloat = 1280
    var virtualHeight: CGFloat = 720
    var backgroundPath: String = ""
    var backgroundColorHex: String = "#000000"
    var backgroundImage: UIImage?
    var transitionDuration: Double = 0.28
    var transitionToken: Int = 0

    var sprites: [VNSpriteLayer] = []
    var hotspots: [VNHotspotButton] = []

    var speakerName: String = ""
    var fullDialogueText: String = ""
    var isDialogueVisible: Bool = true
    var isWaitingForClick: Bool = false
    var isWaitingForChoice: Bool = false
    var isWaitingForButton: Bool = false
    var choices: [VNChoiceOption] = []

    var monochromeTintHex: String?
    var isInvertedColors: Bool = false
    var quakeToken: Int = 0
    var quakeMagnitude: CGFloat = 0

    var chapterTitle: String = ""
    var currentBGM: String?
    var backlog: [VNBacklogEntry] = []
    var isEnded: Bool = false
    var statusMessage: String?

    static func == (lhs: VNSceneState, rhs: VNSceneState) -> Bool {
        lhs.virtualWidth == rhs.virtualWidth &&
        lhs.virtualHeight == rhs.virtualHeight &&
        lhs.backgroundPath == rhs.backgroundPath &&
        lhs.backgroundColorHex == rhs.backgroundColorHex &&
        lhs.transitionDuration == rhs.transitionDuration &&
        lhs.transitionToken == rhs.transitionToken &&
        lhs.sprites == rhs.sprites &&
        lhs.hotspots == rhs.hotspots &&
        lhs.speakerName == rhs.speakerName &&
        lhs.fullDialogueText == rhs.fullDialogueText &&
        lhs.isDialogueVisible == rhs.isDialogueVisible &&
        lhs.isWaitingForClick == rhs.isWaitingForClick &&
        lhs.isWaitingForChoice == rhs.isWaitingForChoice &&
        lhs.isWaitingForButton == rhs.isWaitingForButton &&
        lhs.choices == rhs.choices &&
        lhs.monochromeTintHex == rhs.monochromeTintHex &&
        lhs.isInvertedColors == rhs.isInvertedColors &&
        lhs.quakeToken == rhs.quakeToken &&
        lhs.chapterTitle == rhs.chapterTitle &&
        lhs.currentBGM == rhs.currentBGM &&
        lhs.backlog.count == rhs.backlog.count &&
        lhs.isEnded == rhs.isEnded &&
        lhs.statusMessage == rhs.statusMessage
    }
}
