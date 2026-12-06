import UIKit

enum NativeSDLEngineKind {
    case onsYuri
    case krkrSDL2

    func refreshOutputSize() {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.refreshOutputSize()
        case .krkrSDL2: LuminaKrkrBridge.refreshOutputSize()
        }
    }

    func injectMouseMoveNormX(_ nx: Double, normY ny: Double) {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.injectMouseMoveNormX(nx, normY: ny)
        case .krkrSDL2: LuminaKrkrBridge.injectMouseMoveNormX(nx, normY: ny)
        }
    }

    func injectMouseButton(_ button: Int32, down: Bool, normX nx: Double, normY ny: Double) {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.injectMouseButton(button, down: down, normX: nx, normY: ny)
        case .krkrSDL2: LuminaKrkrBridge.injectMouseButton(button, down: down, normX: nx, normY: ny)
        }
    }

    func injectMouseWheelY(_ dy: Int32) {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.injectMouseWheelY(dy)
        case .krkrSDL2: LuminaKrkrBridge.injectMouseWheelY(dy)
        }
    }

    func injectKeySym(_ key: Int32, down: Bool) {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.injectKeySym(key, down: down)
        case .krkrSDL2: LuminaKrkrBridge.injectKeySym(key, down: down)
        }
    }

    func toggleStretchFullscreen() {
        switch self {
        case .onsYuri: LuminaOnsYuriBridge.toggleStretchFullscreen()
        case .krkrSDL2: LuminaKrkrBridge.toggleStretchFullscreen()
        }
    }

    func liveDiagnosticsSummary() -> String {
        switch self {
        case .onsYuri: return LuminaOnsYuriBridge.liveDiagnosticsSummary()
        case .krkrSDL2: return LuminaKrkrBridge.liveDiagnosticsSummary()
        }
    }
}

/// Manages the Virtual Mouse (Trackpad) + Collapsible Corner Control Overlay attached directly
/// onto SDL2's native Metal UIWindow (`SDL_uikitwindow.rootViewController.view`).
/// Attaching directly inside SDL's window guarantees zero multi-window focus issues, exact
/// landscape coordinate alignment, and instant synchronous touch delivery even inside SDL_WaitEvent.
@MainActor
final class VirtualMouseOverlayManager {
    static let shared = VirtualMouseOverlayManager()

    private weak var overlayView: VirtualMouseOverlayView?

    func attach(
        to sdlWindow: UIWindow,
        engine: NativeSDLEngineKind = .onsYuri,
        initialVirtualMouse: Bool,
        initialStretch: Bool,
        onExitRequested: @escaping () -> Void
    ) {
        hide()

        let hostView: UIView = sdlWindow.rootViewController?.view ?? sdlWindow
        let overlay = VirtualMouseOverlayView(
            frame: hostView.bounds,
            engine: engine,
            initialVirtualMouse: initialVirtualMouse,
            initialStretch: initialStretch,
            onExitRequested: onExitRequested
        )
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hostView.addSubview(overlay)
        hostView.bringSubviewToFront(overlay)

        self.overlayView = overlay
    }

    func hide() {
        overlayView?.cleanupSkipIfActive()
        overlayView?.removeFromSuperview()
        overlayView = nil
    }
}

/// Direct-touch trackpad surface using raw UIResponder touch methods (no UIPanGestureRecognizer lag)
/// so cursor tracking stays 60/120fps responsive while OnscripterYuri pumps events via SDL_WaitEvent.
private final class VirtualTrackpadView: UIView {
    var onTouchBegan: (() -> Bool)?   // returns true if tap only dismissed an open menu
    var onCursorDelta: ((CGFloat, CGFloat) -> Void)?
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?

    private var activeTouches = Set<UITouch>()
    private weak var primaryTouch: UITouch?
    private var lastPrimaryPoint: CGPoint = .zero
    private var totalTravel: CGFloat = 0
    private var maxTouchCount: Int = 0
    private var gestureStartTime: TimeInterval = 0
    private var swallowedForMenuDismiss: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wasEmpty = activeTouches.isEmpty
        for t in touches {
            activeTouches.insert(t)
        }
        if wasEmpty {
            gestureStartTime = CACurrentMediaTime()
            totalTravel = 0
            maxTouchCount = activeTouches.count
            swallowedForMenuDismiss = onTouchBegan?() ?? false
            if let first = touches.first {
                primaryTouch = first
                lastPrimaryPoint = first.location(in: self)
            }
        } else {
            maxTouchCount = max(maxTouchCount, activeTouches.count)
            if primaryTouch == nil, let first = activeTouches.first {
                primaryTouch = first
                lastPrimaryPoint = first.location(in: self)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !swallowedForMenuDismiss else { return }

        if primaryTouch == nil, let anyTouch = activeTouches.first {
            primaryTouch = anyTouch
            lastPrimaryPoint = anyTouch.location(in: self)
        }

        guard let primary = primaryTouch, touches.contains(primary) else { return }
        let cur = primary.location(in: self)
        let dx = cur.x - lastPrimaryPoint.x
        let dy = cur.y - lastPrimaryPoint.y
        lastPrimaryPoint = cur

        let step = hypot(dx, dy)
        totalTravel += step

        // Move cursor on single-finger drag (ignore micro-jitter during 2-finger right-click tap)
        if activeTouches.count == 1 && (dx != 0 || dy != 0) {
            onCursorDelta?(dx, dy)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            activeTouches.remove(t)
            if t === primaryTouch {
                primaryTouch = nil
            }
        }

        if let nextPrimary = activeTouches.first {
            primaryTouch = nextPrimary
            lastPrimaryPoint = nextPrimary.location(in: self)
            return
        }

        let elapsed = CACurrentMediaTime() - gestureStartTime
        let dismissedMenu = swallowedForMenuDismiss
        let peakCount = maxTouchCount
        let travel = totalTravel

        totalTravel = 0
        maxTouchCount = 0
        swallowedForMenuDismiss = false

        guard !dismissedMenu else { return }

        if peakCount >= 2 && travel < 26 && elapsed < 0.45 {
            onRightClick?()
        } else if peakCount == 1 && travel < 14 && elapsed < 0.40 {
            onLeftClick?()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            activeTouches.remove(t)
            if t === primaryTouch {
                primaryTouch = nil
            }
        }
        if activeTouches.isEmpty {
            totalTravel = 0
            maxTouchCount = 0
            swallowedForMenuDismiss = false
        }
    }
}

private final class VirtualMouseOverlayView: UIView {
    private let engine: NativeSDLEngineKind
    private var isVirtualMouseEnabled: Bool
    private var isMenuExpanded: Bool = false
    private var isStretchEnabled: Bool
    private var isSkipHeld: Bool = false
    private var showMouseSideButtons: Bool = true

    // Normalized cursor position [0..1] across SDL Metal view
    private var cursorNorm = CGPoint(x: 0.5, y: 0.5)

    private let trackpadView = VirtualTrackpadView()
    private let cursorView = MouseCursorView()
    private let togglePillButton = UIButton(type: .system)
    private let menuStack = UIStackView()
    private let menuContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let sideButtonsContainer = UIStackView()
    private let hintLabel = UILabel()
    private let diagContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    private let diagTextView = UITextView()
    private var isDiagVisible: Bool = false

    private var modeMenuButton: UIButton?
    private var stretchMenuButton: UIButton?
    private var skipMenuButton: UIButton?
    private var sideButtonsToggleButton: UIButton?

    private let onExitRequested: () -> Void

    // SDL2 keycodes
    private let sdlkLCTRL: Int32 = 0x400000E0
    private let sdlkEscape: Int32 = 27
    private let sdlkA: Int32 = 97

    // Dedicated high-priority background queue for button-up / key-up delivery (SDL_PushEvent is thread-safe)
    private let inputReleaseQueue = DispatchQueue.global(qos: .userInteractive)

    init(
        frame: CGRect,
        engine: NativeSDLEngineKind,
        initialVirtualMouse: Bool,
        initialStretch: Bool,
        onExitRequested: @escaping () -> Void
    ) {
        self.engine = engine
        self.isVirtualMouseEnabled = initialVirtualMouse
        self.isStretchEnabled = initialStretch
        self.onExitRequested = onExitRequested
        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false

        setupTrackpad()
        setupCursor()
        setupSideMouseButtons()
        setupFloatingCornerMenu()
        setupHintBanner()
        setupDiagnosticsOverlay()
        refreshUIState()

        if isVirtualMouseEnabled {
            engine.injectMouseMoveNormX(Double(cursorNorm.x), normY: Double(cursorNorm.y))
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        trackpadView.frame = bounds
        engine.refreshOutputSize()
        updateCursorFrame()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }

        // 0. Allow interaction with live diagnostics modal card when visible
        if isDiagVisible && !diagContainer.isHidden {
            if diagContainer.frame.contains(point) {
                let subPt = diagContainer.convert(point, from: self)
                return diagContainer.hitTest(subPt, with: event) ?? diagContainer
            }
            return self
        }

        // 1. Always allow interaction with the floating corner toggle button (generous hit area)
        if togglePillButton.frame.insetBy(dx: -10, dy: -10).contains(point) {
            return togglePillButton
        }

        // 2. Allow interaction with expanded floating menu panel
        if isMenuExpanded && !menuContainer.isHidden && menuContainer.frame.contains(point) {
            let subPt = menuContainer.convert(point, from: self)
            return menuContainer.hitTest(subPt, with: event) ?? menuContainer
        }

        // 3. Allow interaction with side mouse Left/Right quick buttons when visible
        if isVirtualMouseEnabled && showMouseSideButtons && !sideButtonsContainer.isHidden && sideButtonsContainer.frame.contains(point) {
            let subPt = sideButtonsContainer.convert(point, from: self)
            return sideButtonsContainer.hitTest(subPt, with: event)
        }

        // 4. In Virtual Mouse mode, capture remaining touches on the full-screen trackpad
        if isVirtualMouseEnabled {
            return trackpadView
        }

        // 5. In Direct Touch mode, let touches fall straight through to SDL_uikitmetalview!
        return nil
    }

    func cleanupSkipIfActive() {
        if isSkipHeld {
            isSkipHeld = false
            engine.injectKeySym(sdlkLCTRL, down: false)
        }
    }

    // MARK: - Setup

    private func setupTrackpad() {
        trackpadView.frame = bounds
        trackpadView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(trackpadView)

        trackpadView.onTouchBegan = { [weak self] in
            guard let self else { return false }
            if self.isMenuExpanded {
                self.isMenuExpanded = false
                self.refreshUIState()
                return true
            }
            return false
        }

        trackpadView.onCursorDelta = { [weak self] dx, dy in
            guard let self else { return }
            let w = max(1.0, self.bounds.width)
            let h = max(1.0, self.bounds.height)
            let sensitivity: CGFloat = 1.30
            self.cursorNorm.x = max(0.0, min(1.0, self.cursorNorm.x + (dx * sensitivity) / w))
            self.cursorNorm.y = max(0.0, min(1.0, self.cursorNorm.y + (dy * sensitivity) / h))
            self.updateCursorFrame()
            self.engine.injectMouseMoveNormX(Double(self.cursorNorm.x), normY: Double(self.cursorNorm.y))
        }

        trackpadView.onLeftClick = { [weak self] in
            self?.performClick(button: 1)
        }

        trackpadView.onRightClick = { [weak self] in
            self?.performClick(button: 3)
        }
    }

    private func setupCursor() {
        cursorView.frame = CGRect(x: 0, y: 0, width: 26, height: 32)
        cursorView.isUserInteractionEnabled = false
        addSubview(cursorView)
    }

    private func setupSideMouseButtons() {
        sideButtonsContainer.axis = .vertical
        sideButtonsContainer.spacing = 10
        sideButtonsContainer.translatesAutoresizingMaskIntoConstraints = false

        let leftBtn = makeThumbButton(title: "左键", icon: "cursorarrow.click")
        leftBtn.addTarget(self, action: #selector(tapLeftClickButton), for: .touchUpInside)

        let rightBtn = makeThumbButton(title: "右键", icon: "contextualmenu.and.cursorarrow")
        rightBtn.addTarget(self, action: #selector(tapRightClickButton), for: .touchUpInside)

        sideButtonsContainer.addArrangedSubview(leftBtn)
        sideButtonsContainer.addArrangedSubview(rightBtn)
        addSubview(sideButtonsContainer)

        NSLayoutConstraint.activate([
            sideButtonsContainer.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
            sideButtonsContainer.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 24)
        ])
    }

    private func setupFloatingCornerMenu() {
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        togglePillButton.setImage(UIImage(systemName: "slider.horizontal.3", withConfiguration: cfg), for: .normal)
        togglePillButton.tintColor = .white
        togglePillButton.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        togglePillButton.layer.cornerRadius = 18
        togglePillButton.layer.borderWidth = 1
        togglePillButton.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        togglePillButton.translatesAutoresizingMaskIntoConstraints = false
        togglePillButton.addTarget(self, action: #selector(toggleMenuExpanded), for: .touchUpInside)
        addSubview(togglePillButton)

        menuContainer.layer.cornerRadius = 14
        menuContainer.clipsToBounds = true
        menuContainer.layer.borderWidth = 1
        menuContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.20).cgColor
        menuContainer.translatesAutoresizingMaskIntoConstraints = false
        menuContainer.isHidden = true
        addSubview(menuContainer)

        menuStack.axis = .vertical
        menuStack.spacing = 6
        menuStack.translatesAutoresizingMaskIntoConstraints = false
        menuContainer.contentView.addSubview(menuStack)

        let modeBtn = makeMenuRowButton(title: "操作：虚拟鼠标", icon: "computermouse.fill")
        modeBtn.addTarget(self, action: #selector(toggleMouseMode), for: .touchUpInside)
        modeMenuButton = modeBtn

        let sideBtn = makeMenuRowButton(title: "侧边左右键：显示", icon: "hand.tap")
        sideBtn.addTarget(self, action: #selector(toggleSideButtons), for: .touchUpInside)
        sideButtonsToggleButton = sideBtn

        let stretchBtn = makeMenuRowButton(title: "画面：原比例", icon: "aspectratio")
        stretchBtn.addTarget(self, action: #selector(toggleStretchMode), for: .touchUpInside)
        stretchMenuButton = stretchBtn

        let rightClickBtn = makeMenuRowButton(title: "右键菜单 (ESC)", icon: "line.3.horizontal.circle")
        rightClickBtn.addTarget(self, action: #selector(tapRightClickButton), for: .touchUpInside)

        let skipBtn = makeMenuRowButton(title: "快进 (Skip)", icon: "forward.fill")
        skipBtn.addTarget(self, action: #selector(toggleSkipMode), for: .touchUpInside)
        skipMenuButton = skipBtn

        let autoBtn = makeMenuRowButton(title: "自动播放 (Auto)", icon: "play.circle")
        autoBtn.addTarget(self, action: #selector(triggerAutoKey), for: .touchUpInside)

        let backlogBtn = makeMenuRowButton(title: "历史对话 (滚轮↑)", icon: "text.bubble")
        backlogBtn.addTarget(self, action: #selector(triggerWheelUp), for: .touchUpInside)

        let diagBtn = makeMenuRowButton(title: "引擎诊断 (音频/画面)", icon: "stethoscope")
        diagBtn.addTarget(self, action: #selector(openDiagnostics), for: .touchUpInside)

        let exitBtn = makeMenuRowButton(title: "保存并退出游戏", icon: "rectangle.portrait.and.arrow.right", destructive: true)
        exitBtn.addTarget(self, action: #selector(tapExitGame), for: .touchUpInside)

        for btn in [modeBtn, sideBtn, stretchBtn, rightClickBtn, skipBtn, autoBtn, backlogBtn, diagBtn, exitBtn] {
            menuStack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            togglePillButton.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            togglePillButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
            togglePillButton.widthAnchor.constraint(equalToConstant: 36),
            togglePillButton.heightAnchor.constraint(equalToConstant: 36),

            menuContainer.topAnchor.constraint(equalTo: togglePillButton.bottomAnchor, constant: 8),
            menuContainer.trailingAnchor.constraint(equalTo: togglePillButton.trailingAnchor),
            menuContainer.widthAnchor.constraint(equalToConstant: 192),

            menuStack.topAnchor.constraint(equalTo: menuContainer.contentView.topAnchor, constant: 8),
            menuStack.bottomAnchor.constraint(equalTo: menuContainer.contentView.bottomAnchor, constant: -8),
            menuStack.leadingAnchor.constraint(equalTo: menuContainer.contentView.leadingAnchor, constant: 8),
            menuStack.trailingAnchor.constraint(equalTo: menuContainer.contentView.trailingAnchor, constant: -8)
        ])
    }

    private func setupHintBanner() {
        hintLabel.text = "  滑动移动鼠标 · 轻点左键 · 双指轻点右键  "
        hintLabel.font = .systemFont(ofSize: 12, weight: .medium)
        hintLabel.textColor = .white
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        hintLabel.layer.cornerRadius = 13
        hintLabel.clipsToBounds = true
        hintLabel.isUserInteractionEnabled = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.isHidden = !isVirtualMouseEnabled
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            hintLabel.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),
            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.heightAnchor.constraint(equalToConstant: 26)
        ])

        if isVirtualMouseEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                UIView.animate(withDuration: 0.35, animations: {
                    self?.hintLabel.alpha = 0
                }, completion: { _ in
                    self?.hintLabel.isHidden = true
                })
            }
        }
    }

    private func setupDiagnosticsOverlay() {
        diagContainer.layer.cornerRadius = 16
        diagContainer.clipsToBounds = true
        diagContainer.layer.borderWidth = 1
        diagContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        diagContainer.translatesAutoresizingMaskIntoConstraints = false
        diagContainer.isHidden = true
        addSubview(diagContainer)

        let titleLbl = UILabel()
        titleLbl.text = "引擎运行诊断（音频 / 画面）"
        titleLbl.font = .systemFont(ofSize: 14, weight: .bold)
        titleLbl.textColor = .white
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        diagTextView.isEditable = false
        diagTextView.isSelectable = true
        diagTextView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        diagTextView.textColor = UIColor(white: 0.94, alpha: 1.0)
        diagTextView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        diagTextView.layer.cornerRadius = 10
        diagTextView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        diagTextView.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = makeThumbButton(title: "复制诊断", icon: "doc.on.doc")
        copyBtn.addTarget(self, action: #selector(copyDiagnostics), for: .touchUpInside)

        let closeBtn = makeThumbButton(title: "关闭", icon: "xmark")
        closeBtn.addTarget(self, action: #selector(closeDiagnostics), for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [copyBtn, closeBtn])
        btnRow.axis = .horizontal
        btnRow.spacing = 12
        btnRow.distribution = .fillEqually
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        diagContainer.contentView.addSubview(titleLbl)
        diagContainer.contentView.addSubview(diagTextView)
        diagContainer.contentView.addSubview(btnRow)

        let preferredWidth = diagContainer.widthAnchor.constraint(equalToConstant: 420)
        preferredWidth.priority = .defaultHigh
        let preferredHeight = diagContainer.heightAnchor.constraint(equalToConstant: 250)
        preferredHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            diagContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            diagContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            diagContainer.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -24),
            preferredWidth,
            diagContainer.heightAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.heightAnchor, constant: -24),
            preferredHeight,

            titleLbl.topAnchor.constraint(equalTo: diagContainer.contentView.topAnchor, constant: 12),
            titleLbl.leadingAnchor.constraint(equalTo: diagContainer.contentView.leadingAnchor, constant: 14),
            titleLbl.trailingAnchor.constraint(equalTo: diagContainer.contentView.trailingAnchor, constant: -14),

            diagTextView.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
            diagTextView.leadingAnchor.constraint(equalTo: diagContainer.contentView.leadingAnchor, constant: 12),
            diagTextView.trailingAnchor.constraint(equalTo: diagContainer.contentView.trailingAnchor, constant: -12),

            btnRow.topAnchor.constraint(equalTo: diagTextView.bottomAnchor, constant: 10),
            btnRow.leadingAnchor.constraint(equalTo: diagContainer.contentView.leadingAnchor, constant: 14),
            btnRow.trailingAnchor.constraint(equalTo: diagContainer.contentView.trailingAnchor, constant: -14),
            btnRow.bottomAnchor.constraint(equalTo: diagContainer.contentView.bottomAnchor, constant: -12)
        ])
    }

    private func makeThumbButton(title: String, icon: String) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.52)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: icon)
        config.imagePadding = 5
        config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 12)
        var attrTitle = AttributedString(title)
        attrTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        config.attributedTitle = attrTitle

        let btn = UIButton(configuration: config)
        btn.layer.cornerRadius = 18
        btn.layer.borderWidth = 1
        btn.layer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor
        return btn
    }

    private func makeMenuRowButton(title: String, icon: String, destructive: Bool = false) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = destructive ? UIColor.systemRed : .white
        config.image = UIImage(systemName: icon)
        config.imagePadding = 8
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8)
        var attrTitle = AttributedString(title)
        attrTitle.font = .systemFont(ofSize: 13, weight: .medium)
        config.attributedTitle = attrTitle

        let btn = UIButton(configuration: config)
        btn.contentHorizontalAlignment = .leading
        btn.layer.cornerRadius = 8
        btn.backgroundColor = destructive
            ? UIColor.systemRed.withAlphaComponent(0.16)
            : UIColor.white.withAlphaComponent(0.08)
        return btn
    }

    private func updateMenuRowTitle(_ button: UIButton?, title: String, active: Bool = false) {
        guard let btn = button, var cfg = btn.configuration else { return }
        var attr = AttributedString(title)
        attr.font = .systemFont(ofSize: 13, weight: .medium)
        cfg.attributedTitle = attr
        btn.configuration = cfg
        btn.backgroundColor = active
            ? UIColor(red: 0.49, green: 0.52, blue: 0.98, alpha: 0.55)
            : UIColor.white.withAlphaComponent(0.08)
    }

    private func refreshUIState() {
        cursorView.isHidden = !isVirtualMouseEnabled
        sideButtonsContainer.isHidden = !(isVirtualMouseEnabled && showMouseSideButtons)
        menuContainer.isHidden = !isMenuExpanded
        diagContainer.isHidden = !isDiagVisible

        updateMenuRowTitle(
            modeMenuButton,
            title: isVirtualMouseEnabled ? "操作：虚拟鼠标" : "操作：直接触控",
            active: isVirtualMouseEnabled
        )
        updateMenuRowTitle(
            sideButtonsToggleButton,
            title: showMouseSideButtons ? "侧边左右键：显示" : "侧边左右键：隐藏",
            active: showMouseSideButtons
        )
        updateMenuRowTitle(
            stretchMenuButton,
            title: isStretchEnabled ? "画面：拉伸铺满" : "画面：自然原比例",
            active: isStretchEnabled
        )
        updateMenuRowTitle(
            skipMenuButton,
            title: isSkipHeld ? "快进中（点此停止）" : "快进 (Skip)",
            active: isSkipHeld
        )
    }

    private func updateCursorFrame() {
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        // Arrow tip in MouseCursorView.draw(_:) is at (2, 2)
        let x = cursorNorm.x * w - 2
        let y = cursorNorm.y * h - 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorView.frame = CGRect(x: x, y: y, width: 26, height: 32)
        CATransaction.commit()
    }

    // MARK: - Actions

    @objc private func tapLeftClickButton() {
        performClick(button: 1)
    }

    @objc private func tapRightClickButton() {
        if isVirtualMouseEnabled {
            performClick(button: 3)
        } else {
            let esc = sdlkEscape
            let eng = engine
            eng.injectKeySym(esc, down: true)
            inputReleaseQueue.asyncAfter(deadline: .now() + 0.04) {
                eng.injectKeySym(esc, down: false)
            }
        }
        if isMenuExpanded {
            isMenuExpanded = false
            refreshUIState()
        }
    }

    private func performClick(button: Int32) {
        let nx = Double(cursorNorm.x)
        let ny = Double(cursorNorm.y)
        let eng = engine
        cursorView.pulseClick()
        eng.injectMouseMoveNormX(nx, normY: ny)
        eng.injectMouseButton(button, down: true, normX: nx, normY: ny)
        // Use thread-safe background queue so SDL_MOUSEBUTTONUP ALWAYS wakes SDL_WaitEvent on time
        inputReleaseQueue.asyncAfter(deadline: .now() + 0.04) {
            eng.injectMouseButton(button, down: false, normX: nx, normY: ny)
        }
    }

    @objc private func toggleMenuExpanded() {
        isMenuExpanded.toggle()
        refreshUIState()
    }

    @objc private func toggleMouseMode() {
        isVirtualMouseEnabled.toggle()
        isMenuExpanded = false
        refreshUIState()
        if isVirtualMouseEnabled {
            engine.injectMouseMoveNormX(Double(cursorNorm.x), normY: Double(cursorNorm.y))
        }
    }

    @objc private func toggleSideButtons() {
        showMouseSideButtons.toggle()
        refreshUIState()
    }

    @objc private func toggleStretchMode() {
        isStretchEnabled.toggle()
        engine.toggleStretchFullscreen()
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func toggleSkipMode() {
        isSkipHeld.toggle()
        engine.injectKeySym(sdlkLCTRL, down: isSkipHeld)
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func triggerAutoKey() {
        let keyA = sdlkA
        let eng = engine
        eng.injectKeySym(keyA, down: true)
        inputReleaseQueue.asyncAfter(deadline: .now() + 0.04) {
            eng.injectKeySym(keyA, down: false)
        }
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func triggerWheelUp() {
        engine.injectMouseWheelY(1)
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func openDiagnostics() {
        diagTextView.text = engine.liveDiagnosticsSummary()
        isMenuExpanded = false
        isDiagVisible = true
        refreshUIState()
    }

    @objc private func copyDiagnostics() {
        UIPasteboard.general.string = diagTextView.text
    }

    @objc private func closeDiagnostics() {
        isDiagVisible = false
        refreshUIState()
    }

    @objc private func tapExitGame() {
        cleanupSkipIfActive()
        isMenuExpanded = false
        refreshUIState()
        onExitRequested()
    }
}

/// Crisp vector-drawn PC mouse arrow cursor for the Virtual Mouse overlay.
private final class MouseCursorView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.75
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: 2)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 2, y: 2))
        path.addLine(to: CGPoint(x: 2, y: 24))
        path.addLine(to: CGPoint(x: 8, y: 18.5))
        path.addLine(to: CGPoint(x: 12.5, y: 28))
        path.addLine(to: CGPoint(x: 16, y: 26.5))
        path.addLine(to: CGPoint(x: 11.5, y: 17))
        path.addLine(to: CGPoint(x: 19.5, y: 17))
        path.close()

        UIColor.white.setFill()
        path.fill()

        UIColor(red: 0.12, green: 0.14, blue: 0.25, alpha: 1.0).setStroke()
        path.lineWidth = 1.6
        path.lineJoinStyle = .round
        path.stroke()
    }

    func pulseClick() {
        UIView.animate(withDuration: 0.06, animations: {
            self.transform = CGAffineTransform(scaleX: 0.84, y: 0.84)
        }, completion: { _ in
            UIView.animate(withDuration: 0.09) {
                self.transform = .identity
            }
        })
    }
}
