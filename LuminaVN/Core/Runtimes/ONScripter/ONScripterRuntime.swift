import Foundation
import UIKit

@MainActor
final class ONScripterRuntime: VNRuntimeEngine {
    let engineType: VNEngineType = .onscripter
    private(set) var state = VNSceneState(virtualWidth: 800, virtualHeight: 600)
    var onStateChanged: ((VNSceneState) -> Void)?

    private let vfs: VirtualFileSystem
    private let audio = VNAudioEngine()
    private let encoding: VNTextEncodingOption

    private var script = ONScripterScript(
        lines: [], labels: [:], jumpAnchors: [],
        virtualWidth: 800, virtualHeight: 600, sourceName: ""
    )
    private var pc: Int = 0
    private var statementQueue: [String] = []
    private var dialogueQueue: [DialogueSegment] = []
    private var callStack: [Int] = []
    private var subArgStack: [[String]] = []
    private var forStack: [ForFrame] = []

    private var numVars: [Int: Int] = [:]
    private var strVars: [Int: String] = [:]
    private var numAliases: [String: Int] = [:]
    private var strAliases: [String: String] = [:]
    private var customSubs: Set<String> = []

    private var standingSprites: [String: VNSpriteLayer] = [:] // "l", "c", "r"
    private var numberedSprites: [Int: VNSpriteLayer] = [:]
    private var numberedSprites2: [Int: VNSpriteLayer] = [:]
    private var btndefImage: UIImage?
    private var btndefPath: String = ""

    private var pendingButtonTargetVar: Int?
    private var pendingBexecStrVar: Int?
    private var pendingBexecNumVar: Int?
    private var isBexecMode: Bool = false
    private var isSelectGosubMode: Bool = false
    private var pendingSelectResultVar: Int?
    private var cselOptions: [VNChoiceOption] = []
    private var clearTextOnNextClick: Bool = false
    private var isRunningDefine: Bool = false
    private var currentVoicePath: String?
    private var currentLabelName: String = ""
    private var timerStartDate = Date()

    // Diagnostics tracking
    private var missingAssets: [String] = []
    private var unhandledCommands: Set<String> = []
    private var recentTrace: [String] = []
    private var lastClickedButtonID: Int?
    private var hasLuaScript: Bool = false

    private struct DialogueSegment {
        let text: String
        let waitForClick: Bool
        let clearAfter: Bool
        let noNewline: Bool
    }

    private struct ForFrame: Codable {
        let varIndex: Int
        let endValue: Int
        let stepValue: Int
        let loopLine: Int
    }

    private struct Snapshot: Codable {
        let pc: Int
        let callStack: [Int]
        let forStack: [ForFrame]
        let numVars: [String: Int]
        let strVars: [String: String]
        let backgroundPath: String
        let backgroundColorHex: String
        let currentBGM: String?
        let speakerName: String
        let fullDialogueText: String
        let isDialogueVisible: Bool
        let chapterTitle: String
        let monochromeTintHex: String?
        let isInvertedColors: Bool
        let standingPaths: [String: String]
        let spriteSnapshots: [SpriteSnap]
        let backlog: [VNBacklogEntry]

        struct SpriteSnap: Codable {
            let slot: Int
            let imagePath: String
            let x: Double
            let y: Double
            let opacity: Double
            let visible: Bool
        }
    }

    init(gameRoot: URL, encoding: VNTextEncodingOption) {
        self.vfs = VirtualFileSystem(rootURL: gameRoot)
        self.encoding = encoding
    }

    func start() throws {
        script = try ONScripterParser.loadScript(from: vfs, encoding: encoding)
        resetRuntimeState()
        state.virtualWidth = script.virtualWidth
        state.virtualHeight = script.virtualHeight
        hasLuaScript = (vfs.readFile("system.lua") != nil)

        // Execute *define block with generous step budget for large commercial games
        if let defineLine = script.labels["define"] {
            isRunningDefine = true
            pc = defineLine + 1
            runLoop(maxSteps: 300_000)
            isRunningDefine = false
        }

        if let startLine = script.labels["start"] {
            pc = startLine + 1
            currentLabelName = "*start"
        } else {
            pc = 0
        }
        statementQueue.removeAll()
        dialogueQueue.removeAll()
        runLoop()
        emitState()
    }

    func advance() {
        if state.isEnded || state.isWaitingForChoice {
            return
        }
        // In bexec mode, tapping empty canvas returns "LCLICK" / -1
        if state.isWaitingForButton && isBexecMode {
            state.isWaitingForButton = false
            isBexecMode = false
            if let sIdx = pendingBexecStrVar { strVars[sIdx] = "LCLICK" }
            if let nIdx = pendingBexecNumVar { numVars[nIdx] = -1 }
            pendingBexecStrVar = nil
            pendingBexecNumVar = nil
            recordTrace("bexec -> LCLICK")
            runLoop()
            emitState()
            return
        }
        if state.isWaitingForButton {
            return
        }
        if state.isWaitingForClick {
            state.isWaitingForClick = false
            if clearTextOnNextClick {
                state.fullDialogueText = ""
                state.speakerName = ""
                clearTextOnNextClick = false
            }
            runLoop()
            emitState()
        }
    }

    func selectChoice(_ option: VNChoiceOption) {
        guard state.isWaitingForChoice else { return }
        state.isWaitingForChoice = false
        state.choices = []

        if let resVar = pendingSelectResultVar {
            numVars[resVar] = option.payloadIndex
            pendingSelectResultVar = nil
            runLoop()
            emitState()
            return
        }

        if isSelectGosubMode {
            isSelectGosubMode = false
            callStack.append(pc)
            subArgStack.append([])
        }
        jumpToLabel(option.targetLabel)
        runLoop()
        emitState()
    }

    func triggerButton(id: Int, targetLabel: String?, targetStorage: String?) {
        guard state.isWaitingForButton else { return }
        state.isWaitingForButton = false
        lastClickedButtonID = id
        if isBexecMode {
            isBexecMode = false
            if let sIdx = pendingBexecStrVar { strVars[sIdx] = "S\(id)" }
            if let nIdx = pendingBexecNumVar { numVars[nIdx] = id }
            pendingBexecStrVar = nil
            pendingBexecNumVar = nil
            recordTrace("bexec -> S\(id) (\(id))")
        } else if let varIdx = pendingButtonTargetVar {
            numVars[varIdx] = id
            pendingButtonTargetVar = nil
            recordTrace("btnwait -> \(id)")
        }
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
        var lines: [String] = []
        lines.append("引擎：ONScripter (\(script.sourceName))")
        lines.append("画布分辨率：\(Int(state.virtualWidth))×\(Int(state.virtualHeight))")
        lines.append("当前执行位置：第 \(pc) 行 / \(script.lines.count) 行 (\(currentLabelName))")
        lines.append("松散文件数：\(vfs.looseFileCount)")
        lines.append("已挂载封包：\(vfs.mountedArchiveSummary.isEmpty ? "无" : vfs.mountedArchiveSummary.joined(separator: ", "))")
        if hasLuaScript {
            lines.append("⚠️ 检测到 system.lua：部分依赖 NSLua 扩展的菜单/系统界面可能无法完整渲染")
        }
        lines.append("当前背景：\(state.backgroundPath.isEmpty ? state.backgroundColorHex : state.backgroundPath) (\(state.backgroundImage != nil ? "已加载" : "未加载"))")
        let btnSprites = state.sprites.filter { $0.buttonID != nil }.map { "sp#\($0.id)->btn\($0.buttonID ?? 0)" }
        let waitDesc = state.isWaitingForButton ? (isBexecMode ? "等待 bexec" : "等待 btnwait") : (state.isWaitingForChoice ? "等待选项" : (state.isWaitingForClick ? "等待点击" : "运行中"))
        lines.append("状态：\(waitDesc) | 活跃精灵：\(state.sprites.filter(\.visible).count) | btn热区：\(state.hotspots.count) | 精灵按钮：\(btnSprites.count)")
        if let lastBtn = lastClickedButtonID {
            lines.append("上次点击按钮 ID：\(lastBtn)")
        }
        if !recentTrace.isEmpty {
            lines.append("\n最近执行轨迹：")
            for t in recentTrace.suffix(12) {
                lines.append("  \(t)")
            }
        }
        if !missingAssets.isEmpty {
            lines.append("\n最近缺失的资源路径：")
            for m in missingAssets.suffix(12) {
                lines.append("  • \(m)")
            }
        }
        if !unhandledCommands.isEmpty {
            lines.append("\n忽略的扩展指令：\(Array(unhandledCommands).sorted().prefix(25).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    func captureSnapshot() -> Data? {
        var strNumVars: [String: Int] = [:]
        for (k, v) in numVars { strNumVars[String(k)] = v }
        var strStrVars: [String: String] = [:]
        for (k, v) in strVars { strStrVars[String(k)] = v }

        var standPaths: [String: String] = [:]
        for (k, v) in standingSprites { standPaths[k] = v.imagePath }

        let spriteSnaps = numberedSprites.map { (slot, layer) in
            Snapshot.SpriteSnap(
                slot: slot,
                imagePath: layer.imagePath,
                x: Double(layer.x),
                y: Double(layer.y),
                opacity: layer.opacity,
                visible: layer.visible
            )
        }

        let snap = Snapshot(
            pc: pc,
            callStack: callStack,
            forStack: forStack,
            numVars: strNumVars,
            strVars: strStrVars,
            backgroundPath: state.backgroundPath,
            backgroundColorHex: state.backgroundColorHex,
            currentBGM: state.currentBGM,
            speakerName: state.speakerName,
            fullDialogueText: state.fullDialogueText,
            isDialogueVisible: state.isDialogueVisible,
            chapterTitle: state.chapterTitle,
            monochromeTintHex: state.monochromeTintHex,
            isInvertedColors: state.isInvertedColors,
            standingPaths: standPaths,
            spriteSnapshots: spriteSnaps,
            backlog: Array(state.backlog.suffix(80))
        )
        return try? JSONEncoder().encode(snap)
    }

    func restoreSnapshot(_ data: Data) -> Bool {
        guard let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return false
        }
        audio.stopAll()
        statementQueue.removeAll()
        dialogueQueue.removeAll()
        pc = snap.pc
        callStack = snap.callStack
        subArgStack = Array(repeating: [], count: callStack.count)
        forStack = snap.forStack
        numVars = Dictionary(uniqueKeysWithValues: snap.numVars.compactMap { k, v in Int(k).map { ($0, v) } })
        strVars = Dictionary(uniqueKeysWithValues: snap.strVars.compactMap { k, v in Int(k).map { ($0, v) } })

        state.backgroundPath = snap.backgroundPath
        state.backgroundColorHex = snap.backgroundColorHex
        state.backgroundImage = snap.backgroundPath.isEmpty ? nil : loadONSImage(snap.backgroundPath)

        standingSprites.removeAll()
        for (posKey, rawPath) in snap.standingPaths {
            if let img = loadONSImage(rawPath) {
                standingSprites[posKey] = makeStandingLayer(posKey: posKey, rawPath: rawPath, image: img)
            }
        }

        numberedSprites.removeAll()
        numberedSprites2.removeAll()
        for sp in snap.spriteSnapshots {
            let img = loadONSImage(sp.imagePath)
            numberedSprites[sp.slot] = VNSpriteLayer(
                id: "ons_sp_\(sp.slot)",
                imagePath: sp.imagePath,
                image: img,
                alignment: .custom,
                x: CGFloat(sp.x),
                y: CGFloat(sp.y),
                opacity: sp.opacity,
                visible: sp.visible,
                zIndex: Double(1000 - sp.slot)
            )
        }

        state.speakerName = snap.speakerName
        state.fullDialogueText = snap.fullDialogueText
        state.isDialogueVisible = snap.isDialogueVisible
        state.chapterTitle = snap.chapterTitle
        state.monochromeTintHex = snap.monochromeTintHex
        state.isInvertedColors = snap.isInvertedColors
        state.backlog = snap.backlog
        state.isWaitingForClick = !snap.fullDialogueText.isEmpty
        state.isWaitingForChoice = false
        state.isWaitingForButton = false
        state.choices = []
        state.hotspots = []
        state.isEnded = false
        rebuildSpriteList()

        if let bgm = snap.currentBGM, !bgm.isEmpty {
            state.currentBGM = bgm
            audio.playBGM(from: vfs, path: bgm, loop: true)
        } else {
            state.currentBGM = nil
        }

        emitState()
        return true
    }

    // MARK: - Execution Core

    private func resetRuntimeState() {
        pc = 0
        statementQueue.removeAll()
        dialogueQueue.removeAll()
        callStack.removeAll()
        subArgStack.removeAll()
        forStack.removeAll()
        numVars.removeAll()
        strVars.removeAll()
        numAliases.removeAll()
        strAliases.removeAll()
        customSubs.removeAll()
        standingSprites.removeAll()
        numberedSprites.removeAll()
        numberedSprites2.removeAll()
        btndefImage = nil
        btndefPath = ""
        cselOptions.removeAll()
        missingAssets.removeAll()
        unhandledCommands.removeAll()
        recentTrace.removeAll()
        lastClickedButtonID = nil
        pendingButtonTargetVar = nil
        pendingBexecStrVar = nil
        pendingBexecNumVar = nil
        isBexecMode = false
        clearTextOnNextClick = false
        timerStartDate = Date()
        state = VNSceneState(virtualWidth: script.virtualWidth, virtualHeight: script.virtualHeight)
    }

    private func runLoop(maxSteps: Int = 12_000) {
        var steps = 0
        while steps < maxSteps {
            steps += 1
            if state.isWaitingForClick || state.isWaitingForChoice || state.isWaitingForButton || state.isEnded {
                break
            }

            // Drain any pending inline dialogue segments first
            if !dialogueQueue.isEmpty {
                let seg = dialogueQueue.removeFirst()
                applyDialogueSegment(seg)
                continue
            }

            if !statementQueue.isEmpty {
                let stmt = statementQueue.removeFirst()
                executeStatement(stmt)
                continue
            }

            guard pc >= 0 && pc < script.lines.count else {
                if !isRunningDefine {
                    state.isEnded = true
                    state.statusMessage = "剧本已播放完毕"
                }
                break
            }

            let rawLine = script.lines[pc]
            pc += 1

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix(";") {
                continue
            }

            // `~` is the ONScripter jumpb/jumpf jump bookmark — NEVER dialogue!
            if trimmed == "~" {
                continue
            }

            // Label line
            if trimmed.hasPrefix("*") {
                let lbl = trimmed.dropFirst().prefix(while: { !$0.isWhitespace && $0 != ";" && $0 != ":" }).lowercased()
                currentLabelName = "*\(lbl)"
                if isRunningDefine && lbl == "start" {
                    break
                }
                continue
            }

            // Standalone click-wait markers
            if trimmed == "\\" {
                state.isWaitingForClick = true
                clearTextOnNextClick = true
                continue
            }
            if trimmed == "@" {
                state.isWaitingForClick = true
                clearTextOnNextClick = false
                continue
            }

            if isRunningDefine {
                let stmts = ONScripterParser.splitStatements(trimmed)
                for s in stmts {
                    if s.lowercased() == "game" {
                        return
                    }
                    executeStatement(s)
                }
                continue
            }

            // Leading `:` means command sequence
            if trimmed.hasPrefix(":") {
                let stmts = ONScripterParser.splitStatements(String(trimmed.dropFirst()))
                if !stmts.isEmpty {
                    statementQueue.insert(contentsOf: stmts, at: 0)
                }
                continue
            }

            if isDialogueLine(trimmed) {
                enqueueDialogueLine(trimmed)
            } else {
                let stmts = ONScripterParser.splitStatements(trimmed)
                if !stmts.isEmpty {
                    statementQueue.insert(contentsOf: stmts, at: 0)
                }
            }
        }
    }

    private func isDialogueLine(_ trimmed: String) -> Bool {
        guard let first = trimmed.first else { return false }
        if first == "~" || first == ":" || first == ";" || first == "*" {
            return false
        }
        if first == "`" || first == "^" || first == "「" || first == "『" || first == "【" || first == "（" || first == "—" || first == "…" {
            return true
        }
        // Inline color code followed by dialogue (e.g., `#FFFFFF你好`)
        if first == "#" && trimmed.count > 7 {
            return true
        }
        // Non-ASCII leading character (Chinese / Japanese text) is always dialogue in ONScripter
        if !first.isASCII {
            return true
        }
        // Check leading ASCII identifier against known commands / defsubs
        let token = trimmed.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" }).lowercased()
        if token.isEmpty {
            return true
        }
        if customSubs.contains(token) || Self.knownCommands.contains(token) {
            return false
        }
        return false
    }

    private func enqueueDialogueLine(_ raw: String) {
        var text = raw
        if text.hasPrefix("`") { text.removeFirst() }

        // Split inline `@` (click wait) and `\` (click wait + clear page)
        var segments: [DialogueSegment] = []
        var buf = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" {
                segments.append(DialogueSegment(text: buf, waitForClick: true, clearAfter: true, noNewline: false))
                buf = ""
            } else if ch == "@" {
                segments.append(DialogueSegment(text: buf, waitForClick: true, clearAfter: false, noNewline: false))
                buf = ""
            } else if ch == "/" && i == chars.count - 1 {
                segments.append(DialogueSegment(text: buf, waitForClick: false, clearAfter: false, noNewline: true))
                buf = ""
            } else if ch == "^" {
                // No-wait pause marker
            } else {
                buf.append(ch)
            }
            i += 1
        }
        if !buf.isEmpty {
            segments.append(DialogueSegment(text: buf, waitForClick: false, clearAfter: false, noNewline: false))
        }
        if !segments.isEmpty {
            dialogueQueue.insert(contentsOf: segments, at: 0)
        }
    }

    private func applyDialogueSegment(_ seg: DialogueSegment) {
        let cleaned = cleanDialogueText(seg.text)
        let (detectedSpeaker, body) = extractSpeaker(from: cleaned)
        if !detectedSpeaker.isEmpty {
            state.speakerName = detectedSpeaker
        }

        if !body.isEmpty {
            if state.fullDialogueText.isEmpty {
                state.fullDialogueText = body
            } else {
                state.fullDialogueText += (seg.noNewline ? "" : "\n") + body
            }
            state.isDialogueVisible = true
            state.backlog.append(VNBacklogEntry(
                speaker: state.speakerName,
                text: body,
                voiceFile: currentVoicePath
            ))
            currentVoicePath = nil
        }

        if seg.waitForClick {
            state.isWaitingForClick = true
            clearTextOnNextClick = seg.clearAfter
        }
    }

    private func cleanDialogueText(_ input: String) -> String {
        var result = input
        // Strip inline color codes `#RRGGBB`
        if let colorRegex = try? NSRegularExpression(pattern: #"#[0-9a-fA-F]{6}"#) {
            let range = NSRange(result.startIndex..., in: result)
            result = colorRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        // Strip inline ONScripter formatting escapes like !w500, !d500, !s20, !sd
        if let escRegex = try? NSRegularExpression(pattern: #"!(?:[wds]\d+|sd)"#, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            result = escRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        result = result.replacingOccurrences(of: "_", with: "")
        return result.trimmingCharacters(in: .whitespaces)
    }

    private func extractSpeaker(from text: String) -> (String, String) {
        if text.hasPrefix("【"), let end = text.firstIndex(of: "】") {
            let speaker = String(text[text.index(after: text.startIndex)..<end])
            let body = String(text[text.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            return (speaker, body)
        }
        return ("", text)
    }

    private func executeStatement(_ stmt: String) {
        let trimmed = stmt.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "~" else { return }
        if !isRunningDefine {
            recordTrace("L\(pc): \(String(trimmed.prefix(72)))")
        }

        if trimmed == "\\" {
            state.isWaitingForClick = true
            clearTextOnNextClick = true
            return
        }
        if trimmed == "@" {
            state.isWaitingForClick = true
            clearTextOnNextClick = false
            return
        }
        if trimmed.hasPrefix("`") {
            enqueueDialogueLine(trimmed)
            return
        }

        let cmdEnd = trimmed.firstIndex(where: { $0.isWhitespace || $0 == "," }) ?? trimmed.endIndex
        let cmd = String(trimmed[..<cmdEnd]).lowercased()
        let rest = String(trimmed[cmdEnd...]).trimmingCharacters(in: .whitespaces)

        if cmd == "if" || cmd == "notif" {
            executeConditional(rest, negated: cmd == "notif")
            return
        }

        if customSubs.contains(cmd) {
            let subArgs = ONScripterParser.splitArgs(rest)
            subArgStack.append(subArgs)
            callStack.append(pc)
            jumpToLabel(cmd)
            return
        }

        let args = ONScripterParser.splitArgs(rest)

        switch cmd {
        case "game":
            if isRunningDefine {
                pc = script.lines.count
            }

        case "nsadir":
            if let dir = args.first {
                vfs.addSearchPrefix(evalString(dir))
            }

        case "numalias":
            if args.count >= 2 {
                numAliases[args[0].lowercased()] = evalInt(args[1])
            }

        case "stralias":
            if args.count >= 2 {
                strAliases[args[0].lowercased()] = evalString(args[1])
            }

        case "defsub":
            if let name = args.first?.lowercased(), !name.isEmpty {
                customSubs.insert(name)
            }

        case "getparam":
            let currentArgs = subArgStack.last ?? []
            for (idx, target) in args.enumerated() where idx < currentArgs.count {
                assignVar(target: target, rawValue: currentArgs[idx])
            }

        case "caption":
            if let title = args.first {
                state.chapterTitle = evalString(title)
            }

        case "goto":
            if let target = args.first {
                jumpToLabel(target)
            }

        case "gosub":
            if let target = args.first {
                callStack.append(pc)
                subArgStack.append([])
                jumpToLabel(target)
            }

        case "return":
            if let returnPC = callStack.popLast() {
                _ = subArgStack.popLast()
                pc = returnPC
                if let overrideTarget = args.first, overrideTarget.hasPrefix("*") {
                    jumpToLabel(overrideTarget)
                }
            }

        case "jumpb":
            if let targetAnchor = script.jumpAnchors.last(where: { $0 < pc - 1 }) {
                pc = targetAnchor + 1
                statementQueue.removeAll()
            }

        case "jumpf":
            if let targetAnchor = script.jumpAnchors.first(where: { $0 >= pc }) {
                pc = targetAnchor + 1
                statementQueue.removeAll()
            }

        case "tablegoto":
            if args.count >= 2 {
                let idx = evalInt(args[0])
                let labelArgIdx = idx + 1
                if labelArgIdx >= 1 && labelArgIdx < args.count {
                    jumpToLabel(args[labelArgIdx])
                }
            }

        case "skip":
            if let delta = args.first {
                pc = max(0, pc + evalInt(delta) - 1)
                statementQueue.removeAll()
            }

        case "mov":
            if args.count >= 2 {
                assignVar(target: args[0], rawValue: args[1])
            }

        case "add":
            if args.count >= 2 {
                if args[0].hasPrefix("$") {
                    if let idx = resolveVarIndex(args[0]) {
                        strVars[idx] = (strVars[idx] ?? "") + evalString(args[1])
                    }
                } else if let idx = resolveVarIndex(args[0]) {
                    numVars[idx] = (numVars[idx] ?? 0) + evalInt(args[1])
                }
            }

        case "sub":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                numVars[idx] = (numVars[idx] ?? 0) - evalInt(args[1])
            }

        case "mul":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                numVars[idx] = (numVars[idx] ?? 0) * evalInt(args[1])
            }

        case "div":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                let d = evalInt(args[1])
                if d != 0 { numVars[idx] = (numVars[idx] ?? 0) / d }
            }

        case "mod":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                let d = evalInt(args[1])
                if d != 0 { numVars[idx] = (numVars[idx] ?? 0) % d }
            }

        case "inc":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = (numVars[idx] ?? 0) + 1
            }

        case "dec":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = (numVars[idx] ?? 0) - 1
            }

        case "rnd":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                let upper = max(1, evalInt(args[1]))
                numVars[idx] = Int.random(in: 0..<upper)
            }

        case "rnd2":
            if args.count >= 3, let idx = resolveVarIndex(args[0]) {
                let lo = evalInt(args[1])
                let hi = max(lo, evalInt(args[2]))
                numVars[idx] = Int.random(in: lo...hi)
            }

        case "cmp":
            if args.count >= 3, let idx = resolveVarIndex(args[0]) {
                let a = evalString(args[1])
                let b = evalString(args[2])
                numVars[idx] = (a == b) ? 0 : (a < b ? -1 : 1)
            }

        case "len":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                numVars[idx] = evalString(args[1]).count
            }

        case "mid":
            if args.count >= 4, let idx = resolveVarIndex(args[0]) {
                let src = Array(evalString(args[1]))
                let start = max(0, min(src.count, evalInt(args[2])))
                let length = max(0, min(src.count - start, evalInt(args[3])))
                strVars[idx] = String(src[start..<(start + length)])
            }

        case "itoa", "itoa2":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                strVars[idx] = String(evalInt(args[1]))
            }

        case "atoi":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                numVars[idx] = Int(evalString(args[1])) ?? 0
            }

        case "resettimer":
            timerStartDate = Date()

        case "gettimer":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = Int(Date().timeIntervalSince(timerStartDate) * 1000)
            }

        case "getversion":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = 296
            }

        case "ispage":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = clearTextOnNextClick ? 1 : 0
            }

        case "isskip":
            if let first = args.first, let idx = resolveVarIndex(first) {
                numVars[idx] = 0
            }

        case "for":
            executeForLoop(rest)

        case "next":
            if let frame = forStack.popLast() {
                let nextVal = (numVars[frame.varIndex] ?? 0) + frame.stepValue
                numVars[frame.varIndex] = nextVal
                let shouldContinue = frame.stepValue >= 0
                    ? nextVal <= frame.endValue
                    : nextVal >= frame.endValue
                if shouldContinue {
                    forStack.append(frame)
                    pc = frame.loopLine
                }
            }

        case "break":
            _ = forStack.popLast()

        case "bg":
            if let bgArg = args.first {
                let val = evalString(bgArg)
                standingSprites.removeAll()
                rebuildSpriteList()
                applyBackground(val)
            }

        case "ld":
            if args.count >= 2 {
                let posKey = args[0].lowercased()
                let imgSpec = evalString(args[1])
                if let img = loadONSImage(imgSpec) {
                    standingSprites[posKey] = makeStandingLayer(posKey: posKey, rawPath: imgSpec, image: img)
                    rebuildSpriteList()
                }
            }

        case "cl":
            let posKey = args.first?.lowercased() ?? "a"
            if posKey == "a" {
                standingSprites.removeAll()
            } else {
                standingSprites.removeValue(forKey: posKey)
            }
            rebuildSpriteList()

        case "lsp", "lsph":
            if args.count >= 4 {
                let slot = evalInt(args[0])
                let imgSpec = evalString(args[1])
                let x = CGFloat(evalInt(args[2]))
                let y = CGFloat(evalInt(args[3]))
                let alpha = args.count >= 5 ? Double(evalInt(args[4])) / 255.0 : 1.0
                let visible = (cmd == "lsp")
                let img = loadONSImage(imgSpec)
                numberedSprites[slot] = VNSpriteLayer(
                    id: "ons_sp_\(slot)",
                    imagePath: imgSpec,
                    image: img,
                    alignment: .custom,
                    x: x,
                    y: y,
                    opacity: max(0, min(1, alpha)),
                    visible: visible,
                    zIndex: Double(1000 - slot)
                )
                rebuildSpriteList()
            }

        case "lsp2", "lsph2", "lsp2add", "lsph2add":
            if args.count >= 7 {
                let slot = evalInt(args[0])
                let imgSpec = evalString(args[1])
                let cx = CGFloat(evalInt(args[2]))
                let cy = CGFloat(evalInt(args[3]))
                let sx = CGFloat(evalInt(args[4])) / 100.0
                let sy = CGFloat(evalInt(args[5])) / 100.0
                let angle = Double(evalInt(args[6]))
                let alpha = args.count >= 8 ? Double(evalInt(args[7])) / 255.0 : 1.0
                let visible = !cmd.hasPrefix("lsph")
                let img = loadONSImage(imgSpec)
                numberedSprites2[slot] = VNSpriteLayer(
                    id: "ons_sp2_\(slot)",
                    imagePath: imgSpec,
                    image: img,
                    alignment: .custom,
                    x: cx,
                    y: cy,
                    scaleX: sx,
                    scaleY: sy,
                    rotationDegrees: angle,
                    isCentered: true,
                    opacity: max(0, min(1, alpha)),
                    visible: visible,
                    zIndex: Double(2000 - slot)
                )
                rebuildSpriteList()
            }

        case "strsp", "strsph":
            if args.count >= 4 {
                let slot = evalInt(args[0])
                let text = evalString(args[1])
                let x = CGFloat(evalInt(args[2]))
                let y = CGFloat(evalInt(args[3]))
                let fontSize: CGFloat = args.count >= 7 ? CGFloat(max(12, evalInt(args[6]))) : 24
                let colorHex = args.last(where: { $0.contains("#") }).map(evalString) ?? "#FFFFFF"
                let img = VNImageLoader.makeTextImage(text: text, fontSize: fontSize, colorHex: colorHex)
                numberedSprites[slot] = VNSpriteLayer(
                    id: "ons_sp_\(slot)",
                    imagePath: ":s;\(text)",
                    image: img,
                    alignment: .custom,
                    x: x,
                    y: y,
                    opacity: 1.0,
                    visible: cmd == "strsp",
                    zIndex: Double(1000 - slot)
                )
                rebuildSpriteList()
            }

        case "vsp":
            if args.count >= 2 {
                let slot = evalInt(args[0])
                let vis = evalInt(args[1]) != 0
                if var sp = numberedSprites[slot] {
                    sp.visible = vis
                    numberedSprites[slot] = sp
                    rebuildSpriteList()
                }
            }

        case "vsp2":
            if args.count >= 2 {
                let slot = evalInt(args[0])
                let vis = evalInt(args[1]) != 0
                if var sp = numberedSprites2[slot] {
                    sp.visible = vis
                    numberedSprites2[slot] = sp
                    rebuildSpriteList()
                }
            }

        case "cell":
            if args.count >= 2 {
                let slot = evalInt(args[0])
                let cellIdx = evalInt(args[1])
                if var sp = numberedSprites[slot] {
                    sp.image = loadONSImage(sp.imagePath, cellIndex: cellIdx)
                    numberedSprites[slot] = sp
                    rebuildSpriteList()
                }
            }

        case "msp", "amsp":
            if args.count >= 3 {
                let slot = evalInt(args[0])
                let dx = CGFloat(evalInt(args[1]))
                let dy = CGFloat(evalInt(args[2]))
                if var sp = numberedSprites[slot] {
                    if cmd == "amsp" {
                        sp.x = dx
                        sp.y = dy
                    } else {
                        sp.x += dx
                        sp.y += dy
                    }
                    if args.count >= 4 {
                        sp.opacity = max(0, min(1, Double(evalInt(args[3])) / 255.0))
                    }
                    numberedSprites[slot] = sp
                    rebuildSpriteList()
                }
            }

        case "msp2", "amsp2":
            if args.count >= 6 {
                let slot = evalInt(args[0])
                let x = CGFloat(evalInt(args[1]))
                let y = CGFloat(evalInt(args[2]))
                let sx = CGFloat(evalInt(args[3])) / 100.0
                let sy = CGFloat(evalInt(args[4])) / 100.0
                let angle = Double(evalInt(args[5]))
                if var sp = numberedSprites2[slot] {
                    if cmd == "amsp2" {
                        sp.x = x; sp.y = y; sp.scaleX = sx; sp.scaleY = sy; sp.rotationDegrees = angle
                    } else {
                        sp.x += x; sp.y += y; sp.scaleX += sx; sp.scaleY += sy; sp.rotationDegrees += angle
                    }
                    if args.count >= 7 {
                        sp.opacity = max(0, min(1, Double(evalInt(args[6])) / 255.0))
                    }
                    numberedSprites2[slot] = sp
                    rebuildSpriteList()
                }
            }

        case "csp":
            let slot = args.first.map(evalInt) ?? -1
            if slot < 0 {
                numberedSprites.removeAll()
            } else {
                numberedSprites.removeValue(forKey: slot)
            }
            rebuildSpriteList()

        case "csp2":
            let slot = args.first.map(evalInt) ?? -1
            if slot < 0 {
                numberedSprites2.removeAll()
            } else {
                numberedSprites2.removeValue(forKey: slot)
            }
            rebuildSpriteList()

        case "allsphide":
            for k in numberedSprites.keys { numberedSprites[k]?.visible = false }
            rebuildSpriteList()

        case "allspresume":
            for k in numberedSprites.keys { numberedSprites[k]?.visible = true }
            rebuildSpriteList()

        case "allsp2hide":
            for k in numberedSprites2.keys { numberedSprites2[k]?.visible = false }
            rebuildSpriteList()

        case "allsp2resume":
            for k in numberedSprites2.keys { numberedSprites2[k]?.visible = true }
            rebuildSpriteList()

        case "print", "repaint":
            state.transitionToken += 1
            state.transitionDuration = 0.25

        case "monocro":
            if let arg = args.first {
                let v = evalString(arg).lowercased()
                state.monochromeTintHex = (v == "off") ? nil : v
            }

        case "nega":
            if let arg = args.first {
                state.isInvertedColors = evalInt(arg) != 0
            }

        case "quake", "quakex", "quakey":
            let amp = args.first.map { CGFloat(evalInt($0)) } ?? 8
            state.quakeMagnitude = max(4, min(28, amp))
            state.quakeToken += 1

        case "erasetextwindow", "textoff":
            state.isDialogueVisible = false

        case "texton":
            state.isDialogueVisible = true

        case "textclear":
            state.fullDialogueText = ""
            state.speakerName = ""

        case "br":
            state.fullDialogueText += "\n"

        case "click":
            state.isWaitingForClick = true

        case "bgm", "mp3", "mp3loop", "ogg", "oggloop":
            if let arg = args.first {
                let path = evalString(arg)
                state.currentBGM = path
                audio.playBGM(from: vfs, path: path, loop: cmd != "mp3" && cmd != "ogg")
            }

        case "bgmstop", "stop", "mp3fadeout", "bgmfadeout":
            let fadeSec = ((cmd == "mp3fadeout" || cmd == "bgmfadeout") && !args.isEmpty) ? Double(evalInt(args[0])) / 1000.0 : 0
            state.currentBGM = nil
            audio.stopBGM(fadeOutDuration: fadeSec)
            if cmd == "stop" { audio.stopSE() }

        case "dwave", "dwaveloop":
            if args.count >= 2 {
                let ch = evalInt(args[0])
                let path = evalString(args[1])
                if ch == 0 { currentVoicePath = path }
                audio.playSE(from: vfs, path: path, channel: ch, loop: cmd == "dwaveloop")
            }

        case "dwavestop":
            let ch = args.first.map(evalInt)
            audio.stopSE(channel: ch)

        case "wave", "waveloop":
            if let arg = args.first {
                let path = evalString(arg)
                currentVoicePath = path
                audio.playSE(from: vfs, path: path, channel: 0, loop: cmd == "waveloop")
            }

        case "wavestop":
            audio.stopSE(channel: 0)

        case "select", "selgosub", "selnum":
            executeSelect(args, mode: cmd)

        case "csel":
            cselOptions.removeAll()
            var idx = 0
            while idx + 1 < args.count {
                cselOptions.append(VNChoiceOption(
                    text: evalString(args[idx]),
                    targetLabel: args[idx + 1],
                    payloadIndex: cselOptions.count
                ))
                idx += 2
            }
            if !cselOptions.isEmpty {
                state.choices = cselOptions
                state.isWaitingForChoice = true
            }

        case "btndef":
            state.hotspots.removeAll()
            for key in numberedSprites.keys { numberedSprites[key]?.buttonID = nil }
            rebuildSpriteList()
            if let pathArg = args.first {
                let val = evalString(pathArg)
                if val.lowercased() == "clear" || val.isEmpty {
                    btndefImage = nil
                    btndefPath = ""
                } else {
                    btndefPath = val
                    btndefImage = loadONSImage(val)
                }
            } else {
                btndefImage = nil
                btndefPath = ""
            }

        case "btnclear", "bclear":
            state.hotspots.removeAll()
            for key in numberedSprites.keys { numberedSprites[key]?.buttonID = nil }
            for key in numberedSprites2.keys { numberedSprites2[key]?.buttonID = nil }
            rebuildSpriteList()

        case "btn":
            if args.count >= 5 {
                let btnID = evalInt(args[0])
                let x = CGFloat(evalInt(args[1]))
                let y = CGFloat(evalInt(args[2]))
                let w = CGFloat(max(24, evalInt(args[3])))
                let h = CGFloat(max(24, evalInt(args[4])))
                let srcX = args.count >= 6 ? CGFloat(evalInt(args[5])) : 0
                let srcY = args.count >= 7 ? CGFloat(evalInt(args[6])) : 0

                var croppedImg: UIImage?
                if let sheet = btndefImage {
                    croppedImg = VNImageLoader.cropImage(sheet, rect: CGRect(x: srcX, y: srcY, width: w, height: h))
                }
                state.hotspots.append(VNHotspotButton(
                    id: btnID,
                    rect: CGRect(x: x, y: y, width: w, height: h),
                    label: nil,
                    image: croppedImg,
                    targetLabel: nil,
                    targetStorage: nil
                ))
            }

        case "spbtn", "exbtn":
            if args.count >= 2 {
                let spSlot = evalInt(args[0])
                let btnID = evalInt(args[1])
                if var sp = numberedSprites[spSlot] {
                    sp.buttonID = btnID
                    numberedSprites[spSlot] = sp
                    rebuildSpriteList()
                } else if var sp2 = numberedSprites2[spSlot] {
                    sp2.buttonID = btnID
                    numberedSprites2[spSlot] = sp2
                    rebuildSpriteList()
                }
            }

        case "btnwait", "btnwait2", "textbtnwait":
            if let first = args.first, let varIdx = resolveVarIndex(first) {
                isBexecMode = false
                pendingButtonTargetVar = varIdx
                state.isWaitingForButton = true
            }

        case "bexec":
            isBexecMode = true
            pendingBexecStrVar = args.first.flatMap { resolveVarIndex($0) }
            pendingBexecNumVar = args.count >= 2 ? resolveVarIndex(args[1]) : nil
            state.isWaitingForButton = true

        case "reset":
            if let startLine = script.labels["start"] {
                pc = startLine + 1
                statementQueue.removeAll()
                dialogueQueue.removeAll()
                callStack.removeAll()
                subArgStack.removeAll()
            }

        case "end":
            state.isEnded = true
            state.statusMessage = "游戏已结束"
            audio.stopAll()

        default:
            if !Self.ignorableSystemCommands.contains(cmd) {
                unhandledCommands.insert(cmd)
            }
        }
    }

    // MARK: - Conditionals (`if` / `notif`)

    private func executeConditional(_ body: String, negated: Bool) {
        let (condResult, thenClause) = parseAndEvaluateConditions(body)
        let shouldRun = negated ? !condResult : condResult
        if shouldRun && !thenClause.isEmpty {
            var cleaned = thenClause.trimmingCharacters(in: .whitespaces)
            while cleaned.hasPrefix(":") {
                cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if !cleaned.isEmpty {
                let subStmts = ONScripterParser.splitStatements(cleaned)
                statementQueue.insert(contentsOf: subStmts, at: 0)
            }
        }
    }

    private func parseAndEvaluateConditions(_ input: String) -> (Bool, String) {
        var remaining = input.trimmingCharacters(in: .whitespaces)
        var overall = true

        while !remaining.isEmpty {
            let (clauseResult, afterClause) = evalSingleCondition(remaining)
            overall = overall && clauseResult
            let nextTrim = afterClause.trimmingCharacters(in: .whitespaces)
            if nextTrim.hasPrefix("&&") {
                remaining = String(nextTrim.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            } else if nextTrim.hasPrefix("&") {
                remaining = String(nextTrim.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                continue
            } else {
                return (overall, nextTrim)
            }
        }
        return (overall, "")
    }

    private func evalSingleCondition(_ body: String) -> (Bool, String) {
        let lower = body.lowercased()
        if lower.hasPrefix("fchk ") || lower.hasPrefix("fchk\t") {
            let after = String(body.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let (arg, rest) = splitFirstTokenOrQuoted(after)
            let path = evalString(arg)
            return (vfs.readFile(path) != nil, rest)
        }
        if lower.hasPrefix("lchk ") || lower.hasPrefix("lchk\t") {
            let after = String(body.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let (arg, rest) = splitFirstTokenOrQuoted(after)
            var name = arg.trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            return (script.labels[name.lowercased()] != nil, rest)
        }

        // Find comparison operator before the `then` clause
        let ops = ["==", "!=", "<>", ">=", "<=", "=", ">", "<"]
        var bestOp: String?
        var bestRange: Range<String.Index>?

        for op in ops {
            if let r = findUnquotedOperator(in: body, op: op) {
                if bestRange == nil || r.lowerBound < bestRange!.lowerBound {
                    bestRange = r
                    bestOp = op
                }
            }
        }

        guard let op = bestOp, let range = bestRange else {
            return (false, "")
        }

        let lhsRaw = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let afterOp = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        let (rhsRaw, rest) = splitFirstTokenOrQuoted(afterOp)

        let isTrue: Bool
        if lhsRaw.hasPrefix("$") || rhsRaw.hasPrefix("\"") || rhsRaw.hasPrefix("$") {
            let l = evalString(lhsRaw)
            let r = evalString(rhsRaw)
            switch op {
            case "==", "=": isTrue = (l == r)
            case "!=", "<>": isTrue = (l != r)
            case "<": isTrue = (l < r)
            case ">": isTrue = (l > r)
            case "<=": isTrue = (l <= r)
            case ">=": isTrue = (l >= r)
            default: isTrue = false
            }
        } else {
            let l = evalInt(lhsRaw)
            let r = evalInt(rhsRaw)
            switch op {
            case "==", "=": isTrue = (l == r)
            case "!=", "<>": isTrue = (l != r)
            case "<": isTrue = (l < r)
            case ">": isTrue = (l > r)
            case "<=": isTrue = (l <= r)
            case ">=": isTrue = (l >= r)
            default: isTrue = false
            }
        }
        return (isTrue, rest)
    }

    private func findUnquotedOperator(in text: String, op: String) -> Range<String.Index>? {
        var inQuotes = false
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\"" { inQuotes.toggle(); i = text.index(after: i); continue }
            if !inQuotes && text[i...].hasPrefix(op) {
                if (op == "<" || op == ">") && (text[i...].hasPrefix("<=") || text[i...].hasPrefix(">=") || text[i...].hasPrefix("<>")) {
                    i = text.index(i, offsetBy: 2)
                    continue
                }
                if op == "=" && text[i...].hasPrefix("==") {
                    i = text.index(i, offsetBy: 2)
                    continue
                }
                return i..<text.index(i, offsetBy: op.count)
            }
            i = text.index(after: i)
        }
        return nil
    }

    private func splitFirstTokenOrQuoted(_ text: String) -> (String, String) {
        if text.hasPrefix("\"") {
            if let endQuote = text.dropFirst().firstIndex(of: "\"") {
                let rhs = String(text[...endQuote])
                let rest = String(text[text.index(after: endQuote)...]).trimmingCharacters(in: .whitespaces)
                return (rhs, rest)
            }
        }
        if let delim = text.firstIndex(where: { $0.isWhitespace || $0 == ":" || $0 == "&" }) {
            let rhs = String(text[..<delim])
            let rest = String(text[delim...]).trimmingCharacters(in: .whitespaces)
            return (rhs, rest)
        }
        return (text, "")
    }

    private func recordTrace(_ line: String) {
        recentTrace.append(line)
        if recentTrace.count > 24 {
            recentTrace.removeFirst(recentTrace.count - 24)
        }
    }

    private func executeForLoop(_ rest: String) {
        let lower = rest.lowercased()
        guard let eqRange = rest.range(of: "="),
              let toRange = lower.range(of: " to ") else { return }
        let varToken = String(rest[..<eqRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard let varIdx = resolveVarIndex(varToken) else { return }

        let startStr = String(rest[eqRange.upperBound..<toRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        let afterTo = String(rest[toRange.upperBound...]).trimmingCharacters(in: .whitespaces)

        let endVal: Int
        let stepVal: Int
        if let stepRange = afterTo.lowercased().range(of: " step ") {
            endVal = evalInt(String(afterTo[..<stepRange.lowerBound]))
            stepVal = evalInt(String(afterTo[stepRange.upperBound...]))
        } else {
            endVal = evalInt(afterTo)
            stepVal = 1
        }

        numVars[varIdx] = evalInt(startStr)
        forStack.append(ForFrame(varIndex: varIdx, endValue: endVal, stepValue: stepVal, loopLine: pc))
    }

    private func executeSelect(_ args: [String], mode: String) {
        var options: [VNChoiceOption] = []
        if mode == "selnum" {
            guard args.count >= 2, let resVar = resolveVarIndex(args[0]) else { return }
            pendingSelectResultVar = resVar
            for i in 1..<args.count {
                options.append(VNChoiceOption(
                    text: evalString(args[i]),
                    targetLabel: "",
                    payloadIndex: i - 1
                ))
            }
        } else {
            isSelectGosubMode = (mode == "selgosub")
            var idx = 0
            while idx + 1 < args.count {
                let labelText = evalString(args[idx])
                let target = args[idx + 1]
                options.append(VNChoiceOption(
                    text: labelText,
                    targetLabel: target,
                    payloadIndex: options.count
                ))
                idx += 2
            }
        }

        if !options.isEmpty {
            state.choices = options
            state.isWaitingForChoice = true
        }
    }

    // MARK: - Media & Image Loading

    private func loadONSImage(_ rawSpec: String, cellIndex: Int = 0) -> UIImage? {
        let spec = ONScripterParser.parseImageSpec(rawSpec)
        switch spec.kind {
        case .colorRect(let w, let h, let hex):
            return VNImageLoader.makeSolidColorImage(width: w, height: h, hex: hex)
        case .textSprite(let text, let fontSize, let colorHex):
            return VNImageLoader.makeTextImage(text: text, fontSize: fontSize, colorHex: colorHex)
        case .file(let path, let alphaMode, let cellCount):
            if let img = VNImageLoader.loadImage(from: vfs, path: path, alphaMode: alphaMode, cellCount: cellCount, cellIndex: cellIndex) {
                return img
            }
            if !path.isEmpty && !missingAssets.contains(path) && missingAssets.count < 40 {
                missingAssets.append(path)
            }
            return nil
        }
    }

    private func applyBackground(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        state.transitionToken += 1
        state.transitionDuration = 0.30

        if lower == "black" || lower == "#000000" {
            state.backgroundPath = ""
            state.backgroundImage = nil
            state.backgroundColorHex = "#000000"
        } else if lower == "white" || lower == "#ffffff" {
            state.backgroundPath = ""
            state.backgroundImage = nil
            state.backgroundColorHex = "#FFFFFF"
        } else if lower.hasPrefix("#") && lower.count == 7 {
            state.backgroundPath = ""
            state.backgroundImage = nil
            state.backgroundColorHex = trimmed
        } else {
            state.backgroundPath = trimmed
            state.backgroundImage = loadONSImage(trimmed)
            state.backgroundColorHex = "#000000"
        }
    }

    private func makeStandingLayer(posKey: String, rawPath: String, image: UIImage) -> VNSpriteLayer {
        let alignment: VNLayerAlignment
        switch posKey {
        case "l": alignment = .left
        case "r": alignment = .right
        default: alignment = .center
        }
        return VNSpriteLayer(
            id: "ons_stand_\(posKey)",
            imagePath: rawPath,
            image: image,
            alignment: alignment,
            x: 0,
            y: 0,
            opacity: 1.0,
            visible: true,
            zIndex: posKey == "c" ? 50 : 40
        )
    }

    private func rebuildSpriteList() {
        var combined: [VNSpriteLayer] = []
        combined.append(contentsOf: standingSprites.values)
        combined.append(contentsOf: numberedSprites.values)
        combined.append(contentsOf: numberedSprites2.values)
        combined.sort { $0.zIndex < $1.zIndex }
        state.sprites = combined
    }

    private func jumpToLabel(_ rawTarget: String) {
        var name = rawTarget.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("*") { name.removeFirst() }
        name = name.lowercased()
        if let targetLine = script.labels[name] {
            pc = targetLine + 1
            currentLabelName = "*\(name)"
            statementQueue.removeAll()
        }
    }

    private func resolveVarIndex(_ token: String) -> Int? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("%") || trimmed.hasPrefix("$") else { return nil }
        let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        if let num = Int(body) { return num }
        if let aliased = numAliases[body.lowercased()] { return aliased }
        if body.hasPrefix("%"), let nested = resolveVarIndex(body) {
            return numVars[nested] ?? 0
        }
        return nil
    }

    private func assignVar(target: String, rawValue: String) {
        let t = target.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("$"), let idx = resolveVarIndex(t) {
            strVars[idx] = evalString(rawValue)
        } else if t.hasPrefix("%"), let idx = resolveVarIndex(t) {
            numVars[idx] = evalInt(rawValue)
        }
    }

    private func evalInt(_ expr: String) -> Int {
        let t = expr.trimmingCharacters(in: .whitespaces)
        if let direct = Int(t) { return direct }
        if t.hasPrefix("%"), let idx = resolveVarIndex(t) {
            return numVars[idx] ?? 0
        }
        if let aliased = numAliases[t.lowercased()] {
            return aliased
        }
        for op in ["+", "-", "*", "/"] {
            if let range = t.range(of: op, options: .backwards), range.lowerBound != t.startIndex {
                let l = evalInt(String(t[..<range.lowerBound]))
                let r = evalInt(String(t[range.upperBound...]))
                switch op {
                case "+": return l + r
                case "-": return l - r
                case "*": return l * r
                case "/": return r == 0 ? 0 : l / r
                default: break
                }
            }
        }
        return 0
    }

    /// Evaluate string expressions including `+` concatenation (e.g. `":a;bg/" + $10 + ".png"`), `stralias`, and `$var`.
    private func evalString(_ expr: String) -> String {
        let t = expr.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "" }

        // Split by top-level `+` outside quotes
        let parts = splitStringConcat(t)
        if parts.count > 1 {
            return parts.map { evalSingleStringAtom($0) }.joined()
        }
        return evalSingleStringAtom(t)
    }

    private func splitStringConcat(_ expr: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var inQuotes = false
        for ch in expr {
            if ch == "\"" {
                inQuotes.toggle()
                cur.append(ch)
            } else if !inQuotes && ch == "+" {
                parts.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        let tail = cur.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    private func evalSingleStringAtom(_ atom: String) -> String {
        let t = atom.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2 {
            return String(t.dropFirst().dropLast())
        }
        if t.hasPrefix("$"), let idx = resolveVarIndex(t) {
            return strVars[idx] ?? ""
        }
        if t.hasPrefix("%"), let idx = resolveVarIndex(t) {
            return String(numVars[idx] ?? 0)
        }
        if let aliased = strAliases[t.lowercased()] {
            return aliased
        }
        return t
    }

    private func emitState() {
        onStateChanged?(state)
    }

    private static let ignorableSystemCommands: Set<String> = [
        "setwindow", "setwindow2", "setwindow3", "windowback", "effect", "wait",
        "delay", "rmenu", "menusetwindow", "savenumber", "globalon", "labellog",
        "filelog", "kidokuskip", "clickstr", "linepage", "transmode", "humanz",
        "locate", "savegame", "loadgame", "savetime", "lookbackbutton", "lookbackcolor",
        "rubyon", "rubyoff", "automode", "autoclick", "menu_automode", "nsa", "ns2", "ns3",
        "saveon", "saveoff", "savename", "menuselectcolor", "menuselectvoice", "selectcolor",
        "selectvoice", "lookbackvoice", "windoweffect", "effectblank", "effectcut",
        "effectskip", "defaultfont", "defaultspeed", "textspeed", "underline", "indent",
        "pretextgosub", "textgosub", "loadgosub", "savefileexist", "setcursor", "abssetcursor",
        "autoclick", "exbtn_d", "btntime", "btntime2", "bdef", "blt", "ofscpy", "flushout",
        "getscreenshot", "savescreenshot", "bgmvol", "mp3vol", "sevol", "voicevol", "chvol",
        "luasub", "systemcall", "intlimit", "dim", "movl", "mov3", "mov4", "mov5", "mov6",
        "mov7", "mov8", "mov9", "mov10", "waittimer", "bar", "barclear", "prnum", "prnumclear"
    ]

    private static let knownCommands: Set<String> = ignorableSystemCommands.union([
        "game", "nsadir", "numalias", "stralias", "defsub", "getparam", "caption", "goto", "gosub",
        "return", "jumpb", "jumpf", "tablegoto", "skip", "mov", "add", "sub", "mul", "div", "mod",
        "inc", "dec", "rnd", "rnd2", "cmp", "len", "mid", "itoa", "itoa2", "atoi", "resettimer",
        "gettimer", "getversion", "ispage", "isskip", "for", "next", "break", "if", "notif",
        "bg", "ld", "cl", "lsp", "lsph", "lsp2", "lsph2", "lsp2add", "lsph2add", "strsp", "strsph",
        "vsp", "vsp2", "cell", "msp", "amsp", "msp2", "amsp2", "csp", "csp2",
        "allsphide", "allspresume", "allsp2hide", "allsp2resume",
        "print", "repaint", "monocro", "nega", "quake", "quakex", "quakey",
        "erasetextwindow", "textoff", "texton", "textclear", "br", "click",
        "bgm", "mp3", "mp3loop", "ogg", "oggloop", "mp3fadeout", "bgmfadeout", "bgmstop", "stop",
        "dwave", "dwaveloop", "dwavestop", "wave", "waveloop", "wavestop",
        "select", "selgosub", "selnum", "csel", "btndef", "btnclear", "bclear", "btn", "spbtn", "exbtn",
        "btnwait", "btnwait2", "textbtnwait", "bexec", "reset", "end"
    ])
}
