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

    private var script = ONScripterScript(lines: [], labels: [:])
    private var pc: Int = 0
    private var statementQueue: [String] = []
    private var callStack: [Int] = []
    private var forStack: [ForFrame] = []

    private var numVars: [Int: Int] = [:]
    private var strVars: [Int: String] = [:]
    private var numAliases: [String: Int] = [:]
    private var strAliases: [String: String] = [:]
    private var customSubs: Set<String> = []
    private var lastSubArgs: [String] = []

    private var standingSprites: [String: VNSpriteLayer] = [:] // "l", "c", "r"
    private var numberedSprites: [Int: VNSpriteLayer] = [:]
    private var pendingButtonTargetVar: Int?
    private var isSelectGosubMode: Bool = false
    private var pendingSelectResultVar: Int?
    private var clearTextOnNextClick: Bool = false
    private var isRunningDefine: Bool = false
    private var currentVoicePath: String?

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

        // Execute *define block first if present
        if let defineLine = script.labels["define"] {
            isRunningDefine = true
            pc = defineLine + 1
            runLoop(maxSteps: 8000)
            isRunningDefine = false
        }

        if let startLine = script.labels["start"] {
            pc = startLine + 1
        } else {
            pc = 0
        }
        statementQueue.removeAll()
        runLoop()
        emitState()
    }

    func advance() {
        if state.isEnded || state.isWaitingForChoice || state.isWaitingForButton {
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
        }
        jumpToLabel(option.targetLabel)
        runLoop()
        emitState()
    }

    func triggerButton(id: Int, targetLabel: String?, targetStorage: String?) {
        guard state.isWaitingForButton else { return }
        state.isWaitingForButton = false
        if let varIdx = pendingButtonTargetVar {
            numVars[varIdx] = id
            pendingButtonTargetVar = nil
        }
        state.hotspots = []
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
        pc = snap.pc
        callStack = snap.callStack
        forStack = snap.forStack
        numVars = Dictionary(uniqueKeysWithValues: snap.numVars.compactMap { k, v in Int(k).map { ($0, v) } })
        strVars = Dictionary(uniqueKeysWithValues: snap.strVars.compactMap { k, v in Int(k).map { ($0, v) } })

        state.backgroundPath = snap.backgroundPath
        state.backgroundColorHex = snap.backgroundColorHex
        if !snap.backgroundPath.isEmpty {
            let parsed = ONScripterParser.parseImageTag(snap.backgroundPath)
            state.backgroundImage = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode)
        } else {
            state.backgroundImage = nil
        }

        standingSprites.removeAll()
        for (posKey, rawPath) in snap.standingPaths {
            let parsed = ONScripterParser.parseImageTag(rawPath)
            if let img = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode) {
                standingSprites[posKey] = makeStandingLayer(posKey: posKey, rawPath: rawPath, image: img)
            }
        }

        numberedSprites.removeAll()
        for sp in snap.spriteSnapshots {
            let parsed = ONScripterParser.parseImageTag(sp.imagePath)
            let img = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode)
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
        callStack.removeAll()
        forStack.removeAll()
        numVars.removeAll()
        strVars.removeAll()
        numAliases.removeAll()
        strAliases.removeAll()
        customSubs.removeAll()
        standingSprites.removeAll()
        numberedSprites.removeAll()
        clearTextOnNextClick = false
        state = VNSceneState(virtualWidth: 800, virtualHeight: 600)
    }

    private func runLoop(maxSteps: Int = 4000) {
        var steps = 0
        while steps < maxSteps {
            steps += 1
            if state.isWaitingForClick || state.isWaitingForChoice || state.isWaitingForButton || state.isEnded {
                break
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

            // Label line
            if trimmed.hasPrefix("*") {
                if isRunningDefine {
                    let lbl = trimmed.dropFirst().prefix(while: { !$0.isWhitespace }).lowercased()
                    if lbl == "start" {
                        break
                    }
                }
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

            // Check if this line is dialogue text vs command
            if isDialogueLine(trimmed) {
                processDialogueLine(trimmed)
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
        if first == "`" || first == "^" || first == "「" || first == "『" || first == "【" || first == "（" {
            return true
        }
        // Non-ASCII leading character (Chinese / Japanese text) is always dialogue in ONScripter
        if !first.isASCII {
            return true
        }
        // Check if leading identifier is a known command or custom defsub
        let token = trimmed.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" }).lowercased()
        if token.isEmpty { return true }
        if customSubs.contains(token) || Self.knownCommands.contains(token) {
            return false
        }
        return false
    }

    private func processDialogueLine(_ raw: String) {
        var text = raw
        if text.hasPrefix("`") { text.removeFirst() }

        var waitForClick = false
        var clearAfter = false
        var noNewline = false

        if text.hasSuffix("\\") {
            text.removeLast()
            waitForClick = true
            clearAfter = true
        } else if text.hasSuffix("@") {
            text.removeLast()
            waitForClick = true
        } else if text.hasSuffix("/") {
            text.removeLast()
            noNewline = true
        } else {
            // Standard ONScripter line breaks wait at page end or continue
            waitForClick = true
            clearAfter = true
        }

        // Strip inline ONScripter formatting escapes like !w500, !d500, !s20, _
        text = cleanDialogueText(text)
        let (detectedSpeaker, cleanedBody) = extractSpeaker(from: text)
        if !detectedSpeaker.isEmpty {
            state.speakerName = detectedSpeaker
        }

        if !cleanedBody.isEmpty {
            if state.fullDialogueText.isEmpty {
                state.fullDialogueText = cleanedBody
            } else {
                state.fullDialogueText += (noNewline ? "" : "\n") + cleanedBody
            }
            state.isDialogueVisible = true
            state.backlog.append(VNBacklogEntry(
                speaker: state.speakerName,
                text: cleanedBody,
                voiceFile: currentVoicePath
            ))
            currentVoicePath = nil
        }

        if waitForClick {
            state.isWaitingForClick = true
            clearTextOnNextClick = clearAfter
        }
    }

    private func cleanDialogueText(_ input: String) -> String {
        var result = input
        // Interpolate $str and %num inside dialogue when preceded by explicit syntax
        let pattern = #"![wds]\d+"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        result = result.replacingOccurrences(of: "_", with: "")
        return result.trimmingCharacters(in: .whitespaces)
    }

    private func extractSpeaker(from text: String) -> (String, String) {
        if text.hasPrefix("【"), let end = text.firstIndex(of: "】") {
            let speaker = String(text[text.index(after: text.startIndex)..<end])
            let body = String(text[text.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            return (speaker, body.isEmpty ? text : body)
        }
        return ("", text)
    }

    private func executeStatement(_ stmt: String) {
        let trimmed = stmt.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        // Split command keyword and rest
        let cmdEnd = trimmed.firstIndex(where: { $0.isWhitespace || $0 == "," }) ?? trimmed.endIndex
        let cmd = String(trimmed[..<cmdEnd]).lowercased()
        let rest = String(trimmed[cmdEnd...]).trimmingCharacters(in: .whitespaces)

        // Handle inline conditionals: if <cond> <then_stmt> / notif <cond> <then_stmt>
        if cmd == "if" || cmd == "notif" {
            executeConditional(rest, negated: cmd == "notif")
            return
        }

        // Handle custom defsub invocation
        if customSubs.contains(cmd) {
            lastSubArgs = ONScripterParser.splitArgs(rest)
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
            for (idx, target) in args.enumerated() where idx < lastSubArgs.count {
                assignVar(target: target, rawValue: lastSubArgs[idx])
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
                jumpToLabel(target)
            }

        case "return":
            if let returnPC = callStack.popLast() {
                pc = returnPC
                if let overrideTarget = args.first, overrideTarget.hasPrefix("*") {
                    jumpToLabel(overrideTarget)
                }
            }

        case "skip":
            if let delta = args.first {
                pc = max(0, pc + evalInt(delta) - 1)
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

        case "itoa", "itoa2":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                strVars[idx] = String(evalInt(args[1]))
            }

        case "atoi":
            if args.count >= 2, let idx = resolveVarIndex(args[0]) {
                numVars[idx] = Int(evalString(args[1])) ?? 0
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
                let parsed = ONScripterParser.parseImageTag(imgSpec)
                if let img = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode) {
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

        case "lsp", "lsph", "lsp2", "lsph2":
            if args.count >= 4 {
                let slot = evalInt(args[0])
                let imgSpec = evalString(args[1])
                let x = CGFloat(evalInt(args[2]))
                let y = CGFloat(evalInt(args[3]))
                let alpha = args.count >= 5 ? Double(evalInt(args[4])) / 255.0 : 1.0
                let visible = !cmd.hasPrefix("lsph")
                let parsed = ONScripterParser.parseImageTag(imgSpec)
                let img = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode)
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

        case "csp":
            let slot = args.first.map(evalInt) ?? -1
            if slot < 0 {
                numberedSprites.removeAll()
            } else {
                numberedSprites.removeValue(forKey: slot)
            }
            rebuildSpriteList()

        case "print":
            state.transitionToken += 1
            state.transitionDuration = 0.30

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

        case "br":
            state.fullDialogueText += "\n"

        case "click":
            state.isWaitingForClick = true

        case "bgm", "mp3", "mp3loop":
            if let arg = args.first {
                let path = evalString(arg)
                state.currentBGM = path
                audio.playBGM(from: vfs, path: path, loop: cmd != "mp3")
            }

        case "bgmstop", "stop", "mp3fadeout":
            let fadeSec = (cmd == "mp3fadeout" && !args.isEmpty) ? Double(evalInt(args[0])) / 1000.0 : 0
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

        case "btndef", "btnclear":
            state.hotspots.removeAll()
            for key in numberedSprites.keys {
                numberedSprites[key]?.buttonID = nil
            }
            rebuildSpriteList()

        case "btn":
            if args.count >= 5 {
                let btnID = evalInt(args[0])
                let rect = CGRect(
                    x: CGFloat(evalInt(args[1])),
                    y: CGFloat(evalInt(args[2])),
                    width: CGFloat(max(24, evalInt(args[3]))),
                    height: CGFloat(max(24, evalInt(args[4])))
                )
                state.hotspots.append(VNHotspotButton(id: btnID, rect: rect, label: nil, targetLabel: nil, targetStorage: nil))
            }

        case "spbtn", "exbtn":
            if args.count >= 2 {
                let spSlot = evalInt(args[0])
                let btnID = evalInt(args[1])
                if var sp = numberedSprites[spSlot] {
                    sp.buttonID = btnID
                    numberedSprites[spSlot] = sp
                    rebuildSpriteList()
                }
            }

        case "btnwait", "btnwait2", "textbtnwait":
            if let first = args.first, let varIdx = resolveVarIndex(first) {
                pendingButtonTargetVar = varIdx
                state.isWaitingForButton = true
            }

        case "reset":
            if let startLine = script.labels["start"] {
                pc = startLine + 1
                statementQueue.removeAll()
                callStack.removeAll()
            }

        case "end":
            state.isEnded = true
            state.statusMessage = "游戏已结束"
            audio.stopAll()

        default:
            // Gracefully skip non-essential visual/system directives (setwindow, effect, wait, delay, etc.)
            break
        }
    }

    private func executeConditional(_ body: String, negated: Bool) {
        // Parse: <lhs> <op> <rhs> <then-statement>
        let ops = ["==", "!=", "<>", ">=", "<=", "=", ">", "<"]
        var matchedOp: String?
        var opRange: Range<String.Index>?

        for op in ops {
            if let range = body.range(of: op) {
                matchedOp = op
                opRange = range
                break
            }
        }

        guard let op = matchedOp, let range = opRange else {
            return
        }

        let lhsRaw = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let afterOp = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)

        // Split rhs value from trailing command
        let (rhsRaw, thenClause) = splitRhsAndThen(afterOp)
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

        let shouldRun = negated ? !isTrue : isTrue
        if shouldRun && !thenClause.isEmpty {
            let subStmts = ONScripterParser.splitStatements(thenClause)
            statementQueue.insert(contentsOf: subStmts, at: 0)
        }
    }

    private func splitRhsAndThen(_ text: String) -> (String, String) {
        if text.hasPrefix("\"") {
            if let endQuote = text.dropFirst().firstIndex(of: "\"") {
                let rhs = String(text[...endQuote])
                let rest = String(text[text.index(after: endQuote)...]).trimmingCharacters(in: .whitespaces)
                return (rhs, rest)
            }
        }
        if let space = text.firstIndex(where: { $0.isWhitespace }) {
            let rhs = String(text[..<space])
            let rest = String(text[space...]).trimmingCharacters(in: .whitespaces)
            return (rhs, rest)
        }
        return (text, "")
    }

    private func executeForLoop(_ rest: String) {
        // Syntax: for %var = start to end [step s]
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

    private func applyBackground(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        state.transitionToken += 1
        state.transitionDuration = 0.35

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
            let parsed = ONScripterParser.parseImageTag(trimmed)
            state.backgroundPath = trimmed
            state.backgroundImage = VNImageLoader.loadImage(from: vfs, path: parsed.path, alphaMode: parsed.alphaMode)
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
        combined.sort { $0.zIndex < $1.zIndex }
        state.sprites = combined
    }

    private func jumpToLabel(_ rawTarget: String) {
        var name = rawTarget.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("*") { name.removeFirst() }
        name = name.lowercased()
        if let targetLine = script.labels[name] {
            pc = targetLine + 1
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
        // Simple binary arithmetic evaluation (+, -, *, /)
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

    private func evalString(_ expr: String) -> String {
        let t = expr.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2 {
            return String(t.dropFirst().dropLast())
        }
        if t.hasPrefix("$"), let idx = resolveVarIndex(t) {
            return strVars[idx] ?? ""
        }
        if let aliased = strAliases[t.lowercased()] {
            return aliased
        }
        return t
    }

    private func emitState() {
        onStateChanged?(state)
    }

    private static let knownCommands: Set<String> = [
        "game", "numalias", "stralias", "defsub", "getparam", "caption", "goto", "gosub",
        "return", "skip", "mov", "add", "sub", "mul", "div", "mod", "inc", "dec", "rnd",
        "rnd2", "cmp", "itoa", "itoa2", "atoi", "for", "next", "break", "if", "notif",
        "bg", "ld", "cl", "lsp", "lsph", "lsp2", "lsph2", "vsp", "msp", "amsp", "csp",
        "print", "monocro", "nega", "quake", "quakex", "quakey", "erasetextwindow",
        "textoff", "texton", "br", "click", "bgm", "mp3", "mp3loop", "mp3fadeout",
        "bgmstop", "stop", "dwave", "dwaveloop", "dwavestop", "wave", "waveloop",
        "wavestop", "select", "selgosub", "selnum", "btndef", "btnclear", "btn",
        "spbtn", "exbtn", "btnwait", "btnwait2", "textbtnwait", "reset", "end",
        "setwindow", "setwindow2", "setwindow3", "windowback", "effect", "wait",
        "delay", "rmenu", "menusetwindow", "savenumber", "globalon", "labellog",
        "filelog", "kidokuskip", "clickstr", "linepage", "transmode", "humanz",
        "locate", "textclear", "savegame", "loadgame", "savetime", "lookbackbutton",
        "lookbackcolor", "rubyon", "rubyoff", "automode", "autoclick", "menu_automode"
    ]
}
