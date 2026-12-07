import SwiftUI
import UIKit

@MainActor
final class VNPlayerViewModel: ObservableObject {
    @Published var sceneState = VNSceneState()
    @Published var visibleCharCount: Int = 0
    @Published var isAutoPlaying: Bool = false
    @Published var isSkipping: Bool = false
    @Published var isUIHidden: Bool = false
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var shakeOffset: CGFloat = 0

    let game: VNGame
    let gameRoot: URL
    private var runtime: VNRuntimeEngine?
    private var typewriterTask: Task<Void, Never>?
    private var autoSkipTask: Task<Void, Never>?
    private var lastText: String = ""
    private var sessionStart = Date()

    var displayedDialogueText: String {
        let full = sceneState.fullDialogueText
        if visibleCharCount >= full.count { return full }
        return String(full.prefix(max(0, visibleCharCount)))
    }

    var isLineFullyRevealed: Bool {
        visibleCharCount >= sceneState.fullDialogueText.count
    }

    init(game: VNGame, gameRoot: URL) {
        self.game = game
        self.gameRoot = gameRoot
    }

    func launch(settings: VNSettings) {
        sessionStart = Date()
        guard game.engine != .webVN else { return }

        let engine: VNRuntimeEngine
        switch game.engine {
        case .onscripter:
            engine = ONScripterRuntime(gameRoot: gameRoot, encoding: game.encoding)
        case .kirikiri:
            engine = KiriKiriRuntime(gameRoot: gameRoot, encoding: game.encoding)
        case .webVN:
            return
        }

        engine.updateAudioVolumes(bgm: settings.bgmVolume, se: settings.seVolume)
        engine.onStateChanged = { [weak self] newState in
            self?.handleStateUpdate(newState, settings: settings)
        }
        runtime = engine

        do {
            try engine.start()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func handleTap(settings: VNSettings) {
        if isUIHidden {
            isUIHidden = false
            return
        }
        if isSkipping {
            isSkipping = false
            autoSkipTask?.cancel()
            return
        }
        if !isLineFullyRevealed {
            typewriterTask?.cancel()
            visibleCharCount = sceneState.fullDialogueText.count
            scheduleAutoPlayIfNeeded(settings: settings)
            return
        }
        runtime?.advance()
    }

    func selectChoice(_ option: VNChoiceOption) {
        isSkipping = false
        runtime?.selectChoice(option)
    }

    func triggerHotspot(_ button: VNHotspotButton) {
        isSkipping = false
        runtime?.triggerButton(id: button.id, targetLabel: button.targetLabel, targetStorage: button.targetStorage)
    }

    func triggerSpriteButton(_ sprite: VNSpriteLayer) {
        guard let btnID = sprite.buttonID else { return }
        isSkipping = false
        runtime?.triggerButton(id: btnID, targetLabel: sprite.buttonTargetLabel, targetStorage: sprite.buttonTargetStorage)
    }

    func toggleAutoPlay(settings: VNSettings) {
        isAutoPlaying.toggle()
        if isAutoPlaying {
            isSkipping = false
            scheduleAutoPlayIfNeeded(settings: settings)
            showToast("自动播放已开启")
        } else {
            autoSkipTask?.cancel()
            showToast("自动播放已关闭")
        }
    }

    func toggleSkip(settings: VNSettings) {
        isSkipping.toggle()
        if isSkipping {
            isAutoPlaying = false
            startSkipLoop()
            showToast("快进已开启（点击屏幕停止）")
        } else {
            autoSkipTask?.cancel()
            showToast("快进已停止")
        }
    }

    func replayVoice(_ path: String) {
        runtime?.replayVoice(path)
    }

    func updateAudio(settings: VNSettings) {
        runtime?.updateAudioVolumes(bgm: settings.bgmVolume, se: settings.seVolume)
    }

    func diagnosticsText() -> String {
        runtime?.diagnosticsSummary() ?? "运行时未初始化"
    }

    func saveToSlot(_ slotIndex: Int, store: GameLibraryStore) {
        guard let snapshotData = runtime?.captureSnapshot() else {
            showToast("当前引擎不支持存档")
            return
        }
        let thumbData = sceneState.backgroundImage?.jpegData(compressionQuality: 0.35)
        let summary = sceneState.fullDialogueText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let slot = VNSaveSlot(
            slotIndex: slotIndex,
            savedAt: Date(),
            summaryText: summary.isEmpty ? (sceneState.chapterTitle.isEmpty ? "场景存档" : sceneState.chapterTitle) : String(summary.prefix(64)),
            speakerName: sceneState.speakerName,
            chapterTitle: sceneState.chapterTitle,
            engineRawValue: game.engine.rawValue,
            engineSnapshotData: snapshotData,
            thumbnailData: thumbData
        )
        store.writeSaveSlot(slot, for: game.id)
        showToast(slotIndex == 0 ? "已快速存档" : String(format: "已保存至存档 %02d", slotIndex))
    }

    func loadFromSlot(_ slot: VNSaveSlot) {
        isAutoPlaying = false
        isSkipping = false
        autoSkipTask?.cancel()
        if runtime?.restoreSnapshot(slot.engineSnapshotData) == true {
            showToast("已读取 \(slot.slotTitle)")
        } else {
            showToast("读档失败，存档数据不兼容")
        }
    }

    func quickLoad(store: GameLibraryStore) {
        let slots = store.loadSaveSlots(for: game.id)
        if let qSlot = slots[0] {
            loadFromSlot(qSlot)
        } else {
            showToast("尚未创建快速存档")
        }
    }

    func shutdown(store: GameLibraryStore) -> Double {
        typewriterTask?.cancel()
        autoSkipTask?.cancel()
        runtime?.stop()
        let elapsed = Date().timeIntervalSince(sessionStart)
        store.recordPlaySession(gameID: game.id, durationSeconds: elapsed)
        return elapsed
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    // MARK: - Internal State Drivers

    private func handleStateUpdate(_ newState: VNSceneState, settings: VNSettings) {
        let oldQuake = sceneState.quakeToken
        sceneState = newState

        if newState.quakeToken != oldQuake {
            triggerShake(magnitude: newState.quakeMagnitude)
        }

        if newState.isWaitingForChoice || newState.isWaitingForButton || newState.isEnded {
            isSkipping = false
            autoSkipTask?.cancel()
        }

        if newState.fullDialogueText != lastText {
            lastText = newState.fullDialogueText
            startTypewriter(for: newState.fullDialogueText, settings: settings)
        }
    }

    private func startTypewriter(for text: String, settings: VNSettings) {
        typewriterTask?.cancel()
        let total = text.count
        if total == 0 || isSkipping || settings.textSpeedCPS >= 120 {
            visibleCharCount = total
            scheduleAutoPlayIfNeeded(settings: settings)
            return
        }

        visibleCharCount = 0
        let intervalNs = UInt64(1_000_000_000.0 / max(10.0, settings.textSpeedCPS))
        typewriterTask = Task {
            for count in 1...total {
                if Task.isCancelled { return }
                visibleCharCount = count
                try? await Task.sleep(nanoseconds: intervalNs)
            }
            if !Task.isCancelled {
                scheduleAutoPlayIfNeeded(settings: settings)
            }
        }
    }

    private func scheduleAutoPlayIfNeeded(settings: VNSettings) {
        guard isAutoPlaying,
              sceneState.isWaitingForClick,
              !sceneState.isWaitingForChoice,
              !sceneState.isWaitingForButton,
              !sceneState.isEnded else { return }

        autoSkipTask?.cancel()
        let delayNs = UInt64(max(0.5, settings.autoPlayDelay) * 1_000_000_000.0)
        autoSkipTask = Task {
            try? await Task.sleep(nanoseconds: delayNs)
            if !Task.isCancelled && isAutoPlaying {
                runtime?.advance()
            }
        }
    }

    private func startSkipLoop() {
        autoSkipTask?.cancel()
        autoSkipTask = Task {
            while !Task.isCancelled && isSkipping {
                if sceneState.isWaitingForChoice || sceneState.isWaitingForButton || sceneState.isEnded {
                    isSkipping = false
                    break
                }
                visibleCharCount = sceneState.fullDialogueText.count
                runtime?.advance()
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    private func triggerShake(magnitude: CGFloat) {
        let amp = max(4, min(20, magnitude))
        let offsets: [CGFloat] = [amp, -amp, amp * 0.65, -amp * 0.65, amp * 0.3, 0.0]
        Task {
            for offset in offsets {
                withAnimation(.linear(duration: 0.045)) {
                    shakeOffset = offset
                }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
        }
    }
}

struct VNPlayerContainerView: View {
    let game: VNGame
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    var body: some View {
        if let rootURL = store.resolveGameRootURL(for: game) {
            if game.engine == .webVN {
                WebVNPlayerScreen(game: game, gameRoot: rootURL, store: store, onExit: onExit)
            } else if game.engine == .onscripter && LuminaOnsYuriBridge.isAvailable() {
                OnsYuriPlayerScreen(game: game, gameRoot: rootURL, store: store, onExit: onExit)
            } else if game.engine == .kirikiri && LuminaKrkrBridge.isAvailable() {
                KiriKiriPlayerRouterView(game: game, gameRoot: rootURL, store: store, onExit: onExit)
            } else {
                NativeVNPlayerView(game: game, gameRoot: rootURL, store: store, onExit: onExit)
            }
        } else {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.yellow)
                    Text("找不到游戏目录")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Button("返回游戏库", action: onExit)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

private struct OnsYuriPlayerScreen: View {
    let game: VNGame
    let gameRoot: URL
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    @State private var sessionStart = Date()
    @State private var errorMessage: String?
    @State private var didLaunch = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let error = errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("游戏已停止")
                        .font(.headline)
                        .foregroundStyle(.white)
                    ScrollView {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.88))
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: 420, maxHeight: 160)
                    HStack(spacing: 12) {
                        Button("复制错误") {
                            UIPasteboard.general.string = error
                        }
                        .buttonStyle(.bordered)
                        Button("返回游戏库") {
                            finishAndExit()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LuminaTheme.accent)
                    }
                }
                .padding(22)
                .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(LuminaTheme.accent)
                    Text("正在启动 OnscripterYuri 引擎...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            guard !didLaunch else { return }
            didLaunch = true
            sessionStart = Date()
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
            AppDelegate.applyOrientation(store.settings.playerOrientation)

            // Wait briefly for rotation geometry to settle before SDL2 creates its Metal window
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                launchOnsYuri()
            }
        }
        .onDisappear {
            VirtualMouseOverlayManager.shared.hide()
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.resetToFlexibleOrientation()
        }
    }

    private func launchOnsYuri() {
        let saveDir = store.savesRootURL
            .appendingPathComponent("OnsYuri_\(game.id.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)

        let fallbackFonts = SystemFontHelper.resolveCJKFallbackFontPaths()
        let stretch = store.settings.stretchFullscreen
        let useVirtualMouse = store.settings.virtualMouseEnabled

        LuminaOnsYuriBridge.launchGame(
            atPath: gameRoot.path,
            saveDir: saveDir.path,
            fallbackFontPaths: fallbackFonts,
            encoding: game.encoding.rawValue,
            stretchFullscreen: stretch,
            onWindowReady: { sdlWindow in
                VirtualMouseOverlayManager.shared.attach(
                    to: sdlWindow,
                    engine: .onsYuri,
                    initialVirtualMouse: useVirtualMouse,
                    initialStretch: stretch,
                    onExitRequested: {
                        LuminaOnsYuriBridge.requestQuit()
                    }
                )
            },
            onExit: { err in
                VirtualMouseOverlayManager.shared.hide()
                let elapsed = Date().timeIntervalSince(sessionStart)
                store.recordPlaySession(gameID: game.id, durationSeconds: elapsed)
                if let err, !err.isEmpty {
                    errorMessage = err
                } else {
                    finishAndExit()
                }
            }
        )
    }

    private func finishAndExit() {
        VirtualMouseOverlayManager.shared.hide()
        UIApplication.shared.isIdleTimerDisabled = false
        AppDelegate.resetToFlexibleOrientation()
        onExit()
    }
}

private struct KiriKiriEntryResolver {
    struct Resolution {
        let useNativeKrkr: Bool
        let entryPath: String
    }

    static func resolve(game: VNGame, gameRoot: URL) -> Resolution {
        // Built-in Swift demo only has lightweight .ks scripts without startup.tjs
        if game.isBuiltinDemo {
            return Resolution(useNativeKrkr: false, entryPath: gameRoot.path)
        }

        let fm = FileManager.default
        let topItems = (try? fm.contentsOfDirectory(
            at: gameRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        // 1. Loose startup.tjs directly inside gameRoot
        if topItems.contains(where: { $0.lastPathComponent.lowercased() == "startup.tjs" }) {
            return Resolution(useNativeKrkr: true, entryPath: gameRoot.path)
        }

        // 2. Loose data/startup.tjs
        if let dataDir = topItems.first(where: { $0.lastPathComponent.lowercased() == "data" }) {
            if let dataItems = try? fm.contentsOfDirectory(atPath: dataDir.path),
               dataItems.contains(where: { $0.lowercased() == "startup.tjs" }) {
                return Resolution(useNativeKrkr: true, entryPath: dataDir.path)
            }
        }

        // 3. Scan top-level .xp3 archives (Kirikiroid2 convention: 启动游戏.xp3 / data.xp3 / patch*.xp3)
        let xp3Files = topItems.filter { $0.pathExtension.lowercased() == "xp3" }
        if !xp3Files.isEmpty {
            let prioritized = xp3Files.sorted { a, b in
                let sa = xp3PriorityScore(a.lastPathComponent)
                let sb = xp3PriorityScore(b.lastPathComponent)
                if sa != sb { return sa < sb }
                return a.lastPathComponent.localizedCaseInsensitiveCompare(b.lastPathComponent) == .orderedAscending
            }

            for url in prioritized {
                if let arc = XP3Archive(url: url) {
                    let hasStartup = arc.allNormalizedPaths.contains { path in
                        let lower = path.lowercased()
                        return lower == "startup.tjs" || lower.hasSuffix("/startup.tjs")
                    }
                    if hasStartup {
                        return Resolution(useNativeKrkr: true, entryPath: url.path)
                    }
                }
            }

            // Even if startup.tjs lives in a special/protected XP3 archive, pass best launcher archive to krkrsdl2
            if let best = prioritized.first {
                return Resolution(useNativeKrkr: true, entryPath: best.path)
            }
        }

        // 4. Pure loose .ks script directory without startup.tjs or .xp3 -> Swift KAG3 fallback
        return Resolution(useNativeKrkr: false, entryPath: gameRoot.path)
    }

    private static func xp3PriorityScore(_ filename: String) -> Int {
        let lower = filename.lowercased()
        if lower.contains("启动") || lower.contains("start") || lower.contains("boot") || lower.contains("launcher") {
            return 0
        }
        if lower == "data.xp3" {
            return 1
        }
        if lower.hasPrefix("patch") {
            return 2
        }
        if lower == "script.xp3" || lower == "scenario.xp3" || lower == "system.xp3" {
            return 3
        }
        return 10
    }
}

private struct KiriKiriPlayerRouterView: View {
    let game: VNGame
    let gameRoot: URL
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    private let resolution: KiriKiriEntryResolver.Resolution

    init(game: VNGame, gameRoot: URL, store: GameLibraryStore, onExit: @escaping () -> Void) {
        self.game = game
        self.gameRoot = gameRoot
        self.store = store
        self.onExit = onExit
        self.resolution = KiriKiriEntryResolver.resolve(game: game, gameRoot: gameRoot)
    }

    var body: some View {
        if resolution.useNativeKrkr {
            KrkrSDL2PlayerScreen(
                game: game,
                gameRoot: gameRoot,
                entryPath: resolution.entryPath,
                store: store,
                onExit: onExit
            )
        } else {
            NativeVNPlayerView(game: game, gameRoot: gameRoot, store: store, onExit: onExit)
        }
    }
}

private struct KrkrSDL2PlayerScreen: View {
    let game: VNGame
    let gameRoot: URL
    let entryPath: String
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    @State private var sessionStart = Date()
    @State private var errorMessage: String?
    @State private var didCheckPreviousSession = false
    @State private var isWindowReady = false
    @State private var interruptedStage: String?
    @State private var interruptedLog: String?
    @State private var pendingLaunch: DispatchWorkItem?

    private var saveDir: URL {
        store.savesRootURL.appendingPathComponent("KrkrSDL2_\(game.id.uuidString)", isDirectory: true)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let stage = interruptedStage {
                VStack(spacing: 14) {
                    Text("上次 KiriKiri 会话未正常结束")
                        .font(.headline)
                    ScrollView {
                        Text(interruptedLog.map { "最后记录：\(stage)\n\n--- 启动日志 ---\n\($0)" }
                             ?? "最后记录：\(stage)")
                            .font(.footnote)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: 520, maxHeight: 170)
                    HStack(spacing: 12) {
                        Button(interruptedLog == nil ? "复制阶段" : "复制诊断") {
                            UIPasteboard.general.string = interruptedLog.map {
                                "\(stage)\n\n--- 启动日志 ---\n\($0)"
                            } ?? stage
                        }
                        Button("返回游戏库") { finishAndExit() }
                        Button("重试") { scheduleLaunch() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(22)
                .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            } else if let error = errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("KiriKiri 游戏已停止")
                        .font(.headline)
                        .foregroundStyle(.white)
                    ScrollView {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.88))
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: 420, maxHeight: 160)
                    HStack(spacing: 12) {
                        Button("复制错误") {
                            UIPasteboard.general.string = error
                        }
                        .buttonStyle(.bordered)
                        Button("返回游戏库") {
                            finishAndExit()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LuminaTheme.accent)
                    }
                }
                .padding(22)
                .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            } else if !isWindowReady {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(LuminaTheme.accent)
                    Text("正在启动 KiriKiri2 / Z 原生引擎 (krkrsdl2)...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            guard !didCheckPreviousSession else { return }
            didCheckPreviousSession = true
            if let stage = LuminaKrkrBridge.interruptedLaunchStage(inSaveDir: saveDir.path) {
                interruptedStage = stage
                interruptedLog = LuminaKrkrBridge.interruptedLaunchLog(inSaveDir: saveDir.path)
            } else {
                scheduleLaunch()
            }
        }
        .onDisappear {
            pendingLaunch?.cancel()
            pendingLaunch = nil
            VirtualMouseOverlayManager.shared.hide()
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.resetToFlexibleOrientation()
        }
    }

    private func scheduleLaunch() {
        pendingLaunch?.cancel()
        interruptedStage = nil
        interruptedLog = nil
        isWindowReady = false
        sessionStart = Date()
        UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
        AppDelegate.applyOrientation(store.settings.playerOrientation)

        // Wait for rotation geometry before SDL creates a window.
        let launch = DispatchWorkItem {
            pendingLaunch = nil
            launchKrkrSDL2()
        }
        pendingLaunch = launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: launch)
    }

    private func launchKrkrSDL2() {
        do {
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        } catch {
            errorMessage = "无法准备 KiriKiri 存档目录：\(error.localizedDescription)"
            return
        }

        let fallbackFonts = SystemFontHelper.resolveCJKFallbackFontPaths()
        let stretch = store.settings.stretchFullscreen
        let useVirtualMouse = store.settings.virtualMouseEnabled

        LuminaKrkrBridge.launchGame(
            atPath: gameRoot.path,
            entryPath: entryPath,
            saveDir: saveDir.path,
            fallbackFontPaths: fallbackFonts,
            encoding: game.encoding.rawValue,
            stretchFullscreen: stretch,
            onWindowReady: { sdlWindow in
                isWindowReady = true
                VirtualMouseOverlayManager.shared.attach(
                    to: sdlWindow,
                    engine: .krkrSDL2,
                    initialVirtualMouse: useVirtualMouse,
                    initialStretch: stretch,
                    onExitRequested: {
                        LuminaKrkrBridge.requestQuit()
                    }
                )
            },
            onExit: { err in
                VirtualMouseOverlayManager.shared.hide()
                let elapsed = Date().timeIntervalSince(sessionStart)
                store.recordPlaySession(gameID: game.id, durationSeconds: elapsed)
                if let err, !err.isEmpty {
                    errorMessage = err
                } else {
                    finishAndExit()
                }
            }
        )
    }

    private func finishAndExit() {
        VirtualMouseOverlayManager.shared.hide()
        UIApplication.shared.isIdleTimerDisabled = false
        AppDelegate.resetToFlexibleOrientation()
        onExit()
    }
}

private struct WebVNPlayerScreen: View {
    let game: VNGame
    let gameRoot: URL
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    @State private var sessionStart = Date()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            WebVNContainerView(gameRoot: gameRoot)
                .ignoresSafeArea()

            HStack(spacing: 8) {
                Button {
                    AppDelegate.applyOrientation(
                        AppDelegate.orientationLock == .landscape ? .portrait : .landscape
                    )
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.6), in: Circle())
                }

                Button {
                    store.recordPlaySession(gameID: game.id, durationSeconds: Date().timeIntervalSince(sessionStart))
                    AppDelegate.resetToFlexibleOrientation()
                    onExit()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.6), in: Circle())
                }
            }
            .padding(14)
        }
        .statusBarHidden(true)
        .onAppear {
            sessionStart = Date()
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
            AppDelegate.applyOrientation(store.settings.playerOrientation)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.resetToFlexibleOrientation()
        }
    }
}

private struct NativeVNPlayerView: View {
    @StateObject private var vm: VNPlayerViewModel
    @ObservedObject var store: GameLibraryStore
    let onExit: () -> Void

    @State private var showBacklog = false
    @State private var showDiagnostics = false
    @State private var saveLoadMode: SaveLoadMode?
    @State private var showExitConfirm = false
    @State private var currentOrientation: VNOrientationPreference

    init(game: VNGame, gameRoot: URL, store: GameLibraryStore, onExit: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: VNPlayerViewModel(game: game, gameRoot: gameRoot))
        self.store = store
        self.onExit = onExit
        _currentOrientation = State(initialValue: store.settings.playerOrientation)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // Visual novel stage canvas (tap handling lives inside canvas BELOW interactive buttons)
                stageCanvas(containerSize: geo.size)
                    .offset(x: vm.shakeOffset)

                // Dialogue box + control bar
                if !vm.isUIHidden {
                    VStack(spacing: 0) {
                        topHeaderBar
                        Spacer(minLength: 0)
                        if vm.sceneState.isDialogueVisible && (!vm.sceneState.fullDialogueText.isEmpty || !vm.sceneState.speakerName.isEmpty) {
                            dialogueBox(width: geo.size.width)
                                .onTapGesture {
                                    vm.handleTap(settings: store.settings)
                                }
                        }
                        if store.settings.showControlBar {
                            VirtualControlBar(
                                isAutoPlaying: vm.isAutoPlaying,
                                isSkipping: vm.isSkipping,
                                onToggleAuto: { vm.toggleAutoPlay(settings: store.settings) },
                                onToggleSkip: { vm.toggleSkip(settings: store.settings) },
                                onHideUI: { vm.isUIHidden = true },
                                onOpenBacklog: { showBacklog = true },
                                onQuickSave: { vm.saveToSlot(0, store: store) },
                                onQuickLoad: { vm.quickLoad(store: store) },
                                onOpenSave: { saveLoadMode = .save },
                                onOpenLoad: { saveLoadMode = .load },
                                onRotate: toggleOrientation,
                                onOpenDiagnostics: { showDiagnostics = true },
                                onExit: { showExitConfirm = true }
                            )
                            .padding(.bottom, max(6, geo.safeAreaInsets.bottom))
                        }
                    }
                    .padding(.horizontal, max(12, geo.safeAreaInsets.leading))
                }

                // Choice overlay always sits above dialogue & canvas
                if vm.sceneState.isWaitingForChoice && !vm.sceneState.choices.isEmpty {
                    choicesOverlay
                }

                // Status / End banner
                if vm.sceneState.isEnded {
                    endOverlay
                }

                // Toast notification
                if let toast = vm.toastMessage {
                    VStack {
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.75), in: Capsule())
                            .padding(.top, 52)
                        Spacer()
                    }
                    .transition(.opacity)
                }

                // Error overlay
                if let error = vm.errorMessage {
                    errorOverlay(message: error)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
            AppDelegate.applyOrientation(currentOrientation)
            vm.launch(settings: store.settings)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            _ = vm.shutdown(store: store)
            AppDelegate.resetToFlexibleOrientation()
        }
        .sheet(isPresented: $showBacklog) {
            BacklogSheet(entries: vm.sceneState.backlog) { voiceFile in
                vm.replayVoice(voiceFile)
            }
        }
        .sheet(isPresented: $showDiagnostics) {
            NavigationStack {
                ZStack {
                    LuminaTheme.background.ignoresSafeArea()
                    ScrollView {
                        Text(vm.diagnosticsText())
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
                .navigationTitle("引擎运行诊断")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("复制") {
                            UIPasteboard.general.string = vm.diagnosticsText()
                            vm.showToast("诊断信息已复制")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { showDiagnostics = false }
                    }
                }
            }
        }
        .sheet(item: $saveLoadMode) { mode in
            SaveLoadSheet(
                mode: mode,
                gameID: vm.game.id,
                store: store,
                onSave: { slotIndex in
                    vm.saveToSlot(slotIndex, store: store)
                    saveLoadMode = nil
                },
                onLoad: { slot in
                    vm.loadFromSlot(slot)
                    saveLoadMode = nil
                }
            )
        }
        .confirmationDialog("确定返回游戏库吗？", isPresented: $showExitConfirm, titleVisibility: .visible) {
            Button("快速存档并退出") {
                vm.saveToSlot(0, store: store)
                onExit()
            }
            Button("直接退出", role: .destructive) {
                onExit()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func stageCanvas(containerSize: CGSize) -> some View {
        let aspect = max(0.5, vm.sceneState.virtualWidth / max(1, vm.sceneState.virtualHeight))
        let fittedWidth: CGFloat
        let fittedHeight: CGFloat
        if store.settings.stretchFullscreen {
            fittedWidth = containerSize.width
            fittedHeight = containerSize.height
        } else {
            fittedWidth = min(containerSize.width, containerSize.height * aspect)
            fittedHeight = fittedWidth / aspect
        }
        let scaleX = fittedWidth / max(1, vm.sceneState.virtualWidth)
        let scaleY = fittedHeight / max(1, vm.sceneState.virtualHeight)

        return ZStack(alignment: .topLeading) {
            // 1. Background color + image (non-interactive)
            Color(hex: vm.sceneState.backgroundColorHex)
                .frame(width: fittedWidth, height: fittedHeight)
                .allowsHitTesting(false)

            if let bg = vm.sceneState.backgroundImage {
                Image(uiImage: bg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: fittedWidth, height: fittedHeight)
                    .clipped()
                    .id(vm.sceneState.backgroundPath)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            // 2. Non-button passive sprites (never swallow button touches!)
            ForEach(vm.sceneState.sprites) { sprite in
                if sprite.visible && sprite.buttonID == nil, let img = sprite.image {
                    passiveSpriteView(
                        sprite: sprite,
                        image: img,
                        canvasSize: CGSize(width: fittedWidth, height: fittedHeight),
                        scaleX: scaleX,
                        scaleY: scaleY
                    )
                    .allowsHitTesting(false)
                }
            }

            // 3. Base tap catcher for advancing dialogue / LCLICK (BELOW all interactive buttons!)
            Color.clear
                .frame(width: fittedWidth, height: fittedHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.handleTap(settings: store.settings)
                }

            // 4. Interactive sprite buttons (spbtn / exbtn) using exact frame + .offset (NOT .position!)
            ForEach(vm.sceneState.sprites) { sprite in
                if sprite.visible && sprite.buttonID != nil, let img = sprite.image {
                    interactiveSpriteButton(
                        sprite: sprite,
                        image: img,
                        scaleX: scaleX,
                        scaleY: scaleY
                    )
                }
            }

            // 5. Explicit btn / [button] hotspots using exact frame + .offset (NOT .position!)
            if vm.sceneState.isWaitingForButton {
                ForEach(vm.sceneState.hotspots) { btn in
                    let w = max(24, btn.rect.width * scaleX)
                    let h = max(24, btn.rect.height * scaleY)
                    Button {
                        vm.triggerHotspot(btn)
                    } label: {
                        if let btnImg = btn.image {
                            Image(uiImage: btnImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: w, height: h)
                                .clipped()
                        } else {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(LuminaTheme.accent.opacity(0.65), lineWidth: 1.5)
                                .background(LuminaTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                .frame(width: w, height: h)
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .offset(x: btn.rect.minX * scaleX, y: btn.rect.minY * scaleY)
                }
            }
        }
        .frame(width: fittedWidth, height: fittedHeight, alignment: .topLeading)
        .clipped()
        .saturation(vm.sceneState.monochromeTintHex != nil ? 0 : 1)
        .colorInvertIf(vm.sceneState.isInvertedColors)
        .animation(.easeInOut(duration: vm.sceneState.transitionDuration), value: vm.sceneState.transitionToken)
    }

    @ViewBuilder
    private func passiveSpriteView(
        sprite: VNSpriteLayer,
        image: UIImage,
        canvasSize: CGSize,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) -> some View {
        let baseView = Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .opacity(sprite.opacity)

        if sprite.alignment == .custom {
            let w = image.size.width * scaleX * max(0.05, abs(sprite.scaleX))
            let h = image.size.height * scaleY * max(0.05, abs(sprite.scaleY))
            let originX = sprite.isCentered ? (sprite.x * scaleX - w / 2) : (sprite.x * scaleX)
            let originY = sprite.isCentered ? (sprite.y * scaleY - h / 2) : (sprite.y * scaleY)
            baseView
                .frame(width: w, height: h)
                .rotationEffect(.degrees(sprite.rotationDegrees))
                .offset(x: originX, y: originY)
        } else {
            let xRatio: CGFloat = {
                switch sprite.alignment {
                case .left: return 0.24
                case .right: return 0.76
                default: return 0.50
                }
            }()
            let targetH = canvasSize.height * 0.90
            let aspect = image.size.width / max(1, image.size.height)
            let targetW = targetH * aspect
            baseView
                .frame(width: targetW, height: targetH)
                .offset(
                    x: canvasSize.width * xRatio - targetW / 2,
                    y: canvasSize.height - targetH
                )
        }
    }

    private func interactiveSpriteButton(
        sprite: VNSpriteLayer,
        image: UIImage,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) -> some View {
        let w = max(24, image.size.width * scaleX * max(0.05, abs(sprite.scaleX)))
        let h = max(24, image.size.height * scaleY * max(0.05, abs(sprite.scaleY)))
        let originX = sprite.isCentered ? (sprite.x * scaleX - w / 2) : (sprite.x * scaleX)
        let originY = sprite.isCentered ? (sprite.y * scaleY - h / 2) : (sprite.y * scaleY)

        return Button {
            vm.triggerSpriteButton(sprite)
        } label: {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .opacity(sprite.opacity)
                .frame(width: w, height: h)
                .rotationEffect(.degrees(sprite.rotationDegrees))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .offset(x: originX, y: originY)
    }

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            if !vm.sceneState.chapterTitle.isEmpty {
                Text(vm.sceneState.chapterTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.45), in: Capsule())
            }

            if vm.isAutoPlaying {
                statusPill(text: "AUTO", color: LuminaTheme.accent)
            }
            if vm.isSkipping {
                statusPill(text: "SKIP", color: .orange)
            }

            Spacer()

            Button {
                showExitConfirm = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.48), in: Circle())
            }
        }
        .padding(.top, 10)
    }

    private func statusPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.85), in: Capsule())
    }

    private func dialogueBox(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !vm.sceneState.speakerName.isEmpty {
                Text(vm.sceneState.speakerName)
                    .font(.system(size: CGFloat(store.settings.fontSize) * 0.92, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(LuminaTheme.accent.opacity(0.92), in: Capsule())
            }

            ZStack(alignment: .bottomTrailing) {
                Text(vm.displayedDialogueText)
                    .font(.system(size: CGFloat(store.settings.fontSize), weight: .regular))
                    .foregroundStyle(.white)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)

                if vm.sceneState.isWaitingForClick && vm.isLineFullyRevealed {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.callout)
                        .foregroundStyle(LuminaTheme.accent)
                        .padding(10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(red: 0.06, green: 0.07, blue: 0.12).opacity(store.settings.dialogueOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
            )
        }
        .frame(maxWidth: min(width - 24, 920))
        .padding(.bottom, 8)
    }

    private var choicesOverlay: some View {
        VStack(spacing: 12) {
            ForEach(vm.sceneState.choices) { option in
                Button {
                    vm.selectChoice(option)
                } label: {
                    Text(option.text)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color(red: 0.09, green: 0.11, blue: 0.18).opacity(0.92))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(LuminaTheme.accent.opacity(0.75), lineWidth: 1.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(24)
    }

    private var endOverlay: some View {
        VStack(spacing: 14) {
            Text(vm.sceneState.statusMessage ?? "剧本已结束")
                .font(.headline)
                .foregroundStyle(.white)
            HStack(spacing: 12) {
                Button("重新开始") {
                    vm.launch(settings: store.settings)
                }
                .buttonStyle(.bordered)
                .tint(.white)

                Button("返回游戏库") {
                    onExit()
                }
                .buttonStyle(.borderedProminent)
                .tint(LuminaTheme.accent)
            }
        }
        .padding(22)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18))
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("启动失败")
                .font(.headline)
                .foregroundStyle(.white)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("返回游戏库", action: onExit)
                .buttonStyle(.borderedProminent)
                .tint(LuminaTheme.accent)
        }
        .padding(24)
        .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func toggleOrientation() {
        currentOrientation = (currentOrientation == .landscape) ? .portrait : .landscape
        AppDelegate.applyOrientation(currentOrientation)
    }
}

private extension View {
    @ViewBuilder
    func colorInvertIf(_ condition: Bool) -> some View {
        if condition {
            self.colorInvert()
        } else {
            self
        }
    }
}
