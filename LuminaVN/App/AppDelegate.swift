import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    @MainActor
    static func applyOrientation(_ preference: VNOrientationPreference) {
        let mask: UIInterfaceOrientationMask
        switch preference {
        case .landscape: mask = .landscape
        case .portrait: mask = .portrait
        case .auto: mask = .allButUpsideDown
        }
        orientationLock = mask

        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }

    @MainActor
    static func resetToFlexibleOrientation() {
        applyOrientation(.auto)
    }
}
