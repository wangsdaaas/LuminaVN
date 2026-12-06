import SwiftUI
import PhotosUI

struct GameDetailSheet: View {
    @State var game: VNGame
    @ObservedObject var store: GameLibraryStore
    let onLaunch: (VNGame) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showDeleteConfirm: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                LuminaTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        coverHeader

                        Button {
                            store.updateGame(game)
                            onLaunch(game)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text("开始游玩")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LuminaTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        VStack(spacing: 14) {
                            HStack {
                                Text("标题")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                TextField("游戏名称", text: $game.title)
                                    .multilineTextAlignment(.trailing)
                                    .foregroundStyle(.white)
                            }

                            Divider().overlay(LuminaTheme.border)

                            HStack {
                                Text("检测引擎")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                Picker("引擎", selection: $game.engine) {
                                    ForEach(VNEngineType.allCases) { eng in
                                        Text(eng.displayName).tag(eng)
                                    }
                                }
                                .pickerStyle(.menu)
                                .tint(LuminaTheme.accent)
                            }

                            Divider().overlay(LuminaTheme.border)

                            HStack {
                                Text("剧本编码")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                Picker("编码", selection: $game.encoding) {
                                    ForEach(VNTextEncodingOption.allCases) { enc in
                                        Text(enc.displayName).tag(enc)
                                    }
                                }
                                .pickerStyle(.menu)
                                .tint(LuminaTheme.accent)
                            }

                            Divider().overlay(LuminaTheme.border)

                            HStack {
                                Text("自定义封面")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    Label("从相册选择", systemImage: "photo")
                                        .font(.subheadline)
                                        .foregroundStyle(LuminaTheme.accent)
                                }
                            }

                            Divider().overlay(LuminaTheme.border)

                            HStack {
                                Text("累计游玩")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                Text(game.formattedPlayTime)
                                    .foregroundStyle(.white)
                            }

                            HStack {
                                Text("目录路径")
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                Spacer()
                                Text(game.isBuiltinDemo ? "内置演示包" : "Games/\(game.relativePath)")
                                    .font(.caption)
                                    .foregroundStyle(LuminaTheme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(16)
                        .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(LuminaTheme.border, lineWidth: 1)
                        )

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("从游戏库移除", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("游戏详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        store.updateGame(game)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        store.setCustomCover(for: game.id, imageData: data)
                        if let refreshed = store.games.first(where: { $0.id == game.id }) {
                            game = refreshed
                        }
                    }
                }
            }
            .confirmationDialog("确定删除《\(game.title)》吗？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除游戏与存档", role: .destructive) {
                    store.deleteGame(game)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var coverHeader: some View {
        ZStack(alignment: .bottomLeading) {
            if let img = store.coverImage(for: game) {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(height: 190)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [game.engine.badgeColor.opacity(0.7), LuminaTheme.surface],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 190)
            }

            LinearGradient(
                colors: [.clear, .black.opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 190)

            VStack(alignment: .leading, spacing: 6) {
                Text(game.engine.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(game.engine.badgeColor, in: Capsule())

                Text(game.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .padding(14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
