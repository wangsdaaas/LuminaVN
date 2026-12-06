#!/usr/bin/env bash
set -euo pipefail

# Builds native iOS ARM64 static libraries for:
# - SDL2 (patched for UIWindowScene on iOS 13+ / SwiftUI compatibility)
# - SDL2_image (Apple ImageIO backend)
# - SDL2_ttf (vendored FreeType)
# - SDL2_mixer (built-in stb_vorbis + dr_mp3 + WAV)
# - Lua 5.4
# - OnscripterYuri (upstream C++ engine, Metal via SDL2 Renderer, safe C++ exit unwind)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${ROOT_DIR}/.thirdparty_build"
OUT_DIR="${ROOT_DIR}/LuminaVN/Vendor/OnsYuri"
OUT_INC="${OUT_DIR}/include"
OUT_LIB="${OUT_DIR}/lib"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_MIN="16.0"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

echo "==> Building OnscripterYuri iOS ARM64 dependencies"
echo "    SDK: ${SDK_PATH}"
echo "    OUT: ${OUT_DIR}"

mkdir -p "${WORK_DIR}/src" "${WORK_DIR}/build" "${OUT_INC}" "${OUT_LIB}"

COMMON_CMAKE_ARGS=(
  -G Ninja
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT="${SDK_PATH}"
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_MIN}"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX="${OUT_DIR}"
  -DCMAKE_PREFIX_PATH="${OUT_DIR}"
  -DCMAKE_FIND_ROOT_PATH="${OUT_DIR}"
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
  -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
)

clone_if_needed() {
  local repo="$1"
  local branch="$2"
  local dest="$3"
  local extra="${4:-}"
  if [ ! -d "${dest}" ]; then
    echo "==> Cloning ${repo} (${branch})"
    git clone --depth 1 --branch "${branch}" ${extra} "${repo}" "${dest}"
  fi
}

# 1. SDL2
clone_if_needed "https://github.com/libsdl-org/SDL.git" "release-2.30.11" "${WORK_DIR}/src/SDL"

# Patch SDL_uikitwindow.m to bind UIWindow to active UIWindowScene (critical for SwiftUI iOS 16-26)
python3 - "${WORK_DIR}/src/SDL/src/video/uikit/SDL_uikitwindow.m" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read()
marker = 'uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];'
patch = '''uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];
        if (@available(iOS 13.0, *)) {
            UIWindowScene *activeScene = nil;
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]]) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    if (ws.activationState == UISceneActivationStateForegroundActive) {
                        activeScene = ws;
                        break;
                    }
                    if (!activeScene) activeScene = ws;
                }
            }
            if (activeScene) {
                uiwindow.windowScene = activeScene;
                uiwindow.frame = activeScene.coordinateSpace.bounds;
            }
            uiwindow.windowLevel = UIWindowLevelNormal + 1;
        }'''
if 'activeScene' not in txt:
    assert marker in txt, f"Marker not found in {p}"
    txt = txt.replace(marker, patch, 1)
    open(p, 'w', encoding='utf-8').write(txt)
    print("Patched SDL_uikitwindow.m for UIWindowScene.")
PYEOF

echo "==> Building SDL2..."
cmake -S "${WORK_DIR}/src/SDL" -B "${WORK_DIR}/build/sdl2" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL_SHARED=OFF \
  -DSDL_STATIC=ON \
  -DSDL_TEST=OFF \
  -DSDL_HIDAPI=OFF
cmake --build "${WORK_DIR}/build/sdl2" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2"

# 2. SDL2_image (Apple ImageIO backend -> PNG/JPG/BMP/GIF/WebP natively)
clone_if_needed "https://github.com/libsdl-org/SDL_image.git" "release-2.8.8" "${WORK_DIR}/src/SDL_image"

echo "==> Building SDL2_image..."
cmake -S "${WORK_DIR}/src/SDL_image" -B "${WORK_DIR}/build/sdl2_image" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2IMAGE_BACKEND_IMAGEIO=ON \
  -DSDL2IMAGE_BACKEND_STB=OFF \
  -DSDL2IMAGE_DEPS_SHARED=OFF \
  -DSDL2IMAGE_AVIF=OFF \
  -DSDL2IMAGE_JXL=OFF \
  -DSDL2IMAGE_TIF=OFF \
  -DSDL2IMAGE_WEBP=OFF \
  -DSDL2IMAGE_SAMPLES=OFF \
  -DSDL2IMAGE_TESTS=OFF
cmake --build "${WORK_DIR}/build/sdl2_image" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_image"

# 3. SDL2_ttf (vendored FreeType)
clone_if_needed "https://github.com/libsdl-org/SDL_ttf.git" "release-2.24.0" "${WORK_DIR}/src/SDL_ttf" "--recurse-submodules"

echo "==> Building SDL2_ttf + vendored FreeType..."
cmake -S "${WORK_DIR}/src/SDL_ttf" -B "${WORK_DIR}/build/sdl2_ttf" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2TTF_VENDORED=ON \
  -DSDL2TTF_HARFBUZZ=OFF \
  -DSDL2TTF_PLUTOSVG=OFF \
  -DSDL2TTF_SAMPLES=OFF \
  -DFT_DISABLE_PNG=TRUE \
  -DFT_DISABLE_BROTLI=TRUE \
  -DFT_DISABLE_HARFBUZZ=TRUE \
  -DFT_DISABLE_BZIP2=TRUE
cmake --build "${WORK_DIR}/build/sdl2_ttf" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_ttf"
# Ensure vendored libfreetype.a is copied into OUT_LIB if install did not place it there
find "${WORK_DIR}/build/sdl2_ttf" -name "libfreetype*.a" -exec cp -f {} "${OUT_LIB}/libfreetype.a" \;

# 4. SDL2_mixer (built-in stb_vorbis + dr_mp3 + WAV)
clone_if_needed "https://github.com/libsdl-org/SDL_mixer.git" "release-2.8.1" "${WORK_DIR}/src/SDL_mixer"

echo "==> Building SDL2_mixer..."
cmake -S "${WORK_DIR}/src/SDL_mixer" -B "${WORK_DIR}/build/sdl2_mixer" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2MIXER_VENDORED=OFF \
  -DSDL2MIXER_DEPS_SHARED=OFF \
  -DSDL2MIXER_VORBIS=STB \
  -DSDL2MIXER_MP3=ON \
  -DSDL2MIXER_MP3_DRMP3=ON \
  -DSDL2MIXER_MP3_MPG123=OFF \
  -DSDL2MIXER_FLAC=OFF \
  -DSDL2MIXER_MOD=OFF \
  -DSDL2MIXER_MIDI=OFF \
  -DSDL2MIXER_OPUS=OFF \
  -DSDL2MIXER_WAVPACK=OFF \
  -DSDL2MIXER_GME=OFF \
  -DSDL2MIXER_SAMPLES=OFF \
  -DSDL2MIXER_CMD=OFF
cmake --build "${WORK_DIR}/build/sdl2_mixer" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_mixer"

# 5. Lua 5.4.7 static library
clone_if_needed "https://github.com/lua/lua.git" "v5.4.7" "${WORK_DIR}/src/lua"

echo "==> Building Lua 5.4.7..."
mkdir -p "${WORK_DIR}/build/lua" "${OUT_INC}/lua"
CC="$(xcrun --sdk iphoneos --find clang)"
CXX="$(xcrun --sdk iphoneos --find clang++)"
AR="$(xcrun --sdk iphoneos --find ar)"
LUA_CFLAGS=(-arch arm64 -isysroot "${SDK_PATH}" -miphoneos-version-min="${IOS_MIN}" -O2 -DLUA_USE_IOS)

LUA_OBJS=()
for cfile in "${WORK_DIR}/src/lua"/*.c; do
  base="$(basename "${cfile}")"
  case "${base}" in
    lua.c|luac.c|onelua.c|ltests.c) continue ;;
  esac
  obj="${WORK_DIR}/build/lua/${base%.c}.o"
  "${CC}" "${LUA_CFLAGS[@]}" -c "${cfile}" -o "${obj}"
  LUA_OBJS+=("${obj}")
done
"${AR}" rcs "${OUT_LIB}/liblua.a" "${LUA_OBJS[@]}"
cp -f "${WORK_DIR}/src/lua"/*.h "${OUT_INC}/lua/"
cat > "${OUT_INC}/lua/lua.hpp" <<'EOF'
extern "C" {
#include "lua.h"
#include "lualib.h"
#include "lauxlib.h"
}
EOF

# 6. OnscripterYuri C++ static library
clone_if_needed "https://github.com/YuriSizuku/OnscripterYuri.git" "master" "${WORK_DIR}/src/OnscripterYuri"

# Create compatibility header (safe C++ exception unwind instead of process exit())
cat > "${WORK_DIR}/build/LuminaOnsCompat.hpp" <<'EOF'
#pragma once
#include <exception>

struct LuminaOnsExitSignal : public std::exception {
    int code;
    explicit LuminaOnsExitSignal(int c) : code(c) {}
    const char *what() const noexcept override { return "LuminaOnsExitSignal"; }
};

inline void lumina_ons_safe_exit(int code) {
    throw LuminaOnsExitSignal(code);
}
EOF

# Patch OnscripterYuri for iOS virtual mouse support, clean window destroy, runtime stretch toggle, and safe exit()
python3 - "${WORK_DIR}/src/OnscripterYuri/src/onsyuri" <<'PYEOF'
import os, re, sys
src_dir = sys.argv[1]

# 0. Replace direct exit(...) calls in OnscripterYuri .cpp files with lumina_ons_safe_exit(...)
for root_d, _, files in os.walk(src_dir):
    for fn in files:
        if not fn.endswith('.cpp') or fn == 'onscripter_main.cpp':
            continue
        fp = os.path.join(root_d, fn)
        txt = open(fp, encoding='utf-8', errors='replace').read()
        patched = re.sub(r'(?<![A-Za-z0-9_.\->])exit\s*\(', 'lumina_ons_safe_exit(', txt)
        if patched != txt:
            open(fp, 'w', encoding='utf-8').write(patched)
            print("Patched safe exit in", fn)

# 1. Enable SDL_MOUSEMOTION / SDL_MOUSEBUTTONDOWN / SDL_MOUSEBUTTONUP / SDL_MOUSEWHEEL on iOS
ev_path = os.path.join(src_dir, 'ONScripter_event.cpp')
ev = open(ev_path, encoding='utf-8', errors='replace').read()
old_guard = '#if !defined(ANDROID) && !defined(IOS) && !defined(WINRT)'
new_guard = '#if !defined(ANDROID) && !defined(WINRT)'
if old_guard in ev:
    ev = ev.replace(old_guard, new_guard, 1)
    print("Patched ONScripter_event.cpp to accept mouse/wheel events on iOS.")

old_f10 = 'stretch_mode = !fullscreen_mode;'
new_f10 = 'stretch_mode = !stretch_mode; calcRenderRect(); repaintCommand();'
if old_f10 in ev:
    ev = ev.replace(old_f10, new_f10, 1)
    print("Patched ONScripter_event.cpp F10 stretch toggle.")
open(ev_path, 'w', encoding='utf-8').write(ev)

# 1b. Fix upstream OnscripterYuri typo in playAVI() where loop_flag is undeclared on iOS
snd_path = os.path.join(src_dir, 'ONScripter_sound.cpp')
snd = open(snd_path, encoding='utf-8', errors='replace').read()
avi_idx = snd.find('ONScripter::playAVI(')
if avi_idx != -1:
    head = snd[:avi_idx]
    tail = snd[avi_idx:].replace('playVideoIOS(absolute_filename, click_flag, loop_flag);', 'playVideoIOS(absolute_filename, click_flag, false);', 1)
    open(snd_path, 'w', encoding='utf-8').write(head + tail)
    print("Patched ONScripter_sound.cpp playAVI iOS loop_flag typo.")

# 2. Ensure ONScripter::quit() is idempotent, destroys SDL_Window cleanly, and expose public Lumina helpers
ons_h_path = os.path.join(src_dir, 'ONScripter.h')
ons_h = open(ons_h_path, encoding='utf-8', errors='replace').read()
if 'luminaGetOutputSize' not in ons_h:
    target = 'void setFullscreenMode(int mode=0);'
    inject = '''void setFullscreenMode(int mode=0);
    bool lumina_did_quit = false;
    void luminaQuit();
    void luminaGetOutputSize(int *outW, int *outH);'''
    assert target in ons_h, "void setFullscreenMode(int mode=0); not found in ONScripter.h"
    ons_h = ons_h.replace(target, inject, 1)
    open(ons_h_path, 'w', encoding='utf-8').write(ons_h)
    print("Patched ONScripter.h with public Lumina helper declarations.")

ons_cpp_path = os.path.join(src_dir, 'ONScripter.cpp')
ons_cpp = open(ons_cpp_path, encoding='utf-8', errors='replace').read()
if 'luminaGetOutputSize' not in ons_cpp:
    old_quit_hdr = 'void ONScripter::quit()\n{'
    new_quit_hdr = 'void ONScripter::quit()\n{\n    if (lumina_did_quit) return;\n    lumina_did_quit = true;'
    if old_quit_hdr in ons_cpp:
        ons_cpp = ons_cpp.replace(old_quit_hdr, new_quit_hdr, 1)
    old_quit = '    SDL_DestroyRenderer(renderer);\n    SDL_Quit();'
    new_quit = '''    if (renderer) { SDL_DestroyRenderer(renderer); renderer = NULL; }
    if (window) { SDL_DestroyWindow(window); window = NULL; }
    SDL_Quit();'''
    if old_quit in ons_cpp:
        ons_cpp = ons_cpp.replace(old_quit, new_quit, 1)
    ons_cpp += '''

void ONScripter::luminaQuit() {
    quit();
}

void ONScripter::luminaGetOutputSize(int *outW, int *outH) {
    if (outW) *outW = device_width > 0 ? device_width : screen_device_width;
    if (outH) *outH = device_height > 0 ? device_height : screen_device_height;
}
'''
    open(ons_cpp_path, 'w', encoding='utf-8').write(ons_cpp)
    print("Patched ONScripter.cpp quit() and Lumina helpers.")
PYEOF

echo "==> Building OnscripterYuri C++ core..."
mkdir -p "${WORK_DIR}/build/onsyuri" "${OUT_INC}/onsyuri"
ONSYURI_SRC="${WORK_DIR}/src/OnscripterYuri/src/onsyuri"

ONSYURI_FILES=(
  AnimationInfo.cpp
  coding2utf16.cpp
  DirectReader.cpp
  DirtyRect.cpp
  FontInfo.cpp
  gbk2utf16.cpp
  LUAHandler.cpp
  NsaReader.cpp
  ONScripter.cpp
  ONScripter_animation.cpp
  ONScripter_command.cpp
  ONScripter_effect.cpp
  ONScripter_effect_breakup.cpp
  ONScripter_event.cpp
  ONScripter_file.cpp
  ONScripter_file2.cpp
  ONScripter_image.cpp
  ONScripter_lut.cpp
  ONScripter_rmenu.cpp
  ONScripter_sound.cpp
  ONScripter_text.cpp
  Parallel.cpp
  resize_image.cpp
  SarReader.cpp
  ScriptHandler.cpp
  ScriptParser.cpp
  ScriptParser_command.cpp
  sjis2utf16.cpp
  builtin_dll/layer_oldmovie.cpp
  builtin_dll/layer_snow.cpp
  builtin_dll/ONScripter_effect_cascade.cpp
  builtin_dll/ONScripter_effect_trig.cpp
)

ONSYURI_CXXFLAGS=(
  -arch arm64
  -isysroot "${SDK_PATH}"
  -miphoneos-version-min="${IOS_MIN}"
  -std=c++14
  -O2
  -fexceptions
  -Wno-deprecated-declarations
  -Wno-invalid-source-encoding
  -Wno-writable-strings
  -DIOS
  -DUTF8_FILESYSTEM
  -DUSE_LUA
  -DUSE_BUILTIN_LAYER_EFFECTS
  -DENABLE_1BYTE_CHAR
  -DUSE_PARALLEL
  -DSDL_MAIN_HANDLED
  -I"${ONSYURI_SRC}"
  -I"${OUT_INC}"
  -I"${OUT_INC}/SDL2"
  -I"${OUT_INC}/lua"
  -include "${WORK_DIR}/build/LuminaOnsCompat.hpp"
)

ONSYURI_OBJS=()
for rel in "${ONSYURI_FILES[@]}"; do
  safe_name="${rel//\//_}"
  obj="${WORK_DIR}/build/onsyuri/${safe_name%.cpp}.o"
  "${CXX}" "${ONSYURI_CXXFLAGS[@]}" -c "${ONSYURI_SRC}/${rel}" -o "${obj}"
  ONSYURI_OBJS+=("${obj}")
done
"${AR}" rcs "${OUT_LIB}/libonsyuri.a" "${ONSYURI_OBJS[@]}"

# Copy needed headers for OnsYuriBridge.mm
cp -f "${ONSYURI_SRC}"/*.h "${OUT_INC}/onsyuri/"
cp -f "${WORK_DIR}/build/LuminaOnsCompat.hpp" "${OUT_INC}/onsyuri/"

# Remove libSDL2main.a if installed so SwiftUI @main stays the sole entry point
rm -f "${OUT_LIB}/libSDL2main.a"

# Normalize static library names in case CMake appended -static suffixes
normalize_lib() {
  local want="$1"
  local pattern="$2"
  if [ ! -f "${OUT_LIB}/${want}" ]; then
    local found
    found="$(find "${OUT_LIB}" -maxdepth 1 -name "${pattern}" | head -n 1 || true)"
    if [ -n "${found}" ]; then
      cp -f "${found}" "${OUT_LIB}/${want}"
    fi
  fi
}
normalize_lib "libSDL2.a" "libSDL2*.a"
normalize_lib "libSDL2_image.a" "libSDL2_image*.a"
normalize_lib "libSDL2_ttf.a" "libSDL2_ttf*.a"
normalize_lib "libSDL2_mixer.a" "libSDL2_mixer*.a"
normalize_lib "libfreetype.a" "libfreetype*.a"

echo "==> Successfully built all OnscripterYuri iOS static libraries:"
ls -lh "${OUT_LIB}"/*.a
