import SwiftUI
import UIKit

enum SaveLoadMode: String, Identifiable {
    case save
    case load

    var id: String { rawValue }
    var title: String { self == .save ? "保存进度" : "读取进度" }
}

struct SaveLoadSheet: View {
    let mode: SaveLoadMode
    let gameID: UUID
    @ObservedObject var store: GameLibraryStore
    let onSave: (Int) -> Void
    let onLoad: (VNSaveSlot) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var slots: [Int: VNSaveSlot] = [:]

    private let slotIndices = Array(0...12)

    var body: some View {
        NavigationStack {
            ZStack {
                LuminaTheme.background.ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(slotIndices, id: \.self) { index in
                            slotRow(index: index, slot: slots[index])
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                slots = store.loadSaveSlots(for: gameID)
            }
        }
    }

    private func slotRow(index: Int, slot: VNSaveSlot?) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(LuminaTheme.surfaceElevated)
                    .frame(width: 96, height: 58)

                if let data = slot?.thumbnailData, let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 96, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: slot == nil ? "doc" : "bookmark.fill")
                        .foregroundStyle(slot == nil ? LuminaTheme.textSecondary : LuminaTheme.accent)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(index == 0 ? "快速存档 (Q.Save)" : String(format: "存档 %02d", index))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if let slot {
                        Text(slot.formattedDate)
                            .font(.caption2)
                            .foregroundStyle(LuminaTheme.textSecondary)
                    }
                }

                if let slot {
                    Text(slot.summaryText)
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary)
                        .lineLimit(2)
                } else {
                    Text("空槽位")
                        .font(.caption)
                        .foregroundStyle(LuminaTheme.textSecondary.opacity(0.6))
                }
            }

            if slot != nil {
                Button(role: .destructive) {
                    store.deleteSaveSlot(index, for: gameID)
                    slots = store.loadSaveSlots(for: gameID)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.8))
                        .padding(8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(LuminaTheme.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {
            if mode == .save {
                onSave(index)
            } else if let slot {
                onLoad(slot)
            }
        }
    }
}
