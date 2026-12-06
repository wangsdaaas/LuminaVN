import Foundation
import UIKit

@MainActor
final class KiriKiriRuntime: VNRuntimeEngine {
    let engineType: VNEngineType = .kirikiri
    private(set) var state = VNSceneState(virtualWidth: 1280, virtualHeight: 720)
    var onStateChanged: ((VNSceneState) -> Void)?

    private let vfs: VirtualFileSystem
    private let audio = VNAudioEngine()
    private let encoding: VNTextEncodingOption
    private let tjs = TJSEvaluator()

    private var scenarioCache: [String: KAGScenario] = [:]
    private var currentStorage: String = ""
    private var pc: Int = 0

    private struct CallFrame: Codable {
        let storage: String
        let returnPC: Int
    }
    private var callStack: [CallFrame] = []

    private struct MacroDef {
        let tokens: [KAGToken]
    }
    private var macros: [String: MacroDef] = [:]
    private var recordingMacroName: String?
    private var recordingMacroTokens: [KAGToken] = []

    // Macro expansion stack
    private struct ExpansionFrame {
        let tokens: [KAGToken]
        var index: Int
        let params: [String: String]
    }
    private var expansionStack: [ExpansionFrame] = []

    // Conditional [if] / [elsif] / [else] / [endif] stack
    private struct IfFrame {
        var branchTaken: Bool
        var currentlyExecuting: Bool
        var parentExecuting: Bool
    }
    private var ifStack: [IfFrame] = []

    // Active [link] collector
    private struct PendingLink {
        let targetStorage: String?
        let targetLabel: String
        var text: String
    }
    private var activeLink: PendingLink?

    // Foreground/background layer pages
    private struct LayerRecord: Codable {
        var storage: String
        var pos: String
        var left: Double?
        var top: Double?
        var opacity: Double
        var visible: Bool
    }
    private var foreBase: String = ""
    private var backBase: String = ""
    private var foreLayers: [String: LayerRecord] = [:]
    private var backLayers: [String: LayerRecord] = [:]

    private var clearOnNextClick: Bool = false
    private var pendingVoiceFile: String?
    private var pendingLocateX: CGFloat = 0
    private var pendingLocateY: CGFloat = 0
    private var nextButtonID: Int = 1

    private struct Snapshot: Codable {
        let currentStorage: String
        let pc: Int
        let callStack: [CallFrame]
        let tjsVars: [String: TJSValue]
        let foreBase: String
        let backBase: String
        let foreLayers: [String: LayerRecord]
        let backLayers: [String: LayerRecord]
        let backgroundColorHex: String
        let currentBGM: String?
        let speakerName: String
        let fullDialogueText: String
        let isDialogueVisible: Bool
        let chapterTitle: String
        let backlog: [VNBacklogEntry]
    }

    init(gameRoot: URL, encoding: VNTextEncodingOption) {
        self.vfs = VirtualFileSystem(rootURL: gameRoot)
        self.encoding = encoding
    }

    func start() throws {
        resetState()
        let entryStorage = try resolveEntryScenario()
        try loadScenario(entryStorage, jumpToLabel: nil)
        runLoop()
        emitState()
    }

    func advance() {
        if state.isEnded || state.isWaitingForChoice || state.isWaitingForButton {
            return
        }
        if state.isWaitingForClick {
            state.isWaitingForClick = false
            if clearOnNextClick {
                state.fullDialogueText = ""
                clearOnNextClick = false
            }
            runLoop()
            emitState()
        }
    }

    func selectChoice(_ option: VNChoiceOption) {
        guard state.isWaitingForChoice else { return }
        state.isWaitingForChoice = false
        state.choices = []
        state.fullDialogueText = ""
        state.speakerName = ""
        jump(storage: option.targetStorage, target: option.targetLabel)
        runLoop()
        emitState()
    }

    func triggerButton(id: Int, targetLabel: String?, targetStorage: String?) {
        guard state.isWaitingForButton else { return }
        state.isWaitingForButton = false
        state.hotspots = []
        state.choices = []
        jump(storage: targetStorage, target: targetLabel)
        runLoop()
        emitState()
    }

    func replayVoice(_ path: String) {
        audio.playSE(from: vfs, path: path, channel: 0, loop: false)
    }

    func updateAudioVolumes(bgm: Double, se: Double) {
        audio.updateVolumes(bgm: bgm, se: se)
    }

    func stop() {
        audio.stopAll()
    }

    func diagnosticsSummary() -> String {
        [
            "引擎：KiriKiri / KAG3",
            "画布分辨率：\(Int(state.virtualWidth))×\(Int(state.virtualHeight))",
            "当前脚本：\(currentStorage) (Token \(pc))",
            "松散文件数：\(vfs.looseFileCount)",
            "已挂载封包：\(vfs.mountedArchiveSummary.isEmpty ? "无" : vfs.mountedArchiveSummary.joined(separator: ", "))",
            "当前背景：\(state.backgroundPath.isEmpty ? state.backgroundColorHex : state.backgroundPath)"
        ].joined(separator: "\n")
    }

    func captureSnapshot() -> Data? {
        let snap = Snapshot(
            currentStorage: currentStorage,
            pc: pc,
            callStack: callStack,
            tjsVars: tjs.vars,
            foreBase: foreBase,
            backBase: backBase,
            foreLayers: foreLayers,
            backLayers: backLayers,
            backgroundColorHex: state.backgroundColorHex,
            currentBGM: state.currentBGM,
            speakerName: state.speakerName,
            fullDialogueText: state.fullDialogueText,
            isDialogueVisible: state.isDialogueVisible,
            chapterTitle: state.chapterTitle,
            backlog: Array(state.backlog.suffix(80))
        )
        return try? JSONEncoder().encode(snap)
    }

    func restoreSnapshot(_ data: Data) -> Bool {
        guard let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return false
        }
        audio.stopAll()
        expansionStack.removeAll()
        ifStack.removeAll()
        activeLink = nil
        recordingMacroName = nil

        tjs.vars = snap.tjsVars
        callStack = snap.callStack
        foreBase = snap.foreBase
        backBase = snap.backBase
        foreLayers = snap.foreLayers
        backLayers = snap.backLayers

        do {
            try loadScenario(snap.currentStorage, jumpToLabel: nil)
        } catch {
            return false
        }
        pc = snap.pc

        state.backgroundColorHex = snap.backgroundColorHex
        state.speakerName = snap.speakerName
        state.fullDialogueText = snap.fullDialogueText
        state.isDialogueVisible = snap.isDialogueVisible
        state.chapterTitle = snap.chapterTitle
        state.backlog = snap.backlog
        state.choices = []
        state.hotspots = []
        state.isWaitingForClick = !snap.fullDialogueText.isEmpty
        state.isWaitingForChoice = false
        state.isWaitingForButton = false
        state.isEnded = false

        applyForePageToScene(duration: 0.15)
        if let bgm = snap.currentBGM, !bgm.isEmpty {
            state.currentBGM = bgm
            audio.playBGM(from: vfs, path: bgm, loop: true)
        } else {
            state.currentBGM = nil
        }

        emitState()
        return true
    }

    // MARK: - Scenario Loading

    private func resetState() {
        scenarioCache.removeAll()
        callStack.removeAll()
        macros.removeAll()
        expansionStack.removeAll()
        ifStack.removeAll()
        tjs.vars.removeAll()
        foreBase = ""
        backBase = ""
        foreLayers.removeAll()
        backLayers.removeAll()
        activeLink = nil
        recordingMacroName = nil
        clearOnNextClick = false
        state = VNSceneState(virtualWidth: 1280, virtualHeight: 720)
    }

    private func resolveEntryScenario() throws -> String {
        let priorityCandidates = [
            "first.ks",
            "data/scenario/first.ks",
            "scenario/first.ks",
            "startup.ks",
            "data/scenario/startup.ks",
            "title.ks",
            "data/scenario/title.ks"
        ]
        for cand in priorityCandidates {
            if vfs.readFile(cand) != nil {
                return cand
            }
        }
        let allKS = vfs.listAllFiles(withExtension: "ks")
        if let first = allKS.first {
            return first
        }
        throw VNRuntimeError.scriptNotFound("未找到 KAG3 入口脚本（first.ks 或其他 .ks 文件）。若该 XP3 游戏使用自定义加密，请先解包为标准目录或标准 XP3。")
    }

    private func loadScenario(_ storage: String, jumpToLabel: String?) throws {
        let key = VNPathNormalizer.normalize(storage)
        let scenario: KAGScenario
        if let cached = scenarioCache[key] {
            scenario = cached
        } else {
            guard let data = vfs.readFile(storage, candidateExtensions: ["ks"]) else {
                throw VNRuntimeError.scriptNotFound(storage)
            }
            let text = EncodingHelper.decodeText(data, preferred: encoding)
            scenario = KAGParser.parse(storage: key, source: text)
            scenarioCache[key] = scenario
        }

        currentStorage = key
        if let rawLabel = jumpToLabel, !rawLabel.isEmpty {
            let lbl = rawLabel.hasPrefix("*") ? String(rawLabel.dropFirst()).lowercased() : rawLabel.lowercased()
            if let idx = scenario.labels[lbl] {
                pc = idx
            } else {
                pc = 0
            }
        } else {
            pc = 0
        }
    }

    // MARK: - Execution Loop

    private func runLoop(maxSteps: Int = 5000) {
        var steps = 0
        while steps < maxSteps {
            steps += 1
            if state.isWaitingForClick || state.isWaitingForChoice || state.isWaitingForButton || state.isEnded {
                break
            }

            let token: KAGToken
            let activeMacroParams: [String: String]

            if !expansionStack.isEmpty {
                var top = expansionStack.removeLast()
                if top.index >= top.tokens.count {
                    continue
                }
                token = top.tokens[top.index]
                top.index += 1
                activeMacroParams = top.params
                if top.index < top.tokens.count {
                    expansionStack.append(top)
                }
            } else {
                guard let scenario = scenarioCache[currentStorage] else {
                    state.isEnded = true
                    break
                }
                guard pc >= 0 && pc < scenario.tokens.count else {
                    if let frame = callStack.popLast() {
                        try? loadScenario(frame.storage, jumpToLabel: nil)
                        pc = frame.returnPC
                        continue
                    }
                    state.isEnded = true
                    state.statusMessage = "剧本已播放完毕"
                    break
                }
                token = scenario.tokens[pc]
                pc += 1
                activeMacroParams = [:]
            }

            executeToken(token, macroParams: activeMacroParams)
        }
    }

    private var isExecutingBranch: Bool {
        ifStack.last?.currentlyExecuting ?? true
    }

    private func executeToken(_ token: KAGToken, macroParams: [String: String]) {
        // Recording [macro] body
        if let macroName = recordingMacroName {
            if case .tag(let name, _) = token, name == "endmacro" {
                macros[macroName] = MacroDef(tokens: recordingMacroTokens)
                recordingMacroName = nil
                recordingMacroTokens.removeAll()
            } else {
                recordingMacroTokens.append(token)
            }
            return
        }

        // Control-flow tags that run even when current [if] branch is skipped
        if case .tag(let name, let rawAttrs) = token {
            switch name {
            case "if":
                let parentExec = isExecutingBranch
                if !parentExec {
                    ifStack.append(IfFrame(branchTaken: true, currentlyExecuting: false, parentExecuting: false))
                } else {
                    let attrs = resolveAttrs(rawAttrs, macroParams: macroParams)
                    let cond = tjs.evaluate(attrs["exp"] ?? "false", macroParams: macroParams).asBool
                    ifStack.append(IfFrame(branchTaken: cond, currentlyExecuting: cond, parentExecuting: true))
                }
                return

            case "elsif":
                if var top = ifStack.popLast() {
                    if !top.parentExecuting || top.branchTaken {
                        top.currentlyExecuting = false
                    } else {
                        let attrs = resolveAttrs(rawAttrs, macroParams: macroParams)
                        let cond = tjs.evaluate(attrs["exp"] ?? "false", macroParams: macroParams).asBool
                        top.currentlyExecuting = cond
                        if cond { top.branchTaken = true }
                    }
                    ifStack.append(top)
                }
                return

            case "else":
                if var top = ifStack.popLast() {
                    if !top.parentExecuting || top.branchTaken {
                        top.currentlyExecuting = false
                    } else {
                        top.currentlyExecuting = true
                        top.branchTaken = true
                    }
                    ifStack.append(top)
                }
                return

            case "endif":
                _ = ifStack.popLast()
                return

            default:
                break
            }
        }

        guard isExecutingBranch else { return }

        switch token {
        case .label(_, let caption):
            if !caption.isEmpty {
                state.chapterTitle = caption
            }

        case .iscript(let code):
            tjs.executeBlock(code, macroParams: macroParams)

        case .text(let rawText):
            let text = interpolateInlineTJS(rawText, macroParams: macroParams)
            if var link = activeLink {
                link.text += text
                activeLink = link
                return
            }
            let (detectedSpeaker, body) = extractSpeaker(text)
            if !detectedSpeaker.isEmpty {
                state.speakerName = detectedSpeaker
            }
            if !body.isEmpty {
                state.fullDialogueText += body
                state.isDialogueVisible = true
            }

        case .tag(let name, let rawAttrs):
            let attrs = resolveAttrs(rawAttrs, macroParams: macroParams)
            if let macroDef = macros[name] {
                expansionStack.append(ExpansionFrame(tokens: macroDef.tokens, index: 0, params: attrs))
                return
            }
            executeTag(name: name, attrs: attrs, macroParams: macroParams)
        }
    }

    private func executeTag(name: String, attrs: [String: String], macroParams: [String: String]) {
        switch name {
        case "macro":
            if let mName = attrs["name"]?.lowercased(), !mName.isEmpty {
                recordingMacroName = mName
                recordingMacroTokens.removeAll()
            }

        case "eval":
            if let exp = attrs["exp"] {
                tjs.evaluate(exp, macroParams: macroParams)
            }

        case "emb":
            if let exp = attrs["exp"] {
                let text = tjs.evaluate(exp, macroParams: macroParams).asString
                if var link = activeLink {
                    link.text += text
                    activeLink = link
                } else {
                    state.fullDialogueText += text
                    state.isDialogueVisible = true
                }
            }

        case "ch":
            if let text = attrs["text"] {
                if var link = activeLink {
                    link.text += text
                    activeLink = link
                } else {
                    state.fullDialogueText += text
                    state.isDialogueVisible = true
                }
            }

        case "speaker", "name", "chara":
            state.speakerName = attrs["name"] ?? attrs["text"] ?? ""

        case "r":
            if activeLink == nil {
                state.fullDialogueText += "\n"
            }

        case "l":
            commitBacklogIfNeeded()
            state.isWaitingForClick = true
            clearOnNextClick = false

        case "p":
            commitBacklogIfNeeded()
            state.isWaitingForClick = true
            clearOnNextClick = true

        case "cm", "ct", "er":
            state.fullDialogueText = ""
            state.choices = []
            state.hotspots = []
            if name == "ct" { state.speakerName = "" }

        case "position":
            if let vis = attrs["visible"]?.lowercased() {
                state.isDialogueVisible = (vis != "false" && vis != "0")
            }

        case "image":
            handleImageTag(attrs)

        case "freeimage":
            let layer = attrs["layer"]?.lowercased() ?? "0"
            let page = attrs["page"]?.lowercased() ?? "fore"
            if layer == "base" {
                if page == "back" { backBase = "" } else { foreBase = ""; applyForePageToScene(duration: 0.25) }
            } else {
                if page == "back" {
                    backLayers.removeValue(forKey: layer)
                } else {
                    foreLayers.removeValue(forKey: layer)
                    applyForePageToScene(duration: 0.25)
                }
            }

        case "layopt":
            let layer = attrs["layer"]?.lowercased() ?? "0"
            let page = attrs["page"]?.lowercased() ?? "fore"
            if layer.hasPrefix("message") {
                if let vis = attrs["visible"]?.lowercased() {
                    state.isDialogueVisible = (vis != "false" && vis != "0")
                }
            } else {
                var targetMap = (page == "back") ? backLayers : foreLayers
                if var rec = targetMap[layer] {
                    if let vis = attrs["visible"]?.lowercased() {
                        rec.visible = (vis != "false" && vis != "0")
                    }
                    if let op = attrs["opacity"], let val = Double(op) {
                        rec.opacity = max(0, min(1, val / 255.0))
                    }
                    if let left = attrs["left"], let val = Double(left) { rec.left = val }
                    if let top = attrs["top"], let val = Double(top) { rec.top = val }
                    targetMap[layer] = rec
                    if page == "back" { backLayers = targetMap }
                    else { foreLayers = targetMap; applyForePageToScene(duration: 0.2) }
                }
            }

        case "backlay":
            backBase = foreBase
            backLayers = foreLayers

        case "trans":
            let timeMs = Double(attrs["time"] ?? "350") ?? 350
            foreBase = backBase
            foreLayers = backLayers
            applyForePageToScene(duration: max(0.05, min(2.0, timeMs / 1000.0)))

        case "wt":
            // Transition wait is handled smoothly via SwiftUI animation
            break

        case "quake":
            let hmax = CGFloat(Double(attrs["hmax"] ?? attrs["vmax"] ?? "10") ?? 10)
            state.quakeMagnitude = max(4, min(28, hmax))
            state.quakeToken += 1

        case "playbgm", "fadeinbgm":
            if let storage = attrs["storage"], !storage.isEmpty {
                let loop = (attrs["loop"]?.lowercased() != "false")
                let fadeSec = (name == "fadeinbgm") ? (Double(attrs["time"] ?? "800") ?? 800) / 1000.0 : 0
                state.currentBGM = storage
                audio.playBGM(from: vfs, path: storage, loop: loop, fadeInDuration: fadeSec)
            }

        case "stopbgm", "fadeoutbgm":
            let fadeSec = (name == "fadeoutbgm") ? (Double(attrs["time"] ?? "600") ?? 600) / 1000.0 : 0
            state.currentBGM = nil
            audio.stopBGM(fadeOutDuration: fadeSec)

        case "playse", "fadeinse":
            if let storage = attrs["storage"], !storage.isEmpty {
                let ch = Int(attrs["buf"] ?? "0") ?? 0
                let loop = (attrs["loop"]?.lowercased() == "true")
                if ch == 0 { pendingVoiceFile = storage }
                audio.playSE(from: vfs, path: storage, channel: ch, loop: loop)
            }

        case "stopse", "fadeoutse":
            let ch = attrs["buf"].flatMap { Int($0) }
            audio.stopSE(channel: ch)

        case "jump":
            jump(storage: attrs["storage"], target: attrs["target"])

        case "call":
            callStack.append(CallFrame(storage: currentStorage, returnPC: pc))
            jump(storage: attrs["storage"], target: attrs["target"])

        case "return":
            if let frame = callStack.popLast() {
                try? loadScenario(frame.storage, jumpToLabel: nil)
                pc = frame.returnPC
                if attrs["storage"] != nil || attrs["target"] != nil {
                    jump(storage: attrs["storage"], target: attrs["target"])
                }
            }

        case "link":
            activeLink = PendingLink(
                targetStorage: attrs["storage"],
                targetLabel: attrs["target"] ?? "",
                text: ""
            )

        case "endlink":
            if let link = activeLink {
                let label = link.text.trimmingCharacters(in: .whitespacesAndNewlines)
                state.choices.append(VNChoiceOption(
                    text: label.isEmpty ? "选项 \(state.choices.count + 1)" : label,
                    targetLabel: link.targetLabel,
                    targetStorage: link.targetStorage,
                    payloadIndex: state.choices.count
                ))
                activeLink = nil
            }

        case "locate":
            if let x = attrs["x"].flatMap({ Double($0) }) { pendingLocateX = CGFloat(x) }
            if let y = attrs["y"].flatMap({ Double($0) }) { pendingLocateY = CGFloat(y) }

        case "button":
            let storage = attrs["storage"]
            let target = attrs["target"] ?? ""
            let x = attrs["x"].flatMap({ Double($0) }).map({ CGFloat($0) }) ?? pendingLocateX
            let y = attrs["y"].flatMap({ Double($0) }).map({ CGFloat($0) }) ?? pendingLocateY
            let graphic = attrs["graphic"] ?? ""
            if let hint = attrs["hint"], !hint.isEmpty {
                state.choices.append(VNChoiceOption(
                    text: hint,
                    targetLabel: target,
                    targetStorage: storage,
                    payloadIndex: state.choices.count
                ))
            } else if !graphic.isEmpty, let img = VNImageLoader.loadImage(from: vfs, path: graphic) {
                let id = nextButtonID
                nextButtonID += 1
                state.hotspots.append(VNHotspotButton(
                    id: id,
                    rect: CGRect(x: x, y: y, width: img.size.width, height: img.size.height),
                    label: graphic,
                    image: img,
                    targetLabel: target,
                    targetStorage: storage
                ))
            } else {
                state.choices.append(VNChoiceOption(
                    text: target.isEmpty ? "继续" : target.replacingOccurrences(of: "*", with: ""),
                    targetLabel: target,
                    targetStorage: storage,
                    payloadIndex: state.choices.count
                ))
            }

        case "s":
            if !state.choices.isEmpty {
                state.isWaitingForChoice = true
            } else if !state.hotspots.isEmpty {
                state.isWaitingForButton = true
            } else {
                state.isEnded = true
                state.statusMessage = "剧本已暂停"
            }

        case "title":
            if let title = attrs["name"] {
                state.chapterTitle = title
            }

        default:
            break
        }
    }

    private func handleImageTag(_ attrs: [String: String]) {
        guard let storage = attrs["storage"], !storage.isEmpty else { return }
        let layer = attrs["layer"]?.lowercased() ?? "base"
        let page = attrs["page"]?.lowercased() ?? "fore"
        let visible = (attrs["visible"]?.lowercased() != "false" && attrs["visible"] != "0")
        let opacity = (Double(attrs["opacity"] ?? "255") ?? 255.0) / 255.0

        if layer == "base" {
            if page == "back" {
                backBase = storage
            } else {
                foreBase = storage
                applyForePageToScene(duration: 0.30)
            }
        } else {
            let rec = LayerRecord(
                storage: storage,
                pos: attrs["pos"]?.lowercased() ?? "center",
                left: attrs["left"].flatMap { Double($0) },
                top: attrs["top"].flatMap { Double($0) },
                opacity: max(0, min(1, opacity)),
                visible: visible
            )
            if page == "back" {
                backLayers[layer] = rec
            } else {
                foreLayers[layer] = rec
                applyForePageToScene(duration: 0.25)
            }
        }
    }

    private func applyForePageToScene(duration: Double) {
        state.transitionDuration = duration
        state.transitionToken += 1

        if foreBase.isEmpty {
            state.backgroundPath = ""
            state.backgroundImage = nil
            state.backgroundColorHex = "#000000"
        } else if foreBase.hasPrefix("#") || foreBase.lowercased() == "black" || foreBase.lowercased() == "white" {
            state.backgroundPath = ""
            state.backgroundImage = nil
            state.backgroundColorHex = foreBase.lowercased() == "white" ? "#FFFFFF" : (foreBase.hasPrefix("#") ? foreBase : "#000000")
        } else {
            state.backgroundPath = foreBase
            state.backgroundImage = VNImageLoader.loadImage(from: vfs, path: foreBase)
        }

        var spriteList: [VNSpriteLayer] = []
        for (layerKey, rec) in foreLayers {
            guard rec.visible else { continue }
            let img = VNImageLoader.loadImage(from: vfs, path: rec.storage)
            let alignment: VNLayerAlignment
            if rec.left != nil || rec.top != nil {
                alignment = .custom
            } else {
                switch rec.pos {
                case "left", "l", "left_center", "lc": alignment = .left
                case "right", "r", "right_center", "rc": alignment = .right
                default: alignment = .center
                }
            }
            let z = Double(Int(layerKey) ?? 10)
            spriteList.append(VNSpriteLayer(
                id: "krkr_layer_\(layerKey)",
                imagePath: rec.storage,
                image: img,
                alignment: alignment,
                x: CGFloat(rec.left ?? 0),
                y: CGFloat(rec.top ?? 0),
                opacity: rec.opacity,
                visible: rec.visible,
                zIndex: z
            ))
        }
        spriteList.sort { $0.zIndex < $1.zIndex }
        state.sprites = spriteList
    }

    private func jump(storage: String?, target: String?) {
        let nextStorage = (storage?.isEmpty == false) ? storage! : currentStorage
        do {
            try loadScenario(nextStorage, jumpToLabel: target)
        } catch {
            state.statusMessage = "脚本跳转失败：\(nextStorage) \(target ?? "")"
        }
    }

    private func resolveAttrs(_ rawAttrs: [String: String], macroParams: [String: String]) -> [String: String] {
        var resolved: [String: String] = [:]
        if rawAttrs["*"] == "true" {
            for (k, v) in macroParams { resolved[k] = v }
        }
        for (k, v) in rawAttrs where k != "*" {
            if v.hasPrefix("%") {
                let spec = String(v.dropFirst())
                let parts = spec.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                let paramKey = String(parts[0]).lowercased()
                let defaultVal = parts.count > 1 ? String(parts[1]) : ""
                resolved[k] = macroParams[paramKey] ?? defaultVal
            } else if v.hasPrefix("&") {
                let exp = String(v.dropFirst())
                resolved[k] = tjs.evaluate(exp, macroParams: macroParams).asString
            } else {
                resolved[k] = v
            }
        }
        return resolved
    }

    private func interpolateInlineTJS(_ text: String, macroParams: [String: String]) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let semi = text[text.index(after: i)...].firstIndex(of: ";") {
                let expr = String(text[text.index(after: i)..<semi])
                if !expr.isEmpty && expr.count < 64 && !expr.contains(" ") {
                    output += tjs.evaluate(expr, macroParams: macroParams).asString
                    i = text.index(after: semi)
                    continue
                }
            }
            output.append(text[i])
            i = text.index(after: i)
        }
        return output
    }

    private func extractSpeaker(_ text: String) -> (String, String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("【"), let end = trimmed.firstIndex(of: "】") {
            let speaker = String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
            let body = String(trimmed[trimmed.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            return (speaker, body)
        }
        return ("", text)
    }

    private func commitBacklogIfNeeded() {
        let text = state.fullDialogueText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if state.backlog.last?.text != text {
            state.backlog.append(VNBacklogEntry(
                speaker: state.speakerName,
                text: text,
                voiceFile: pendingVoiceFile
            ))
        }
        pendingVoiceFile = nil
    }

    private func emitState() {
        onStateChanged?(state)
    }
}
