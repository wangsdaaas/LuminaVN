import UIKit

/// Floating Virtual Mouse (Trackpad) + Collapsible Corner Control Overlay rendered in its own UIWindow
/// above SDL2's native Metal full-screen window so the original game fills 100% of the screen.
@MainActor
final class VirtualMouseOverlayManager {
    static let shared = VirtualMouseOverlayManager()

    private var overlayWindow: PassThroughOverlayWindow?
    private var overlayVC: VirtualMouseOverlayViewController?

    func show(
        initialVirtualMouse: Bool,
        initialStretch: Bool,
        onExitRequested: @escaping () -> Void
    ) {
        hide()

        guard let scene = activeWindowScene() else { return }
        let window = PassThroughOverlayWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level.normal + 5
        window.backgroundColor = .clear

        let vc = VirtualMouseOverlayViewController(
            initialVirtualMouse: initialVirtualMouse,
            initialStretch: initialStretch,
            onExitRequested: onExitRequested
        )
        window.rootViewController = vc
        window.isHidden = false

        self.overlayWindow = window
        self.overlayVC = vc
    }

    func hide() {
        overlayVC?.cleanupSkipIfActive()
        overlayWindow?.isHidden = true
        overlayWindow?.rootViewController = nil
        overlayWindow = nil
        overlayVC = nil
    }

    private func activeWindowScene() -> UIWindowScene? {
        for scene in UIApplication.shared.connectedScenes {
            if let ws = scene as? UIWindowScene, ws.activationState == .foregroundActive {
                return ws
            }
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}

/// Custom UIWindow that passes touches straight through to SDL2 in Direct Touch mode,
/// while intercepting touches cleanly over the floating control pill/panel or Virtual Mouse trackpad.
private final class PassThroughOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let vc = rootViewController as? VirtualMouseOverlayViewController else {
            return nil
        }
        return vc.resolveHitTest(point: point, in: self, with: event)
    }
}

private final class VirtualMouseOverlayViewController: UIViewController {
    private var isVirtualMouseEnabled: Bool
    private var isMenuExpanded: Bool = false
    private var isStretchEnabled: Bool
    private var isSkipHeld: Bool = false
    private var showMouseSideButtons: Bool = true

    // Normalized cursor position [0..1]
    private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
    private var lastPanPoint: CGPoint?

    private let trackpadView = UIView()
    private let cursorView = MouseCursorView()
    private let togglePillButton = UIButton(type: .system)
    private let menuStack = UIStackView()
    private let menuContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let sideButtonsContainer = UIStackView()

    private var modeMenuButton: UIButton?
    private var stretchMenuButton: UIButton?
    private var skipMenuButton: UIButton?
    private var sideButtonsToggleButton: UIButton?

    private let onExitRequested: () -> Void

    // SDL2 keycodes
    private let sdlkLCTRL: Int32 = 0x400000E0
    private let sdlkEscape: Int32 = 27
    private let sdlkA: Int32 = 97

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    init(
        initialVirtualMouse: Bool,
        initialStretch: Bool,
        onExitRequested: @escaping () -> Void
    ) {
        self.isVirtualMouseEnabled = initialVirtualMouse
        self.isStretchEnabled = initialStretch
        self.onExitRequested = onExitRequested
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupTrackpad()
        setupCursor()
        setupSideMouseButtons()
        setupFloatingCornerMenu()
        refreshUIState()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        trackpadView.frame = view.bounds
        updateCursorFrame()
    }

    func resolveHitTest(point: CGPoint, in window: UIWindow, with event: UIEvent?) -> UIView? {
        let localPt = view.convert(point, from: window)

        // 1. Always allow interaction with the floating corner toggle button
        if togglePillButton.frame.insetBy(dx: -8, dy: -8).contains(localPt) {
            return togglePillButton
        }

        // 2. Allow interaction with expanded floating menu panel
        if isMenuExpanded && !menuContainer.isHidden && menuContainer.frame.contains(localPt) {
            let subPt = menuContainer.convert(localPt, from: view)
            return menuContainer.hitTest(subPt, with: event) ?? menuContainer
        }

        // 3. Allow interaction with side mouse Left/Right quick buttons when visible
        if isVirtualMouseEnabled && showMouseSideButtons && !sideButtonsContainer.isHidden && sideButtonsContainer.frame.contains(localPt) {
            let subPt = sideButtonsContainer.convert(localPt, from: view)
            return sideButtonsContainer.hitTest(subPt, with: event)
        }

        // 4. In Virtual Mouse mode, capture all remaining touches on the full-screen trackpad
        if isVirtualMouseEnabled {
            return trackpadView
        }

        // 5. In Direct Touch mode, pass touch directly through to SDL2's Metal game window!
        return nil
    }

    func cleanupSkipIfActive() {
        if isSkipHeld {
            isSkipHeld = false
            LuminaOnsYuriBridge.injectKeySym(sdlkLCTRL, down: false)
        }
    }

    // MARK: - Setup

    private func setupTrackpad() {
        trackpadView.backgroundColor = .clear
        trackpadView.isMultipleTouchEnabled = true
        view.addSubview(trackpadView)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadPan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        trackpadView.addGestureRecognizer(pan)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleTrackpadLeftClick(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        trackpadView.addGestureRecognizer(singleTap)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTrackpadRightClick(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        trackpadView.addGestureRecognizer(twoFingerTap)
    }

    private func setupCursor() {
        cursorView.frame = CGRect(x: 0, y: 0, width: 26, height: 32)
        cursorView.isUserInteractionEnabled = false
        view.addSubview(cursorView)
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
        view.addSubview(sideButtonsContainer)

        NSLayoutConstraint.activate([
            sideButtonsContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            sideButtonsContainer.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 24)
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
        view.addSubview(togglePillButton)

        menuContainer.layer.cornerRadius = 14
        menuContainer.clipsToBounds = true
        menuContainer.layer.borderWidth = 1
        menuContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.20).cgColor
        menuContainer.translatesAutoresizingMaskIntoConstraints = false
        menuContainer.isHidden = true
        view.addSubview(menuContainer)

        menuStack.axis = .vertical
        menuStack.spacing = 6
        menuStack.translatesAutoresizingMaskIntoConstraints = false
        menuContainer.contentView.addSubview(menuStack)

        let modeBtn = makeMenuRowButton(title: "虚拟鼠标：开", icon: "computermouse.fill")
        modeBtn.addTarget(self, action: #selector(toggleMouseMode), for: .touchUpInside)
        modeMenuButton = modeBtn

        let sideBtn = makeMenuRowButton(title: "左右键悬浮：开", icon: "hand.tap")
        sideBtn.addTarget(self, action: #selector(toggleSideButtons), for: .touchUpInside)
        sideButtonsToggleButton = sideBtn

        let stretchBtn = makeMenuRowButton(title: "画面：铺满全屏", icon: "arrow.up.left.and.arrow.down.right")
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

        let exitBtn = makeMenuRowButton(title: "保存并退出游戏", icon: "rectangle.portrait.and.arrow.right", destructive: true)
        exitBtn.addTarget(self, action: #selector(tapExitGame), for: .touchUpInside)

        for btn in [modeBtn, sideBtn, stretchBtn, rightClickBtn, skipBtn, autoBtn, backlogBtn, exitBtn] {
            menuStack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            togglePillButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            togglePillButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            togglePillButton.widthAnchor.constraint(equalToConstant: 36),
            togglePillButton.heightAnchor.constraint(equalToConstant: 36),

            menuContainer.topAnchor.constraint(equalTo: togglePillButton.bottomAnchor, constant: 8),
            menuContainer.trailingAnchor.constraint(equalTo: togglePillButton.trailingAnchor),
            menuContainer.widthAnchor.constraint(equalToConstant: 186),

            menuStack.topAnchor.constraint(equalTo: menuContainer.contentView.topAnchor, constant: 8),
            menuStack.bottomAnchor.constraint(equalTo: menuContainer.contentView.bottomAnchor, constant: -8),
            menuStack.leadingAnchor.constraint(equalTo: menuContainer.contentView.leadingAnchor, constant: 8),
            menuStack.trailingAnchor.constraint(equalTo: menuContainer.contentView.trailingAnchor, constant: -8)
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
            title: isStretchEnabled ? "画面：全屏铺满" : "画面：原比例",
            active: isStretchEnabled
        )
        updateMenuRowTitle(
            skipMenuButton,
            title: isSkipHeld ? "快进中（点此停止）" : "快进 (Skip)",
            active: isSkipHeld
        )
    }

    private func updateCursorFrame() {
        let w = max(1, view.bounds.width)
        let h = max(1, view.bounds.height)
        let x = cursorNorm.x * w
        let y = cursorNorm.y * h
        cursorView.frame = CGRect(x: x, y: y, width: 26, height: 32)
    }

    // MARK: - Gestures & Actions

    @objc private func handleTrackpadPan(_ gesture: UIPanGestureRecognizer) {
        let pt = gesture.location(in: trackpadView)
        switch gesture.state {
        case .began:
            lastPanPoint = pt
            if isMenuExpanded {
                isMenuExpanded = false
                refreshUIState()
            }
        case .changed:
            if let prev = lastPanPoint {
                let w = max(1, view.bounds.width)
                let h = max(1, view.bounds.height)
                let sensitivity: CGFloat = 1.25
                let dx = ((pt.x - prev.x) * sensitivity) / w
                let dy = ((pt.y - prev.y) * sensitivity) / h
                cursorNorm.x = max(0.0, min(1.0, cursorNorm.x + dx))
                cursorNorm.y = max(0.0, min(1.0, cursorNorm.y + dy))
                updateCursorFrame()
                LuminaOnsYuriBridge.injectMouseMoveNormX(Double(cursorNorm.x), normY: Double(cursorNorm.y))
            }
            lastPanPoint = pt
        default:
            lastPanPoint = nil
        }
    }

    @objc private func handleTrackpadLeftClick(_ gesture: UITapGestureRecognizer) {
        if isMenuExpanded {
            isMenuExpanded = false
            refreshUIState()
            return
        }
        performClick(button: 1)
    }

    @objc private func handleTrackpadRightClick(_ gesture: UITapGestureRecognizer) {
        performClick(button: 3)
    }

    @objc private func tapLeftClickButton() {
        performClick(button: 1)
    }

    @objc private func tapRightClickButton() {
        if isVirtualMouseEnabled {
            performClick(button: 3)
        } else {
            LuminaOnsYuriBridge.injectKeySym(sdlkEscape, down: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                LuminaOnsYuriBridge.injectKeySym(self.sdlkEscape, down: false)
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
        cursorView.pulseClick()
        LuminaOnsYuriBridge.injectMouseMoveNormX(nx, normY: ny)
        LuminaOnsYuriBridge.injectMouseButton(button, down: true, normX: nx, normY: ny)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            LuminaOnsYuriBridge.injectMouseButton(button, down: false, normX: nx, normY: ny)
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
            LuminaOnsYuriBridge.injectMouseMoveNormX(Double(cursorNorm.x), normY: Double(cursorNorm.y))
        }
    }

    @objc private func toggleSideButtons() {
        showMouseSideButtons.toggle()
        refreshUIState()
    }

    @objc private func toggleStretchMode() {
        isStretchEnabled.toggle()
        LuminaOnsYuriBridge.toggleStretchFullscreen()
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func toggleSkipMode() {
        isSkipHeld.toggle()
        LuminaOnsYuriBridge.injectKeySym(sdlkLCTRL, down: isSkipHeld)
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func triggerAutoKey() {
        LuminaOnsYuriBridge.injectKeySym(sdlkA, down: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            LuminaOnsYuriBridge.injectKeySym(self.sdlkA, down: false)
        }
        isMenuExpanded = false
        refreshUIState()
    }

    @objc private func triggerWheelUp() {
        LuminaOnsYuriBridge.injectMouseWheelY(1)
        isMenuExpanded = false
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
        UIView.animate(withDuration: 0.07, animations: {
            self.transform = CGAffineTransform(scaleX: 0.84, y: 0.84)
        }, completion: { _ in
            UIView.animate(withDuration: 0.10) {
                self.transform = .identity
            }
        })
    }
}
