#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LuminaKrkrBridge : NSObject

/// Returns YES if native C++ krkrsdl2 static libraries are linked into this build.
+ (BOOL)isAvailable;

/// Last recorded stage if this game's previous native session did not return to the host.
+ (nullable NSString *)interruptedLaunchStageInSaveDir:(NSString *)saveDir
    NS_SWIFT_NAME(interruptedLaunchStage(inSaveDir:));

/// Last native startup log snapshot from an interrupted session, when available.
+ (nullable NSString *)interruptedLaunchLogInSaveDir:(NSString *)saveDir
    NS_SWIFT_NAME(interruptedLaunchLog(inSaveDir:));

/// Launches a KiriKiri2 / KiriKiriZ / Kirikiroid2 game using native C++ krkrsdl2 + FAudio + SDL2 (Metal).
/// `entryPath` is the resolved startup directory or .xp3 archive (e.g. 启动游戏.xp3 / data.xp3 / data/).
/// Must be called on the main thread; schedules execution on NSRunLoop so dispatch_get_main_queue() stays unblocked.
+ (void)launchGameAtPath:(NSString *)gameRoot
               entryPath:(NSString *)entryPath
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion;

/// Refreshes cached window / logical / renderer dimensions (call on main thread after layout/resize).
+ (void)refreshOutputSize;

/// Injects normalized [0..1] mouse motion into SDL2 (maps cleanly through SDL_RenderSetLogicalSize or stretch).
+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny;

/// Injects mouse button press/release (button: 1 = Left, 3 = Right) at normalized [0..1] coordinates.
/// Thread-safe: may be called from main thread or background timer queue.
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny;

/// Injects mouse wheel delta (y > 0 scrolls up / backlog; y < 0 scrolls down / advance).
+ (void)injectMouseWheelY:(int)dy;

/// Injects an SDL keycode press/release (e.g. 0x400000E0 = SDLK_LCTRL skip, 27 = ESC, 97 = 'a' auto).
/// Thread-safe: may be called from main thread or background timer queue.
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down;

/// Toggles between stretched fullscreen and natural aspect ratio live while running.
+ (void)toggleStretchFullscreen;

/// Requests an immediate clean exit back to the SwiftUI library without terminating the iOS app.
+ (void)requestQuit;

/// Returns a live audio/rendering/log diagnostic summary for the running KiriKiri session.
+ (NSString *)liveDiagnosticsSummary;

@end

NS_ASSUME_NONNULL_END
