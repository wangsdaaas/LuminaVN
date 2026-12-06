#import "OnsYuriBridge.h"
#import <UIKit/UIKit.h>

#if defined(LUMINA_HAS_ONSYURI) && LUMINA_HAS_ONSYURI

#ifndef SDL_MAIN_HANDLED
#define SDL_MAIN_HANDLED 1
#endif
#include <SDL2/SDL.h>
#include <onsyuri/LuminaOnsCompat.hpp>
#include <onsyuri/ONScripter.h>
#include <onsyuri/gbk2utf16.h>
#include <onsyuri/sjis2utf16.h>
#include <new>
#include <string>

// Globals expected by OnscripterYuri core translation units (including builtin snow/oldmovie layers)
ONScripter ons;
Coding2UTF16 *coding2utf16 = NULL;
std::string g_stdoutpath = "";
std::string g_stderrpath = "";

// Video playback hook referenced by ONScripter_sound.cpp on iOS
extern "C" void playVideoIOS(const char *filename, bool click_flag, bool loop_flag) {
    (void)filename;
    (void)click_flag;
    (void)loop_flag;
}

static ONScripter *gActiveOns = nullptr;
static BOOL gIsRunning = NO;

static void luminaResolvePixelCoords(double nx, double ny, Sint32 *outX, Sint32 *outY) {
    int w = 1280;
    int h = 720;
    if (gActiveOns != nullptr) {
        gActiveOns->luminaGetOutputSize(&w, &h);
    }
    if (w <= 0) w = 1280;
    if (h <= 0) h = 720;
    double cx = nx < 0.0 ? 0.0 : (nx > 1.0 ? 1.0 : nx);
    double cy = ny < 0.0 ? 0.0 : (ny > 1.0 ? 1.0 : ny);
    *outX = (Sint32)(cx * (double)w);
    *outY = (Sint32)(cy * (double)h);
}

@implementation LuminaOnsYuriBridge

+ (BOOL)isAvailable {
    return YES;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
        fallbackFontPath:(nullable NSString *)fallbackFontPath
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    if (gIsRunning) {
        if (completion) completion(@"已有游戏正在运行中。");
        return;
    }
    gIsRunning = YES;

    // Schedule onto next main runloop turn so SwiftUI finishes presenting / locking orientation first
    dispatch_async(dispatch_get_main_queue(), ^{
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

        SDL_SetMainReady();
        // Prevent SDL2 from synthesizing duplicate mouse events from native iOS touch events
        SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
        SDL_SetHint(SDL_HINT_MOUSE_TOUCH_EVENTS, "0");
        SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "1");
        SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "2");

        // Configure script character encoding
        if (coding2utf16 != NULL) {
            delete coding2utf16;
            coding2utf16 = NULL;
        }
        NSString *lowerEnc = [encoding lowercaseString];
        if ([lowerEnc isEqualToString:@"shift_jis"] || [lowerEnc isEqualToString:@"sjis"]) {
            coding2utf16 = new SJIS2UTF16();
        } else if ([lowerEnc isEqualToString:@"utf8"]) {
            coding2utf16 = new GBK2UTF16();
            coding2utf16->force_utf8 = true;
        } else {
            // Default to GBK2UTF16 (handles GBK and auto UTF-8 in OnscripterYuri)
            coding2utf16 = new GBK2UTF16();
        }

        // Re-construct global `ons` fresh for each game session so builtin layers always see the active instance
        ons.~ONScripter();
        new (&ons) ONScripter();
        gActiveOns = &ons;

        try {
            ons.setArchivePath([gameRoot fileSystemRepresentation]);
            ons.setSaveDir([saveDir fileSystemRepresentation]);

            // Only override font when the game folder itself does not ship default.ttf
            NSString *gameFont = [gameRoot stringByAppendingPathComponent:@"default.ttf"];
            if (![[NSFileManager defaultManager] fileExistsAtPath:gameFont] && fallbackFontPath.length > 0) {
                ons.setFontFile([fallbackFontPath fileSystemRepresentation]);
            }

            ons.enableButtonShortCut();
            ons.setFullscreenMode(stretchFullscreen ? 2 : 1);

            if (ons.openScript() != 0) {
                errorMsg = @"无法打开 ONScripter 脚本文件（请检查 nscript.dat / 0.txt / 00.txt 及编码设置）。";
            } else if (ons.init() != 0) {
                errorMsg = @"OnscripterYuri 初始化失败（请检查游戏资源或默认字体）。";
            } else {
                ons.executeLabel();
            }
        } catch (const LuminaOnsExitSignal &sig) {
            if (sig.code != 0) {
                errorMsg = [NSString stringWithFormat:@"引擎退出（状态码 %d）。若提示缺少字体或编码异常，可在游戏详情中切换编码重试。", sig.code];
            }
        } catch (const std::exception &ex) {
            errorMsg = [NSString stringWithFormat:@"引擎异常：%s", ex.what()];
        } catch (...) {
            errorMsg = @"引擎运行遇到未知异常。";
        }

        // Guarantee full SDL cleanup even if exited early via exception
        gActiveOns = nullptr;
        try {
            ons.luminaQuit();
        } catch (...) {
            SDL_Quit();
        }

        if (coding2utf16 != NULL) {
            delete coding2utf16;
            coding2utf16 = NULL;
        }

        gIsRunning = NO;

        if (previousKeyWindow) {
            [previousKeyWindow makeKeyAndVisible];
        }
        if (completion) {
            completion(errorMsg);
        }
    });
}

+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {
    if (!gIsRunning || gActiveOns == nullptr) return;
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
    if (!gIsRunning || gActiveOns == nullptr) return;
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
    if (!gIsRunning || gActiveOns == nullptr) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_MOUSEWHEEL;
    ev.wheel.timestamp = SDL_GetTicks();
    ev.wheel.y = dy;
    SDL_PushEvent(&ev);
}

+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {
    if (!gIsRunning || gActiveOns == nullptr) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = down ? SDL_KEYDOWN : SDL_KEYUP;
    ev.key.timestamp = SDL_GetTicks();
    ev.key.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.key.keysym.sym = (SDL_Keycode)sdlKeySym;
    SDL_PushEvent(&ev);
}

+ (void)toggleStretchFullscreen {
    if (!gIsRunning || gActiveOns == nullptr) return;
    [self injectKeySym:SDLK_F10 down:YES];
    [self injectKeySym:SDLK_F10 down:NO];
}

+ (void)requestQuit {
    if (!gIsRunning) return;
    SDL_Event ev;
    SDL_zero(ev);
    ev.type = SDL_QUIT;
    SDL_PushEvent(&ev);
}

@end

#else

@implementation LuminaOnsYuriBridge

+ (BOOL)isAvailable {
    return NO;
}

+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
        fallbackFontPath:(nullable NSString *)fallbackFontPath
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion {
    if (completion) completion(@"当前构建未启用 OnscripterYuri 原生 C++ 内核。");
}

+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny {}
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny {}
+ (void)injectMouseWheelY:(int)dy {}
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down {}
+ (void)toggleStretchFullscreen {}
+ (void)requestQuit {}

@end

#endif
