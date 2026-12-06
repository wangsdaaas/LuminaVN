import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var store: GameLibraryStore
    let onLaunchGame: (VNGame) -> Void

    @State private var searchText: String = ""
    @State private var selectedEngineFilter: VNEngineType? = nil
    @State private var detailGame: VNGame? = nil
    @State private var showFolderImporter: Bool = false
    @State private var showZipImporter: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 164, maximum: 220), spacing: 14)
    ]

    private var filteredGames: [VNGame] {
        store.games.filter { game in
            let matchesEngine = (selectedEngineFilter == nil || game.engine == selectedEngineFilter)
            let matchesQuery = searchText.isEmpty || game.title.localizedCaseInsensitiveContains(searchText)
            return matchesEngine && matchesQuery
        }
        .sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let dateA = a.lastPlayedAt ?? a.addedAt
            let dateB = b.lastPlayedAt ?? b.addedAt
            return dateA > dateB
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LuminaTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if store.isImporting {
                            importProgressBanner
                        }

                        engineFilterStrip

                        if filteredGames.isEmpty {
                            emptyStateView
                        } else {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(filteredGames) { game in
                                    GameCardView(
                                        game: game,
                                        coverImage: store.coverImage(for: game),
                                        onTap: { detailGame = game },
                                        onPlay: { onLaunchGame(game) },
                                        onToggleFavorite: { store.toggleFavorite(gameID: game.id) },
                                        onDelete: { store.deleteGame(game) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    store.rescanDocumentsGamesDirectory()
                }
            }
            .navigationTitle("LuminaVN")
            .searchable(text: $searchText, prompt: "搜索视觉小说")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showZipImporter = true
                        } label: {
                            Label("导入 ZIP 压缩包", systemImage: "doc.zipper")
                        }
                        Button {
                            showFolderImporter = true
                        } label: {
                            Label("导入游戏文件夹", systemImage: "folder.badge.plus")
                        }
                        Divider()
                        Button {
                            store.rescanDocumentsGamesDirectory()
                        } label: {
                            Label("扫描「文件」App 目录", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(LuminaTheme.accent)
                    }
                }
            }
            .fileImporter(
                isPresented: $showZipImporter,
                allowedContentTypes: [.zip],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    store.importFromURL(url)
                }
            }
            .fileImporter(
                isPresented: $showFolderImporter,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    store.importFromURL(url)
                }
            }
            .sheet(item: $detailGame) { game in
                GameDetailSheet(
                    game: game,
                    store: store,
                    onLaunch: { updated in
                        detailGame = nil
                        onLaunchGame(updated)
                    }
                )
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { store.alertMessage != nil },
                    set: { if !$0 { store.alertMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(store.alertMessage ?? "")
            }
        }
    }

    private var importProgressBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(LuminaTheme.accent)
            Text(store.importStatusText)
                .font(.subheadline)
                .foregroundStyle(.white)
            Spacer()
        }
        .padding(14)
        .background(LuminaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(LuminaTheme.accent.opacity(0.45), lineWidth: 1)
        )
    }

    private var engineFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "全部 (\(store.games.count))", isSelected: selectedEngineFilter == nil) {
                    selectedEngineFilter = nil
                }
                ForEach(VNEngineType.allCases) { engine in
                    let count = store.games.filter { $0.engine == engine }.count
                    filterChip(title: "\(engine.displayName) (\(count))", isSelected: selectedEngineFilter == engine) {
                        selectedEngineFilter = engine
                    }
                }
            }
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? .white : LuminaTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    isSelected ? LuminaTheme.accent : LuminaTheme.surface,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 46))
                .foregroundStyle(LuminaTheme.accent)
            Text("还没有匹配的视觉小说")
                .font(.headline)
                .foregroundStyle(.white)
            Text("点击右上角 + 导入 .zip 压缩包或游戏文件夹，\n也可以直接在系统「文件」App → 我的 iPhone → LuminaVN → Games 放入游戏目录后下拉刷新。")
                .font(.footnote)
                .foregroundStyle(LuminaTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}
