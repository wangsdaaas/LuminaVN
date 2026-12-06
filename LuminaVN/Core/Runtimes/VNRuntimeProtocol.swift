import Foundation

enum VNRuntimeError: LocalizedError {
    case scriptNotFound(String)
    case unsupportedGame(String)

    var errorDescription: String? {
        switch self {
        case .scriptNotFound(let detail):
            return "未找到游戏入口脚本：\(detail)"
        case .unsupportedGame(let detail):
            return "暂不支持该游戏格式：\(detail)"
        }
    }
}

@MainActor
protocol VNRuntimeEngine: AnyObject {
    var engineType: VNEngineType { get }
    var state: VNSceneState { get }
    var onStateChanged: ((VNSceneState) -> Void)? { get set }

    func start() throws
    func advance()
    func selectChoice(_ option: VNChoiceOption)
    func triggerButton(id: Int, targetLabel: String?, targetStorage: String?)
    func replayVoice(_ path: String)
    func captureSnapshot() -> Data?
    func restoreSnapshot(_ data: Data) -> Bool
    func updateAudioVolumes(bgm: Double, se: Double)
    func diagnosticsSummary() -> String
    func stop()
}

extension VNRuntimeEngine {
    func diagnosticsSummary() -> String {
        "引擎：\(engineType.displayName)\n画布：\(Int(state.virtualWidth))×\(Int(state.virtualHeight))"
    }
}
