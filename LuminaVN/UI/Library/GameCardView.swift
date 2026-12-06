import SwiftUI
import UIKit

struct GameCardView: View {
    let game: VNGame
    let coverImage: UIImage?
    let onTap: () -> Void
    let onPlay: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                if let img = coverImage {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 112)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [
                            game.engine.badgeColor.opacity(0.65),
                            LuminaTheme.surfaceElevated
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 112)
                    .overlay {
                        Image(systemName: game.engine.iconName)
                            .font(.system(size: 32))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }

                HStack {
                    Text(game.engine.shortBadge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(game.engine.badgeColor.opacity(0.92), in: Capsule())

                    Spacer()

                    if game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .padding(5)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }
                .padding(8)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(game.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(minHeight: 36, alignment: .topLeading)

                HStack {
                    Text(game.formattedPlayTime)
                        .font(.caption2)
                        .foregroundStyle(LuminaTheme.textSecondary)
                    Spacer()
                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(7)
                            .background(LuminaTheme.accent, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(LuminaTheme.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture(perform: onTap)
        .contextMenu {
            Button(action: onPlay) {
                Label("立即游玩", systemImage: "play.fill")
            }
            Button(action: onTap) {
                Label("游戏详情与设置", systemImage: "info.circle")
            }
            Button(action: onToggleFavorite) {
                Label(game.isFavorite ? "取消置顶收藏" : "置顶收藏", systemImage: game.isFavorite ? "star.slash" : "star")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("删除游戏", systemImage: "trash")
            }
        }
    }
}
