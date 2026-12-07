#import "KrkrBridge.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <unistd.h>
#include <limits.h>

static NSString *luminaKrkrStagePath(NSString *saveDir) {
    return [saveDir stringByAppendingPathComponent:@".krkr-session-stage"];
}

#if defined(LUMINA_HAS_KRKRSDL2) && LUMINA_HAS_KRKRSDL2

#ifndef SDL_MAIN_HANDLED
#define SDL_MAIN_HANDLED 1
#endif
#include <SDL2/SDL.h>
#include <SDL2/SDL_system.h>
#include <SDL2/SDL_syswm.h>
#include <krkrsdl2/LuminaKrkrHooks.h>
#include <atomic>
#include <string>
#include <vector>

static std::atomic<bool> gKrkrRunning{false};
static std::atomic<Uint32> gKrkrWindowID{0};
static std::atomic<int> gKrkrWinW{932};
static std::atomic<int> gKrkrWinH{430};
static std::atomic<int> gKrkrLogW{1280};
static std::atomic<int> gKrkrLogH{720};
static std::atomic<int> gKrkrOutW{2796};
static std::atomic<int> gKrkrOutH{1290};
static std::atomic<int> gKrkrStretched{0};
static NSString *gKrkrEntryLabel = @"";
static NSString *gKrkrFontLabel = @"";

static NSString *luminaKrkrStartupLogPath(NSString *saveDir) {
    return [saveDir stringByAppendingPathComponent:@".krkr-startup-log"];
}

static NSString *luminaKrkrRecentLog(void) {
    char log[4096] = {};
    lumina_krkr_get_recent_log(log, (int)sizeof(log));
    return log[0] ? ([NSString stringWithUTF8String:log] ?: @"") : @"";
}

static void luminaKrkrSnapshotStartupLog(NSString *saveDir) {
    NSString *log = luminaKrkrRecentLog();
    if (log.length == 0) return;
    NSString *snapshot = [NSString stringWithFormat:@"入口：%@\n\n%@", gKrkrEntryLabel, log];
    [snapshot writeToFile:luminaKrkrStartupLogPath(saveDir) atomically:YES
                  encoding:NSUTF8StringEncoding error:nil];
}

// Write only the current stage, not game contents or file paths. No signal
// handler: if the process terminates, the previous atomic write survives.
static void luminaKrkrRecordStage(NSString *saveDir, NSString *stage) {
    [stage writeToFile:luminaKrkrStagePath(saveDir)
            atomically:YES
              encoding:NSUTF8StringEncoding
                 error:nil];
}

@interface LuminaKrkrRunner : NSObject
@property (nonatomic, copy) NSString *gameRoot;
@property (nonatomic, copy) NSString *entryPath;
@property (nonatomic, copy) NSString *saveDir;
@property (nonatomic, copy) NSArray<NSString *> *fallbackFontPaths;
@property (nonatomic, copy) NSString *encoding;
@property (nonatomic, assign) BOOL stretchFullscreen;
@property (nonatomic, assign) BOOL didNotifyWindowReady;
@property (nonatomic, copy, nullable) void (^onWindowReady)(UIWindow *sdlWindow);
@property (nonatomic, copy, nullable) void (^completion)(NSString * _Nullable errorMessage);
@end

static LuminaKrkrRunner *gActiveKrkrRunner = nil;

// Upstream reports these checkpoints from the main-thread startup path. Keep
// the first-window milestone once reached; don't relabel later game windows.
static void luminaOnKrkrStartupStage(LuminaKrkrStartupStage stage) {
    if (![NSThread isMainThread]) return;
    LuminaKrkrRunner *runner = gActiveKrkrRunner;
    if (!runner || runner.didNotifyWindowReady) return;
    NSString *message = nil;
    switch (stage) {
        case LuminaKrkrStartupArguments: message = @"[K01] 正在读取启动参数"; break;
        case LuminaKrkrStartupPlatform: message = @"[K02] 正在初始化原生平台"; break;
        case LuminaKrkrStartupTJS: message = @"[K03] 正在初始化 TJS 脚本引擎"; break;
        case LuminaKrkrStartupExtensions: message = @"[K04] 正在注册内置扩展"; break;
        case LuminaKrkrStartupProject: message = @"[K05] 正在初始化项目目录与资源路径"; break;
        case LuminaKrkrStartupSubsystems: message = @"[K06] 正在初始化游戏子系统"; break;
        case LuminaKrkrStartupCompatibility: message = @"[K07] 正在初始化兼容层"; break;
        case LuminaKrkrStartupPreload: message = @"[K08] 正在预加载游戏脚本"; break;
        case LuminaKrkrStartupEntryScript: message = @"[K09] 正在读取或运行游戏入口脚本"; break;
        case LuminaKrkrStartupVideo: message = @"[K10] 正在初始化 SDL 视频"; break;
        case LuminaKrkrStartupRenderer: message = @"[K11] 正在创建 SDL 窗口和渲染器"; break;
        case LuminaKrkrStartupEventLoop: message = @"[K12] 已进入游戏事件循环，尚未显示窗口"; break;
        case LuminaKrkrStartupEntryLookup: message = @"[K13] 正在定位入口文件或读取封包索引"; break;
        case LuminaKrkrStartupEntryByteCode: message = @"[K14] 正在打开入口文件或处理 TJS 字节码"; break;
        case LuminaKrkrStartupEntryTextRead: message = @"[K15] 正在读取并解码入口文本"; break;
        case LuminaKrkrStartupEntryTextExecute: message = @"[K16] 正在执行入口文本脚本"; break;
    }
    if (!message) return;
    // Save the log before advancing the marker, so a restart can still show
    // native startup output even when the engine never returns to the bridge.
    if (stage == LuminaKrkrStartupEntryScript || stage == LuminaKrkrStartupVideo ||
        stage == LuminaKrkrStartupEventLoop || stage == LuminaKrkrStartupEntryLookup ||
        stage == LuminaKrkrStartupEntryByteCode || stage == LuminaKrkrStartupEntryTextRead ||
        stage == LuminaKrkrStartupEntryTextExecute) {
        luminaKrkrSnapshotStartupLog(runner.saveDir);
    }
    luminaKrkrRecordStage(runner.saveDir, message);
}

static void luminaKrkrRefreshMetricsMainThread(void) {
    SDL_Window *win = (SDL_Window *)lumina_krkr_get_active_window();
    if (win) {
        gKrkrWindowID.store(SDL_GetWindowID(win));
    }
    int ww = 0, wh = 0, lw = 0, lh = 0, ow = 0, oh = 0, st = 0;
    if (lumina_krkr_get_render_metrics(&ww, &wh, &lw, &lh, &ow, &oh, &st)) {
        if (ww > 0 && wh > 0) { gKrkrWinW.store(ww); gKrkrWinH.store(wh); }
        if (lw > 0 && lh > 0) { gKrkrLogW.store(lw); gKrkrLogH.store(lh); }
        if (ow > 0 && oh > 0) { gKrkrOutW.store(ow); gKrkrOutH.store(oh); }
        gKrkrStretched.store(st);
    }
}

static void luminaKrkrResolveMouseCoords(double nx, double ny, Sint32 *outX, Sint32 *outY) {
    if ([NSThread isMainThread]) {
        luminaKrkrRefreshMetricsMainThread();
    }
    double cx = nx < 0.0 ? 0.0 : (nx > 1.0 ? 1.0 : nx);
    double cy = ny < 0.0 ? 0.0 : (ny > 1.0 ? 1.0 : ny);

    if (gKrkrStretched.load() != 0) {
        // When stretched fullscreen, SDL_RenderSetLogicalSize is (0, 0), so push logical game coordinates directly
        int lw = gKrkrLogW.load();
        int lh = gKrkrLogH.load();
        if (lw <= 0) lw = 1280;
        if (lh <= 0) lh = 720;
        *outX = (Sint32)(cx * (double)lw);
        *outY = (Sint32)(cy * (double)lh);
    } else {
        // Natural aspect ratio: SDL_RenderSetLogicalSize is active, so SDL_RendererEventWatch
        // transforms window-point coordinates (0..winW, 0..winH) into exact logical coordinates.
        int ww = gKrkrWinW.load();
        int wh = gKrkrWinH.load();
        if (ww <= 0) ww = 932;
        if (wh <= 0) wh = 430;
        *outX = (Sint32)(cx * (double)ww);
        *outY = (Sint32)(cy * (double)wh);
    }
}

static UIWindow * _Nullable luminaKrkrFindUIWindow(SDL_Window *sdlWin) {
    if (sdlWin) {
        SDL_SysWMinfo wmInfo;
        SDL_VERSION(&wmInfo.version);
        if (SDL_GetWindowWMInfo(sdlWin, &wmInfo) && wmInfo.subsystem == SDL_SYSWM_UIKIT) {
            UIWindow *win = wmInfo.info.uikit.window;
            if (win) return win;
        }
    }
    Class sdlWinClass = NSClassFromString(@"SDL_uikitwindow");
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *win in ((UIWindowScene *)scene).windows) {
                if (sdlWinClass && [win isKindOfClass:sdlWinClass]) {
                    return win;
                }
            }
        }
    }
    return nil;
}

static void luminaOnKrkrWindowCreated(void *rawSdlWin) {
    SDL_Window *sdlWin = (SDL_Window *)rawSdlWin;
    if (sdlWin) {
        gKrkrWindowID.store(SDL_GetWindowID(sdlWin));
    }
    luminaKrkrRefreshMetricsMainThread();

    LuminaKrkrRunner *runner = gActiveKrkrRunner;
    if (!runner) return;

    UIWindow *uiWin = luminaKrkrFindUIWindow(sdlWin);
    if (!uiWin) return;
    BOOL firstWindow = !runner.didNotifyWindowReady;
    if (firstWindow) {
        runner.didNotifyWindowReady = YES;
        luminaKrkrRecordStage(runner.saveDir, @"SDL 窗口已创建，正在显示游戏界面");
    }
    // An empty SDL surface can be transparent. Don't show the SwiftUI
    // startup view through the SDL window while its first frame is pending.
    uiWin.opaque = YES;
    uiWin.backgroundColor = UIColor.blackColor;
    [uiWin makeKeyAndVisible];
    lumina_krkr_mark_window_ready();
    if (firstWindow) {
        if (runner.onWindowReady) {
            runner.onWindowReady(uiWin);
        }
        luminaKrkrRecordStage(runner.saveDir, @"游戏窗口已显示，正在运行游戏");
    }
}

/// Registers game-bundled fonts + LuminaVN fallback CJK fonts into KiriKiri's FreeType registry
/// and returns the first valid family name for `-deffont`.
static NSString *luminaKrkrRegisterAllFonts(NSString *gameRoot, NSArray<NSString *> *fallbackPaths) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];

    // 1. Scan gameRoot top-level and data/ subfolder for TTF/OTF/TTC fonts
    NSArray<NSString *> *scanDirs = @[
        gameRoot,
        [gameRoot stringByAppendingPathComponent:@"data"],
        [gameRoot stringByAppendingPathComponent:@"font"],
        [gameRoot stringByAppendingPathComponent:@"fonts"]
    ];
    for (NSString *dir in scanDirs) {
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *name in entries) {
            NSString *lower = [name lowercaseString];
            if ([lower hasSuffix:@".ttf"] || [lower hasSuffix:@".otf"] || [lower hasSuffix:@".ttc"]) {
                NSString *full = [dir stringByAppendingPathComponent:name];
                if (![paths containsObject:full]) {
                    [paths addObject:full];
                }
            }
        }
    }

    // 2. Append app-bundled WenQuanYi Micro Hei + iOS system CJK fonts
    for (NSString *fp in fallbackPaths) {
        if (fp.length > 0 && [fm fileExistsAtPath:fp] && ![paths containsObject:fp]) {
            [paths addObject:fp];
        }
    }

    NSString *firstFace = @"";
    for (NSString *path in paths) {
        const char *cpath = [path fileSystemRepresentation];
        if (!cpath || cpath[0] == '\0') continue;
        char faceBuf[256];
        faceBuf[0] = '\0';
        int count = lumina_krkr_register_system_font(cpath, faceBuf, (int)sizeof(faceBuf));
        if (count > 0 && firstFace.length == 0 && faceBuf[0] != '\0') {
            NSString *face = [NSString stringWithUTF8String:faceBuf];
            if (face.length > 0) {
                firstFace = face;
            }
        }
    }
    return firstFace;
}

@implementation LuminaKrkrRunner

- (void)runOnRunLoop {
    [[NSFileManager defaultManager] removeItemAtPath:luminaKrkrStartupLogPath(self.saveDir) error:nil];
    luminaKrkrRecordStage(self.saveDir, @"正在准备 SDL 和音频");
    NSString *errorMsg = nil;
    UIWindow *previousKeyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *win in ((UIWindowScene *)scene).windows) {
                if (win.isKeyWindow) {
                    previousKeyWindow = win;
                    break;
                }
            }
        }
    }

    char prevCwd[PATH_MAX];
    BOOL hadPrevCwd = (getcwd(prevCwd, sizeof(prevCwd)) != NULL);
    chdir([self.gameRoot fileSystemRepresentation]);

    gKrkrWindowID.store(0);
    gKrkrStretched.store(self.stretchFullscreen ? 1 : 0);
    gKrkrEntryLabel = self.entryPath.lastPathComponent ?: @"";

    SDL_SetMainReady();

    // Configure AVAudioSession for exclusive Playback BEFORE FAudio opens SDL2 CoreAudio
    @try {
        AVAudioSession *audioSession = [AVAudioSession sharedInstance];
        NSError *audioErr = nil;
        [audioSession setCategory:AVAudioSessionCategoryPlayback
                             mode:AVAudioSessionModeDefault
                          options:0
                            error:&audioErr];
        [audioSession setActive:YES error:&audioErr];
    } @catch (NSException *ex) {
        (void)ex;
    }

    SDL_SetHint(SDL_HINT_AUDIO_CATEGORY, "AVAudioSessionCategoryPlayback");
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "1");
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "2");

    lumina_krkr_reset_session_state();
    lumina_krkr_set_stretch(self.stretchFullscreen ? 1 : 0);
    lumina_krkr_set_window_callback(luminaOnKrkrWindowCreated);

    luminaKrkrRecordStage(self.saveDir, @"正在注册字体");
    NSString *defaultFace = luminaKrkrRegisterAllFonts(self.gameRoot, self.fallbackFontPaths);
    gKrkrFontLabel = defaultFace.length > 0 ? defaultFace : @"(未检测到字体)";

    // Resolve /var -> /private/var consistently so System.exePath and TVPProjectDir share the exact same prefix
    NSString *resolvedRoot = [self.gameRoot stringByResolvingSymlinksInPath] ?: self.gameRoot;
    NSString *resolvedEntry = [self.entryPath stringByResolvingSymlinksInPath] ?: self.entryPath;
    NSString *resolvedSave = [self.saveDir stringByResolvingSymlinksInPath] ?: self.saveDir;

    // Build virtual argv matching Windows / Kirikiroid2 layout:
    // argv[0] = <gameRoot>/krkr.exe  -> sets System.exePath to <gameRoot>/ so sibling .xp3 / patch.tjs / xp3filter.tjs mount cleanly
    // argv[1] = <entryPath>          -> 启动游戏.xp3 / data.xp3 / data/ / <gameRoot>
    // argv[2] = -datapath=<saveDir>  -> isolated persistent save directory
    // argv[3] = -deffont=<faceName>  -> verified FreeType CJK font
    // argv[4] = -readencoding=...    -> optional user-configured text encoding (gbk / Shift_JIS / UTF-8)
    NSString *fakeExe = [resolvedRoot stringByAppendingPathComponent:@"krkr.exe"];
    NSString *dataPathArg = [NSString stringWithFormat:@"-datapath=%@", resolvedSave];

    std::vector<std::string> argStorage;
    argStorage.push_back(std::string([fakeExe fileSystemRepresentation]));
    argStorage.push_back(std::string([resolvedEntry fileSystemRepresentation]));
    argStorage.push_back(std::string([dataPathArg UTF8String]));
    if (defaultFace.length > 0) {
        NSString *defFontArg = [NSString stringWithFormat:@"-deffont=%@", defaultFace];
        argStorage.push_back(std::string([defFontArg UTF8String]));
    }
    if ([self.encoding isEqualToString:@"gbk"]) {
        argStorage.push_back("-readencoding=gbk");
    } else if ([self.encoding isEqualToString:@"shift_jis"]) {
        argStorage.push_back("-readencoding=Shift_JIS");
    } else if ([self.encoding isEqualToString:@"utf8"]) {
        argStorage.push_back("-readencoding=UTF-8");
    }

    std::vector<char *> argvPtrs;
    argvPtrs.reserve(argStorage.size() + 1);
    for (auto &s : argStorage) {
        argvPtrs.push_back(const_cast<char *>(s.c_str()));
    }
    argvPtrs.push_back(nullptr);

    luminaKrkrRecordStage(self.saveDir, @"[K00] 正在启用 SDL 的 iOS 事件循环");
    lumina_krkr_set_startup_callback(luminaOnKrkrStartupStage);
    SDL_iPhoneSetEventPump(SDL_TRUE);
    int exitCode = lumina_krkr_run_session((int)argStorage.size(), argvPtrs.data());
    SDL_iPhoneSetEventPump(SDL_FALSE);
    lumina_krkr_set_startup_callback(nullptr);
    NSString *startupStage = [NSString stringWithContentsOfFile:luminaKrkrStagePath(self.saveDir)
                                                       encoding:NSUTF8StringEncoding error:nil];
    luminaKrkrRecordStage(self.saveDir, @"引擎已返回，正在恢复游戏库界面");

    lumina_krkr_set_window_callback(nullptr);
    gKrkrWindowID.store(0);

    char errBuf[4096];
    errBuf[0] = '\0';
    lumina_krkr_get_last_error(errBuf, (int)sizeof(errBuf));
    NSString *logStr = luminaKrkrRecentLog();

    NSString *detail = errBuf[0] ? ([NSString stringWithUTF8String:errBuf] ?: @"") : @"";
    detail = [detail stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (detail.length > 0) {
        errorMsg = [NSString stringWithFormat:@"KiriKiri2 / Z 运行出错：\n%@", detail];
    } else if (exitCode != 0) {
        errorMsg = [NSString stringWithFormat:@"KiriKiri2 / Z 异常退出（状态码 %d）。", exitCode];
    } else if (!self.didNotifyWindowReady) {
        errorMsg = @"KiriKiri2 / Z 在显示游戏窗口前退出。";
    }
    if (errorMsg && !self.didNotifyWindowReady && startupStage.length > 0) {
        errorMsg = [errorMsg stringByAppendingFormat:@"\n最后的启动阶段：%@", startupStage];
    }
    if (errorMsg && logStr.length > 0) {
        errorMsg = [errorMsg stringByAppendingFormat:@"\n\n--- 最近日志 ---\n%@", logStr];
    }

    if (hadPrevCwd) {
        chdir(prevCwd);
    }

    if (previousKeyWindow) {
        [previousKeyWindow makeKeyAndVisible];
    }

    [[NSFileManager defaultManager] removeItemAtPath:luminaKrkrStagePath(self.saveDir) error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:luminaKrkrStartupLogPath(self.saveDir) error:nil];
    void (^done)(NSString * _Nullable) = self.completion;
    gActiveKrkrRunner = nil;
    gKrkrRunning.store(false);
    if (done) {
        done(errorMsg);
    }
}

@end

@implementation LuminaKrkrBridge

+ (BOOL)isAvailable {
    return YES;
}

+ (nullable NSString *)interruptedLaunchStageInSaveDir:(NSString *)saveDir {
    NSString *stage = [NSString stringWithContentsOfFile:luminaKrkrStagePath(saveDir)
                                                encoding:NSUTF8StringEncoding
                                                   error:nil];
    return stage.length > 0 ? stage : nil;
}

+ (nullable NSString *)interruptedLaunchLogInSaveDir:(NSString *)saveDir {
    NSString *log = [NSString stringWithContentsOfFile:luminaKrkrStartupLogPath(saveDir)
                                              encoding:NSUTF8StringEncoding error:nil];
    return log.length > 0 ? log : nil;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
               entryPath:(NSString *)entryPath
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    bool expected = false;
    if (!gKrkrRunning.compare_exchange_strong(expected, true)) {
        if (completion) completion(@"已有 KiriKiri 游戏正在运行中。");
        return;
    }

    LuminaKrkrRunner *runner = [[LuminaKrkrRunner alloc] init];
    runner.gameRoot = gameRoot;
    runner.entryPath = entryPath.length > 0 ? entryPath : gameRoot;
    runner.saveDir = saveDir;
    runner.fallbackFontPaths = fallbackFontPaths ?: @[];
    runner.encoding = encoding ?: @"auto";
    runner.stretchFullscreen = stretchFullscreen;
    runner.didNotifyWindowReady = NO;
    runner.onWindowReady = onWindowReady;
    runner.completion = completion;
    gActiveKrkrRunner = runner;

    // Schedule onto NSRunLoop directly (matching SDLUIKitDelegate) so dispatch_get_main_queue() stays unblocked
    [runner performSelector:@selector(runOnRunLoop) withObject:nil afterDelay:0.05];
}

+ (void)refreshOutputSize {
    if ([NSThread isMainThread]) {
        luminaKrkrRefreshMetricsMainThread();
    }
}

+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {
    if (!gKrkrRunning.load()) return;
    Uint32 winID = gKrkrWindowID.load();
    if (winID == 0) return;

    Sint32 px = 0, py = 0;
    luminaKrkrResolveMouseCoords(nx, ny, &px, &py);

    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_MOUSEMOTION;
    ev.motion.timestamp = SDL_GetTicks();
    ev.motion.windowID = winID;
    ev.motion.x = px;
    ev.motion.y = py;
    SDL_PushEvent(&ev);
}

+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny {
    if (!gKrkrRunning.load()) return;
    Uint32 winID = gKrkrWindowID.load();
    if (winID == 0) return;

    Sint32 px = 0, py = 0;
    luminaKrkrResolveMouseCoords(nx, ny, &px, &py);

    SDL_Event ev;
    SDL_zero(ev);
    ev.type = down ? SDL_MOUSEBUTTONDOWN : SDL_MOUSEBUTTONUP;
    ev.button.timestamp = SDL_GetTicks();
    ev.button.windowID = winID;
    ev.button.button = (Uint8)button;
    ev.button.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.button.clicks = 1;
    ev.button.x = px;
    ev.button.y = py;
    SDL_PushEvent(&ev);
}

+ (void)injectMouseWheelY:(int)dy {
    if (!gKrkrRunning.load()) return;
    Uint32 winID = gKrkrWindowID.load();
    if (winID == 0) return;

    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_MOUSEWHEEL;
    ev.wheel.timestamp = SDL_GetTicks();
    ev.wheel.windowID = winID;
    ev.wheel.y = dy;
    SDL_PushEvent(&ev);
}

+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {
    if (!gKrkrRunning.load()) return;
    Uint32 winID = gKrkrWindowID.load();

    SDL_Event ev;
    SDL_zero(ev);
    ev.type = down ? SDL_KEYDOWN : SDL_KEYUP;
    ev.key.timestamp = SDL_GetTicks();
    ev.key.windowID = winID;
    ev.key.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.key.keysym.sym = (SDL_Keycode)sdlKeySym;
    ev.key.keysym.scancode = SDL_GetScancodeFromKey((SDL_Keycode)sdlKeySym);
    SDL_PushEvent(&ev);
}

+ (void)toggleStretchFullscreen {
    if (!gKrkrRunning.load()) return;
    int next = gKrkrStretched.load() ? 0 : 1;
    gKrkrStretched.store(next);
    lumina_krkr_set_stretch(next);
    if ([NSThread isMainThread]) {
        luminaKrkrRefreshMetricsMainThread();
    }
}

+ (void)requestQuit {
    if (!gKrkrRunning.load()) return;
    lumina_krkr_request_quit();
}

+ (NSString *)liveDiagnosticsSummary {
    NSMutableString *out = [NSMutableString string];
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *bld = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?";
    [out appendFormat:@"LuminaVN v%@ (Build %@) | KiriKiri2/Z 原生内核 (krkrsdl2)\n", ver, bld];
    [out appendFormat:@"入口封包/目录: %@ | 默认字体: %@\n",
     gKrkrEntryLabel.length > 0 ? gKrkrEntryLabel : @"(未知)",
     gKrkrFontLabel.length > 0 ? gKrkrFontLabel : @"(未加载)"];

    if ([NSThread isMainThread]) {
        luminaKrkrRefreshMetricsMainThread();
    }
    [out appendFormat:@"画布: %dx%d -> 输出 %dx%d (窗口 %dx%d pt, %@)\n",
     gKrkrLogW.load(), gKrkrLogH.load(),
     gKrkrOutW.load(), gKrkrOutH.load(),
     gKrkrWinW.load(), gKrkrWinH.load(),
     gKrkrStretched.load() ? @"拉伸铺满" : @"自然原比例"];

    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSMutableArray<NSString *> *outputs = [NSMutableArray array];
    for (AVAudioSessionPortDescription *p in session.currentRoute.outputs) {
        [outputs addObject:p.portType ?: @"unknown"];
    }
    [out appendFormat:@"iOS音频会话: %@ | 采样率=%.0fHz | 音量=%.0f%% | 输出=%@\n",
     session.category ?: @"?",
     session.sampleRate,
     session.outputVolume * 100.0f,
     outputs.count > 0 ? [outputs componentsJoinedByString:@","] : @"无"];

    [out appendString:@"内置静态插件(22): xp3filter, KAGParser, wuvorbis, wutcwf, extrans, fstat, json, varfile, scriptsEx, saveStruct, csvParser, layerExBTOA, layerExImage, layerExSave, layerExRaster, shrinkCopy, addFont, win32dialog, getSample, fftgraph, getabout\n"];

    char logBuf[4096];
    logBuf[0] = '\0';
    lumina_krkr_get_recent_log(logBuf, (int)sizeof(logBuf));
    NSString *recentLog = logBuf[0] ? [NSString stringWithUTF8String:logBuf] : @"";
    [out appendFormat:@"最近引擎日志:\n%@", recentLog.length > 0 ? recentLog : @"(无日志)"];
    return out;
}

@end

#else

@implementation LuminaKrkrBridge

+ (BOOL)isAvailable {
    return NO;
}

+ (nullable NSString *)interruptedLaunchStageInSaveDir:(NSString *)saveDir {
    return nil;
}

+ (nullable NSString *)interruptedLaunchLogInSaveDir:(NSString *)saveDir {
    return nil;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
               entryPath:(NSString *)entryPath
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    if (completion) completion(@"当前构建未启用 krkrsdl2 原生 C++ 内核。");
}

+ (void)refreshOutputSize {}
+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {}
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny {}
+ (void)injectMouseWheelY:(int)dy {}
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {}
+ (void)toggleStretchFullscreen {}
+ (void)requestQuit {}
+ (NSString *)liveDiagnosticsSummary { return @"krkrsdl2 原生内核未启用"; }

@end

#endif
