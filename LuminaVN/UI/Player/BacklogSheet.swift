import SwiftUI

struct BacklogSheet: View {
    let entries: [VNBacklogEntry]
    let onReplayVoice: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                LuminaTheme.background.ignoresSafeArea()

                if entries.isEmpty {
                    Text("暂无历史对话记录")
                        .foregroundStyle(LuminaTheme.textSecondary)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(entries) { entry in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            if !entry.speaker.isEmpty {
                                                Text(entry.speaker)
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(LuminaTheme.accent)
                                            }
                                            Spacer()
                                            if let voice = entry.voiceFile, !voice.isEmpty {
                                                Button {
                                                    onReplayVoice(voice)
                                                } label: {
                                                    Label("重播语音", systemImage: "speaker.wave.2.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(LuminaTheme.accent)
                                                }
                                            }
                                        }
                                        Text(entry.text)
                                            .font(.subheadline)
                                            .foregroundStyle(.white)
                                            .lineSpacing(4)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(LuminaTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                                    .id(entry.id)
                                }
                            }
                            .padding(16)
                        }
                        .onAppear {
                            if let last = entries.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
