#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LuminaOnsYuriBridge : NSObject

/// Returns YES if native C++ OnscripterYuri static libraries are linked into this build.
+ (BOOL)isAvailable;

/// Launches a game directory using the full native C++ OnscripterYuri + SDL2 (Metal) engine.
/// Must be called on the main thread; returns asynchronously via completion when the game exits.
+ (void)launchGameAtPath:(NSString *)gameRoot
                 saveDir:(NSString *)saveDir
        fallbackFontPath:(nullable NSString *)fallbackFontPath
                encoding:(NSString *)encoding
       stretchFullscreen:(BOOL)stretchFullscreen
                  onExit:(void (^)(NSString * _Nullable errorMessage))completion;

/// Injects normalized [0..1] mouse motion into SDL2 (maps to exact Metal renderer pixel coordinates).
+ (void)injectMouseMoveNormX:(double)nx normY:(double)ny;

/// Injects mouse button press/release (button: 1 = Left, 3 = Right) at normalized [0..1] coordinates.
+ (void)injectMouseButton:(int)button down:(BOOL)down normX:(double)nx normY:(double)ny;

/// Injects mouse wheel delta (y > 0 scrolls up / opens backlog; y < 0 scrolls down / advances).
+ (void)injectMouseWheelY:(int)dy;

/// Injects an SDL keycode press/release (e.g. 0x400000E0 = SDLK_LCTRL skip, 27 = ESC menu, 97 = 'a' auto, 13 = Enter).
+ (void)injectKeySym:(int)sdlKeySym down:(BOOL)down;

/// Toggles between full-screen stretch and aspect-fit live while running.
+ (void)toggleStretchFullscreen;

/// Requests a clean exit back to the SwiftUI library without terminating the iOS app.
+ (void)requestQuit;

@end

NS_ASSUME_NONNULL_END
