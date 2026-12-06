#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LuminaOnsYuriBridge : NSObject

/// Returns YES if native C++ OnscripterYuri static libraries are linked into this build.
+ (BOOL)isAvailable;

/// Launches a game directory using the full native C++ OnscripterYuri + SDL2 (Metal) engine.
/// Must be called on the main thread; schedules execution on NSRunLoop (not blocking dispatch_get_main_queue).
/// `onWindowReady` fires right after SDL2 creates the native UIWindow so UI overlays can attach directly onto it.
+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
       fallbackFontPaths:(NSArray<NSString *> *)fallbackFontPaths
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
           onWindowReady:(void (^ _Nullable)(UIWindow *sdlWindow))onWindowReady
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion;

/// Refreshes cached Metal renderer output pixel dimensions (call on main thread after layout/resize).
+ (void)refreshOutputSize;

/// Injects normalized [0..1] mouse motion into SDL2 (maps to exact Metal renderer pixel coordinates).
+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny;

/// Injects mouse button press/release (button: 1 = Left, 3 = Right) at normalized [0..1] coordinates.
/// Thread-safe: may be called from main thread or background timer queue.
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny;

/// Injects mouse wheel delta (y > 0 scrolls up / opens backlog; y < 0 scrolls down / advances).
+ (void)injectMouseWheelY:(int)dy;

/// Injects an SDL keycode press/release (e.g. 0x400000E0 = SDLK_LCTRL skip, 27 = ESC menu, 97 = 'a' auto, 13 = Enter).
/// Thread-safe: may be called from main thread or background timer queue.
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down;

/// Toggles between full-screen stretch and natural aspect ratio live while running.
+ (void)toggleStretchFullscreen;

/// Requests a clean exit back to the SwiftUI library without terminating the iOS app.
+ (void)requestQuit;

/// Returns a live audio/rendering diagnostic summary for the running OnscripterYuri session.
+ (NSString *)liveDiagnosticsSummary;

@end

NS_ASSUME_NONNULL_END
