import SwiftUI

struct VirtualControlBar: View {
    let isAutoPlaying: Bool
    let isSkipping: Bool
    let onToggleAuto: () -> Void
    let onToggleSkip: () -> Void
    let onHideUI: () -> Void
    let onOpenBacklog: () -> Void
    let onQuickSave: () -> Void
    let onQuickLoad: () -> Void
    let onOpenSave: () -> Void
    let onOpenLoad: () -> Void
    let onRotate: () -> Void
    let onOpenDiagnostics: () -> Void
    let onExit: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                controlButton(title: "自动", icon: "play.circle", active: isAutoPlaying, action: onToggleAuto)
                controlButton(title: "快进", icon: "forward.fill", active: isSkipping, action: onToggleSkip)
                controlButton(title: "历史", icon: "text.bubble", active: false, action: onOpenBacklog)
                controlButton(title: "隐藏", icon: "eye.slash", active: false, action: onHideUI)
                controlButton(title: "快存", icon: "bolt.fill", active: false, action: onQuickSave)
                controlButton(title: "快读", icon: "arrow.uturn.backward", active: false, action: onQuickLoad)
                controlButton(title: "存档", icon: "square.and.arrow.down", active: false, action: onOpenSave)
                controlButton(title: "读档", icon: "folder", active: false, action: onOpenLoad)
                controlButton(title: "旋转", icon: "rotate.right", active: false, action: onRotate)
                controlButton(title: "诊断", icon: "wrench.and.screwdriver", active: false, action: onOpenDiagnostics)
                controlButton(title: "退出", icon: "rectangle.portrait.and.arrow.right", active: false, action: onExit)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.black.opacity(0.55), in: Capsule())
        .overlay(
            Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func controlButton(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.86))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                active ? LuminaTheme.accent : Color.white.opacity(0.10),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}
