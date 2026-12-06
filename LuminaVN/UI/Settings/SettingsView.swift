import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: GameLibraryStore

    var body: some View {
        NavigationStack {
            Form {
                Section("阅读与文字") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("打字机显示速度")
                            Spacer()
                            Text(store.settings.textSpeedCPS >= 120 ? "瞬间显示" : "\(Int(store.settings.textSpeedCPS)) 字/秒")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.textSpeedCPS, in: 15...120, step: 5)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("自动播放停留时间")
                            Spacer()
                            Text(String(format: "%.1f 秒", store.settings.autoPlayDelay))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.autoPlayDelay, in: 0.5...5.0, step: 0.5)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("对话字体大小")
                            Spacer()
                            Text("\(Int(store.settings.fontSize)) pt")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.fontSize, in: 14...26, step: 1)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("文本框透明度")
                            Spacer()
                            Text("\(Int(store.settings.dialogueOpacity * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.dialogueOpacity, in: 0.30...0.95, step: 0.05)
                    }
                }

                Section("音频") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("背景音乐 (BGM)")
                            Spacer()
                            Text("\(Int(store.settings.bgmVolume * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.bgmVolume, in: 0...1, step: 0.05)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("音效与语音 (SE / Voice)")
                            Spacer()
                            Text("\(Int(store.settings.seVolume * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.seVolume, in: 0...1, step: 0.05)
                    }
                }

                Section("显示与兼容性") {
                    Picker("游玩屏幕方向", selection: $store.settings.playerOrientation) {
                        ForEach(VNOrientationPreference.allCases) { opt in
                            Text(opt.displayName).tag(opt)
                        }
                    }

                    Picker("默认剧本编码", selection: $store.settings.defaultEncoding) {
                        ForEach(VNTextEncodingOption.allCases) { enc in
                            Text(enc.displayName).tag(enc)
                        }
                    }

                    Toggle("游玩时保持屏幕常亮", isOn: $store.settings.keepScreenAwake)
                    Toggle("拉伸铺满全屏（默认保持游戏原比例）", isOn: $store.settings.stretchFullscreen)
                    Toggle("默认启用虚拟鼠标（ONS / KRKR）", isOn: $store.settings.virtualMouseEnabled)
                    Toggle("显示底部快捷控制栏（轻量 KAG3）", isOn: $store.settings.showControlBar)
                }

                Section("导入游戏指引") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("方法一：点击游戏库右上角 + 直接选择 .zip 压缩包或游戏文件夹（内置自动修复中日文 ZIP 文件名乱码）。")
                        Text("方法二：打开 iOS 系统「文件」App → 我的 iPhone → LuminaVN → Games，将解压好的游戏文件夹复制进去后回到游戏库下拉刷新。")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)

                    Button("恢复内置演示视觉小说") {
                        store.restoreBuiltinDemo()
                    }
                }

                Section("引擎内核状态") {
                    HStack {
                        Text("OnscripterYuri 原生 C++ 内核")
                        Spacer()
                        Text(LuminaOnsYuriBridge.isAvailable() ? "已启用 (Metal + Lua)" : "轻量回退模式")
                            .foregroundStyle(LuminaOnsYuriBridge.isAvailable() ? .green : .orange)
                    }
                    HStack {
                        Text("KiriKiri2 / Z 原生 C++ 内核 (krkrsdl2)")
                        Spacer()
                        Text(LuminaKrkrBridge.isAvailable() ? "已启用 (Metal + TJS2 + 22插件)" : "轻量回退模式")
                            .foregroundStyle(LuminaKrkrBridge.isAvailable() ? .green : .orange)
                    }
                    HStack {
                        Text("HTML5 / TyranoScript (WKWebView)")
                        Spacer()
                        Text("内置就绪").foregroundStyle(.green)
                    }
                    HStack {
                        Text("OGG Vorbis 音频解码")
                        Spacer()
                        Text(lumina_ogg_decoder_available() ? "已启用 (libvorbis + Opus)" : "基础模式")
                            .foregroundStyle(lumina_ogg_decoder_available() ? .green : .orange)
                    }
                    HStack {
                        Text("应用版本")
                        Spacer()
                        Text(Self.appVersionLabel)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .onChange(of: store.settings) { _ in
                store.saveSettings()
            }
        }
    }

    private static var appVersionLabel: String {
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.1"
        let bld = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "10"
        return "v\(ver) (Build \(bld))"
    }
}
