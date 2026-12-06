# LuminaVN — 原生 iOS 多引擎视觉小说播放器

**LuminaVN** 是一款基于 **Swift / SwiftUI** 编写的原生 iOS / iPadOS 多引擎视觉小说（Galgame）播放器，完全本地运行、无内购/目录数量限制，并内置 **GitHub Actions (macOS)** 云端自动打包脚本，即使只有 Windows 电脑也能一键编译出未签名 `.ipa` 进行自签安装。

---

## 核心特性

- **多引擎原生支持（模块化架构）**
  - **KiriKiri / KAG3 (`.ks` / `.xp3`)**：内置标准 XP3 v1/v2 封包读取（支持 `patch*.xp3` 优先覆盖）、C 语言 **TLG0 / TLG5 / TLG6** 图像解码、KAG3 标签/宏/分支/TJS 表达式子集与多图层转场。
  - **ONScripter (`nscript.dat` / `0.txt` / `.nsa` / `.sar`)**：支持 `nscript.dat` (XOR 0x84) 与明文脚本、NSA v1/v2 与 SAR 封包、SPB / LZSS / NBZ 解压、半透明遮罩 (`:a;`) 与角点色键 (`:l;` / `:r;`)、精灵与按钮热区。
  - **HTML5 / TyranoScript / 网页视觉小说 (`index.html`)**：内置 `WKWebView` + 自定义 `luminavn://` 本地协议离线运行，无跨域限制。
- **针对中文 / 日文游戏优化的导入与编码**
  - 内置零依赖 ZIP 解压器，自动识别并修复 **UTF-8 / GBK / Shift-JIS** 压缩包文件名乱码。
  - 支持通过右上角 `+` 导入 `.zip` 压缩包或游戏文件夹，也支持直接在 iOS **「文件」App → 我的 iPhone → LuminaVN → Games** 放入目录后下拉刷新。
  - 每个游戏可独立切换剧本编码（自动检测 / UTF-8 / GBK / Shift-JIS / UTF-16 LE）和自定义相册封面。
- **完整的视觉小说游玩体验**
  - 打字机文字速度、自动播放（AUTO）、快进（SKIP）、隐藏文本框、历史对话回看（Backlog）与语音重播。
  - 快速存档/读档（Q.Save / Q.Load）+ 12 个带缩略图的可视化存档槽位。
  - 支持横竖屏锁定切换、OGG Vorbis（通过 `stb_vorbis`）与 WAV / MP3 / M4A 音频播放。
  - 内置原创中文 KAG3 演示剧本《星尘之夜》，安装后即可直接测试全部基础功能。

---

## 如何在 Windows 上零 Mac 云端编译 `.ipa`

1. 在 GitHub 创建一个新仓库（公开或私有均可）。
2. 将本项目目录推送到你的 GitHub 仓库 `main` 分支：
   ```bash
   git init
   git add .
   git commit -m "Initial commit: LuminaVN iOS player"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
3. 打开 GitHub 仓库的 **Actions** 页面，等待 **Build iOS Unsigned IPA** 工作流运行完成（约 1～2 分钟）；也可以手动点击 **Run workflow** 并按需填写自定义 Bundle ID。
4. 在工作流底部的 **Artifacts** 中下载 `LuminaVN-1.0.0-ios-unsigned-ipa`，解压得到 `LuminaVN-1.0.0-ios-unsigned.ipa`。
5. 使用你常用的 iOS 自签工具（如 **Sideloadly**、**AltStore**、**SideStore** 等）用个人 Apple ID 签名安装到 iPhone / iPad。

---

## 兼容性说明与进阶扩展

- **标准脚本与封包**：当前内置的 KAG3 与 ONScripter 运行时为纯 Swift + C 轻量化原生实现，适用于标准 KAG3 剧本、标准未加密 XP3 封包、标准 ONScripter 剧本与 HTML5/TyranoScript 作品。
- **复杂商业加密 / 深度定制 TJS2 作品**：部分重度依赖完整 C++ TJS2 虚拟机或私有插件（`.dll`/自定义加密 XP3）的商业 KiriKiri 游戏，未来可通过项目预留的 `VNRuntimeEngine` 协议 (`LuminaVN/Core/Runtimes/VNRuntimeProtocol.swift`) 接入完整的上游 C++ 内核（如开源的 `KiriKit` / `krkr2` 或 `OnscripterYuri` XCFramework）。

---

## 目录结构

```text
LuminaVN/
├── project.yml                         # XcodeGen 工程描述文件
├── .github/workflows/build-ios-ipa.yml # GitHub Actions macOS 自动编译未签名 IPA
└── LuminaVN/
    ├── App/                            # App 入口、方向锁定、Info.plist、桥接头文件
    ├── Models/                         # 游戏、引擎检测、设置、存档、场景状态模型
    ├── Core/
    │   ├── Storage/                    # 游戏库存储、智能编码、防乱码 ZIP 解压、虚拟文件系统
    │   ├── Archives/                   # XP3 / NSA / SAR 封包读取器
    │   ├── Decoders/                   # TLG5/6、zlib/bzip2、SPB/LZSS、OGG Vorbis、图像加载
    │   ├── Audio/                      # BGM 与多通道 SE 音频引擎
    │   └── Runtimes/                   # ONScripter / KiriKiri(KAG3) / WebVN 运行时
    ├── Resources/BuiltinDemo/          # 内置中文 KAG3 演示视觉小说
    └── UI/                             # 游戏库、详情、全屏游玩器、控制栏、历史、存档、设置
```
