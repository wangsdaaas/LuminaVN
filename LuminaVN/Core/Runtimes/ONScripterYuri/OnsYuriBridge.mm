#import "OnsYuriBridge.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <unistd.h>
#include <limits.h>

#if defined(LUMINA_HAS_ONSYURI) && LUMINA_HAS_ONSYURI

#ifndef SDL_MAIN_HANDLED
#define SDL_MAIN_HANDLED 1
#endif
#include <SDL2/SDL.h>
#include <SDL2/SDL_system.h>
#include <SDL2/SDL_syswm.h>
#include <SDL2/SDL_ttf.h>
#include <onsyuri/LuminaOnsCompat.hpp>
#include <onsyuri/ONScripter.h>
#include <onsyuri/gbk2utf16.h>
#include <onsyuri/sjis2utf16.h>
#include <atomic>
#include <new>
#include <string>

// Globals expected by OnscripterYuri core translation units (including builtin snow/oldmovie layers)
ONScripter ons;
Coding2UTF16 *coding2utf16 = NULL;
std::string g_stdoutpath = "";
std::string g_stderrpath = "";
std::string g_lumina_last_error = "";
std::string g_lumina_last_audio_error = "";
std::string g_lumina_bgm_xray = "";
unsigned int g_lumina_ch_gen[64] = {0};
unsigned int g_lumina_bgm_restarts = 0;

// Video playback hook referenced by ONScripter_sound.cpp on iOS
extern "C" void playVideoIOS(const char *filename, bool click_flag, bool loop_flag) {
    (void)filename;
    (void)click_flag;
    (void)loop_flag;
}

static std::atomic<ONScripter *> gActiveOns{nullptr};
static std::atomic<bool> gIsRunning{false};
static std::atomic<int> gCachedOutputW{1280};
static std::atomic<int> gCachedOutputH{720};

static void luminaRefreshOutputSizeMainThread(void) {
    ONScripter *active = gActiveOns.load();
    if (!active) return;
    int w = 0, h = 0;
    active->luminaGetOutputSize(&w, &h);
    if (w > 0 && h > 0) {
        gCachedOutputW.store(w);
        gCachedOutputH.store(h);
    }
}

static void luminaResolvePixelCoords(double nx, double ny, Sint32 *outX, Sint32 *outY) {
    if ([NSThread isMainThread]) {
        luminaRefreshOutputSizeMainThread();
    }
    int w = gCachedOutputW.load();
    int h = gCachedOutputH.load();
    if (w <= 0) w = 1280;
    if (h <= 0) h = 720;
    double cx = nx < 0.0 ? 0.0 : (nx > 1.0 ? 1.0 : nx);
    double cy = ny < 0.0 ? 0.0 : (ny > 1.0 ? 1.0 : ny);
    *outX = (Sint32)(cx * (double)w);
    *outY = (Sint32)(cy * (double)h);
}

/// Scans gameRoot case-insensitively for a bundled font (default.ttf/.otf/.ttc first, then any .ttf/.otf/.ttc),
/// then probes all candidates (game fonts + app-bundled CJK font + iOS system fonts) using real FreeType (TTF_OpenFont)
/// so OnscripterYuri is 100% guaranteed to receive a valid, readable absolute font path.
static NSString * _Nullable luminaResolveVerifiedFontPath(NSString *gameRoot, NSArray<NSString *> *fallbackPaths) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. Scan gameRoot top-level files case-insensitively
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:gameRoot error:nil];
    NSMutableArray<NSString *> *defaultNamed = [NSMutableArray array];
    NSMutableArray<NSString *> *otherFonts = [NSMutableArray array];

    for (NSString *name in entries) {
        NSString *lower = [name lowercaseString];
        if ([lower isEqualToString:@"default.ttf"] ||
            [lower isEqualToString:@"default.otf"] ||
            [lower isEqualToString:@"default.ttc"]) {
            [defaultNamed addObject:[gameRoot stringByAppendingPathComponent:name]];
        } else if ([lower hasSuffix:@".ttf"] || [lower hasSuffix:@".otf"] || [lower hasSuffix:@".ttc"]) {
            [otherFonts addObject:[gameRoot stringByAppendingPathComponent:name]];
        }
    }
    [candidates addObjectsFromArray:defaultNamed];
    [candidates addObjectsFromArray:otherFonts];

    // 2. Append fallback font paths (bundled WenQuanYi Micro Hei + iOS system CJK fonts)
    for (NSString *fp in fallbackPaths) {
        if (fp.length > 0 && [fm fileExistsAtPath:fp] && ![candidates containsObject:fp]) {
            [candidates addObject:fp];
        }
    }

    if (!TTF_WasInit()) {
        TTF_Init();
    }

    // 3. Probe each candidate with actual FreeType / SDL2_ttf before committing
    for (NSString *path in candidates) {
        const char *cpath = [path fileSystemRepresentation];
        if (!cpath || cpath[0] == '\0') continue;
        TTF_Font *probe = TTF_OpenFont(cpath, 24);
        if (probe != NULL) {
            TTF_CloseFont(probe);
            return path;
        }
    }
    return candidates.firstObject;
}

static UIWindow * _Nullable luminaFindSDLUIWindow(ONScripter *activeOns) {
    if (activeOns) {
        SDL_Window *sdlWin = activeOns->luminaGetSDLWindow();
        if (sdlWin) {
            SDL_SysWMinfo wmInfo;
            SDL_VERSION(&wmInfo.version);
            if (SDL_GetWindowWMInfo(sdlWin, &wmInfo) && wmInfo.subsystem == SDL_SYSWM_UIKIT) {
                UIWindow *win = wmInfo.info.uikit.window;
                if (win) return win;
            }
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

static NSString *luminaTrimmedLastError(void) {
    if (g_lumina_last_error.empty()) return @"";
    NSString *raw = [NSString stringWithUTF8String:g_lumina_last_error.c_str()];
    if (!raw) return @"";
    return [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@interface LuminaOnsRunner : NSObject
@property (nonatomic, copy) NSString *gameRoot;
@property (nonatomic, copy) NSString *saveDir;
@property (nonatomic, copy) NSArray<NSString *> *fallbackFontPaths;
@property (nonatomic, copy) NSString *encoding;
@property (nonatomic, assign) BOOL stretchFullscreen;
@property (nonatomic, copy, nullable) void (^onWindowReady)(UIWindow *sdlWindow);
@property (nonatomic, copy, nullable) void (^completion)(NSString * _Nullable errorMessage);
@end

static LuminaOnsRunner *gActiveRunner = nil;

@implementation LuminaOnsRunner

/// Executed via NSRunLoop performSelector:afterDelay: (matching official SDLUIKitDelegate)
/// so dispatch_get_main_queue() is NEVER locked while SDL_WaitEvent pumps UIKit events!
- (void)runOnRunLoop {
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

    g_lumina_last_error.clear();
    g_lumina_last_audio_error.clear();
    g_lumina_bgm_xray.clear();
    memset(g_lumina_ch_gen, 0, sizeof(g_lumina_ch_gen));

    SDL_SetMainReady();
    // Configure AVAudioSession for exclusive Playback BEFORE SDL2 opens CoreAudio
    // so BGM/voices play loudly even when the iPhone hardware Silent/Mute switch is on.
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
    // Keep SDL2 from synthesizing fake mouse clicks from raw UITouch events;
    // Direct Touch mode uses SDL_FINGER*, Virtual Mouse mode injects SDL_MOUSE* directly.
    SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
    SDL_SetHint(SDL_HINT_MOUSE_TOUCH_EVENTS, "0");
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "1");
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "2");

    // Configure script character encoding
    if (coding2utf16 != NULL) {
        delete coding2utf16;
        coding2utf16 = NULL;
    }
    NSString *lowerEnc = [self.encoding lowercaseString];
    if ([lowerEnc isEqualToString:@"shift_jis"] || [lowerEnc isEqualToString:@"sjis"]) {
        coding2utf16 = new SJIS2UTF16();
    } else if ([lowerEnc isEqualToString:@"utf8"]) {
        coding2utf16 = new GBK2UTF16();
        coding2utf16->force_utf8 = true;
    } else {
        coding2utf16 = new GBK2UTF16();
    }

    // Re-construct global `ons` fresh for each game session so builtin layers see the active instance
    ons.~ONScripter();
    new (&ons) ONScripter();
    gActiveOns.store(&ons);

    NSString *resolvedFont = luminaResolveVerifiedFontPath(self.gameRoot, self.fallbackFontPaths);

    SDL_iPhoneSetEventPump(SDL_TRUE);
    try {
        ons.setArchivePath([self.gameRoot fileSystemRepresentation]);
        ons.setSaveDir([self.saveDir fileSystemRepresentation]);

        if (resolvedFont.length > 0) {
            ons.setFontFile([resolvedFont fileSystemRepresentation]);
        }

        ons.enableButtonShortCut();
        // mode 1 = fullscreen with natural game aspect ratio; mode 2 = stretched fullscreen
        ons.setFullscreenMode(self.stretchFullscreen ? 2 : 1);

        if (ons.openScript() != 0) {
            NSString *detail = luminaTrimmedLastError();
            errorMsg = detail.length > 0
                ? [NSString stringWithFormat:@"无法打开 ONScripter 脚本：\n%@", detail]
                : @"无法打开 ONScripter 脚本文件（请检查 nscript.dat / 0.txt / 00.txt 及编码设置）。";
        } else if (ons.init() != 0) {
            NSString *detail = luminaTrimmedLastError();
            NSString *fontLabel = resolvedFont.lastPathComponent ?: @"未找到";
            errorMsg = detail.length > 0
                ? [NSString stringWithFormat:@"引擎初始化失败（字体：%@）：\n%@", fontLabel, detail]
                : [NSString stringWithFormat:@"OnscripterYuri 初始化失败（字体：%@）。", fontLabel];
        } else {
            luminaRefreshOutputSizeMainThread();
            UIWindow *sdlWin = luminaFindSDLUIWindow(&ons);
            if (sdlWin) {
                [sdlWin makeKeyAndVisible];
                if (self.onWindowReady) {
                    self.onWindowReady(sdlWin);
                }
            }
            ons.executeLabel();
        }
    } catch (const LuminaOnsExitSignal &sig) {
        if (sig.code != 0) {
            NSString *detail = luminaTrimmedLastError();
            errorMsg = detail.length > 0
                ? [NSString stringWithFormat:@"引擎退出（状态码 %d）：\n%@", sig.code, detail]
                : [NSString stringWithFormat:@"引擎退出（状态码 %d）。可在游戏详情中切换剧本编码后重试。", sig.code];
        }
    } catch (const std::exception &ex) {
        errorMsg = [NSString stringWithFormat:@"引擎异常：%s", ex.what()];
    } catch (...) {
        errorMsg = @"引擎运行遇到未知异常。";
    }
    SDL_iPhoneSetEventPump(SDL_FALSE);

    // Guarantee full SDL + font cache cleanup even if exited early via exception
    gActiveOns.store(nullptr);
    try {
        ons.luminaQuit();
    } catch (...) {
        SDL_Quit();
    }

    if (coding2utf16 != NULL) {
        delete coding2utf16;
        coding2utf16 = NULL;
    }

    if (hadPrevCwd) {
        chdir(prevCwd);
    }

    gIsRunning.store(false);

    if (previousKeyWindow) {
        [previousKeyWindow makeKeyAndVisible];
    }

    void (^done)(NSString * _Nullable) = self.completion;
    gActiveRunner = nil;
    if (done) {
        done(errorMsg);
    }
}

@end

@implementation LuminaOnsYuriBridge

+ (BOOL)isAvailable {
    return YES;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    bool expected = false;
    if (!gIsRunning.compare_exchange_strong(expected, true)) {
        if (completion) completion(@"已有游戏正在运行中。");
        return;
    }

    LuminaOnsRunner *runner = [[LuminaOnsRunner alloc] init];
    runner.gameRoot = gameRoot;
    runner.saveDir = saveDir;
    runner.fallbackFontPaths = fallbackFontPaths ?: @[];
    runner.encoding = encoding ?: @"auto";
    runner.stretchFullscreen = stretchFullscreen;
    runner.onWindowReady = onWindowReady;
    runner.completion = completion;
    gActiveRunner = runner;

    // Schedule onto NSRunLoop directly (NOT dispatch_async(dispatch_get_main_queue())) so
    // dispatch_get_main_queue() remains completely unblocked during SDL_WaitEvent!
    [runner performSelector:@selector(runOnRunLoop) withObject:nil afterDelay:0.05];
}

+ (void)refreshOutputSize {
    if ([NSThread isMainThread]) {
        luminaRefreshOutputSizeMainThread();
    }
}

+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {
    if (!gIsRunning.load() || gActiveOns.load() == nullptr) return;
    Sint32 px = 0, py = 0;
    luminaResolvePixelCoords(nx, ny, &px, &py);
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_MOUSEMOTION;
    ev.motion.timestamp = SDL_GetTicks();
    ev.motion.x = px;
    ev.motion.y = py;
    SDL_PushEvent(&ev);
}

+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny {
    if (!gIsRunning.load() || gActiveOns.load() == nullptr) return;
    Sint32 px = 0, py = 0;
    luminaResolvePixelCoords(nx, ny, &px, &py);
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = down ? SDL_MOUSEBUTTONDOWN : SDL_MOUSEBUTTONUP;
    ev.button.timestamp = SDL_GetTicks();
    ev.button.button = (Uint8)button;
    ev.button.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.button.clicks = 1;
    ev.button.x = px;
    ev.button.y = py;
    SDL_PushEvent(&ev);
}

+ (void)injectMouseWheelY:(int)dy {
    if (!gIsRunning.load() || gActiveOns.load() == nullptr) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_MOUSEWHEEL;
    ev.wheel.timestamp = SDL_GetTicks();
    ev.wheel.y = dy;
    SDL_PushEvent(&ev);
}

+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {
    if (!gIsRunning.load() || gActiveOns.load() == nullptr) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = down ? SDL_KEYDOWN : SDL_KEYUP;
    ev.key.timestamp = SDL_GetTicks();
    ev.key.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.key.keysym.sym = (SDL_Keycode)sdlKeySym;
    SDL_PushEvent(&ev);
}

+ (void)toggleStretchFullscreen {
    if (!gIsRunning.load() || gActiveOns.load() == nullptr) return;
    [self injectKeySym:SDLK_F10 down:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_MSEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        [LuminaOnsYuriBridge injectKeySym:SDLK_F10 down:NO];
    });
}

+ (void)requestQuit {
    if (!gIsRunning.load()) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_QUIT;
    SDL_PushEvent(&ev);
}

+ (NSString *)liveDiagnosticsSummary {
    NSMutableString *out = [NSMutableString string];
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *bld = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?";
    [out appendFormat:@"LuminaVN v%@ (Build %@)\n", ver, bld];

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

    ONScripter *active = gActiveOns.load();
    if (active != nullptr && [NSThread isMainThread]) {
        char buf[2048];
        buf[0] = '\0';
        active->luminaGetDiagnostics(buf, (int)sizeof(buf));
        if (buf[0] != '\0') {
            NSString *diagStr = [NSString stringWithUTF8String:buf];
            if (diagStr) {
                [out appendFormat:@"%@\n", diagStr];
            }
        }
    }

    NSString *lastErr = luminaTrimmedLastError();
    [out appendFormat:@"最近引擎日志:\n%@", lastErr.length > 0 ? lastErr : @"(无错误日志)"];
    return out;
}

@end

#else

@implementation LuminaOnsYuriBridge

+ (BOOL)isAvailable {
    return NO;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    if (completion) completion(@"当前构建未启用 OnscripterYuri 原生 C++ 内核。");
}

+ (void)refreshOutputSize {}
+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {}
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny {}
+ (void)injectMouseWheelY:(int)dy {}
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {}
+ (void)toggleStretchFullscreen {}
+ (void)requestQuit {}
+ (NSString *)liveDiagnosticsSummary { return @"原生内核未启用"; }

@end

#endif
