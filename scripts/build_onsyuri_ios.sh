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

# Patch SDL_coreaudio.m so explicit AVAudioSessionCategoryPlayback does not force DuckOthers
python3 - "${WORK_DIR}/src/SDL/src/audio/coreaudio/SDL_coreaudio.m" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read()
old_duck = '''        if (category == AVAudioSessionCategoryPlayback ||
            category == AVAudioSessionCategoryPlayAndRecord) {
            options |= AVAudioSessionCategoryOptionDuckOthers;
        }'''
new_duck = '''        if ((category == AVAudioSessionCategoryPlayback && (options & AVAudioSessionCategoryOptionMixWithOthers)) ||
            category == AVAudioSessionCategoryPlayAndRecord) {
            options |= AVAudioSessionCategoryOptionDuckOthers;
        }'''
if 'options & AVAudioSessionCategoryOptionMixWithOthers' not in txt:
    assert old_duck in txt, f"DuckOthers block not found in {p}"
    txt = txt.replace(old_duck, new_duck, 1)
    open(p, 'w', encoding='utf-8').write(txt)
    print("Patched SDL_coreaudio.m for clean exclusive AVAudioSessionCategoryPlayback.")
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

# 2. SDL2_image (bit-exact stb_image for PNG/JPG + common BMP/GIF/TGA, avoiding ImageIO premultiplied-alpha/ColorSync bugs)
clone_if_needed "https://github.com/libsdl-org/SDL_image.git" "release-2.8.8" "${WORK_DIR}/src/SDL_image"

echo "==> Building SDL2_image (stb_image backend)..."
cmake -S "${WORK_DIR}/src/SDL_image" -B "${WORK_DIR}/build/sdl2_image" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2IMAGE_BACKEND_IMAGEIO=OFF \
  -DSDL2IMAGE_BACKEND_STB=ON \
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

# 4. SDL2_mixer (full vendored libogg + libvorbis/vorbisfile + libopus/opusfile + minimp3 + dr_flac + WAV)
clone_if_needed "https://github.com/libsdl-org/SDL_mixer.git" "release-2.8.1" "${WORK_DIR}/src/SDL_mixer"
git -C "${WORK_DIR}/src/SDL_mixer" submodule update --init --depth 1 external/ogg external/vorbis external/opus external/opusfile

echo "==> Building SDL2_mixer (libvorbis + libopus + minimp3 + dr_flac + WAV)..."
cmake -S "${WORK_DIR}/src/SDL_mixer" -B "${WORK_DIR}/build/sdl2_mixer" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2MIXER_VENDORED=ON \
  -DSDL2MIXER_DEPS_SHARED=OFF \
  -DSDL2MIXER_VORBIS=VORBISFILE \
  -DSDL2MIXER_OPUS=ON \
  -DSDL2MIXER_MP3=ON \
  -DSDL2MIXER_MP3_MINIMP3=ON \
  -DSDL2MIXER_MP3_MPG123=OFF \
  -DSDL2MIXER_FLAC=ON \
  -DSDL2MIXER_FLAC_DRFLAC=ON \
  -DSDL2MIXER_FLAC_LIBFLAC=OFF \
  -DSDL2MIXER_WAVE=ON \
  -DSDL2MIXER_MOD=OFF \
  -DSDL2MIXER_MIDI=OFF \
  -DSDL2MIXER_WAVPACK=OFF \
  -DSDL2MIXER_GME=OFF \
  -DSDL2MIXER_SAMPLES=OFF \
  -DSDL2MIXER_CMD=OFF \
  -DOPUS_DISABLE_INTRINSICS=ON \
  -DOPUS_BUILD_TESTING=OFF \
  -DOPUS_BUILD_PROGRAMS=OFF \
  -DOPUS_BUILD_FRAMEWORK=OFF \
  -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF \
  -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF \
  -DBUILD_FRAMEWORK=OFF
cmake --build "${WORK_DIR}/build/sdl2_mixer" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_mixer"
# Ensure all vendored codec static libraries are present in OUT_LIB
find "${WORK_DIR}/build/sdl2_mixer" -name "lib*.a" -exec cp -f {} "${OUT_LIB}/" \;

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

# Patch OnscripterYuri for iOS virtual mouse support, clean font loading, error capture, runtime stretch toggle, and safe exit()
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

# 0b. Capture utils::printError output into g_lumina_last_error so exact C++ errors surface on iOS
utils_h_path = os.path.join(src_dir, 'Utils.h')
utils_h = open(utils_h_path, encoding='utf-8', errors='replace').read()
if 'g_lumina_last_error' not in utils_h:
    old_ext = 'extern std::string g_stderrpath;'
    new_ext = 'extern std::string g_stderrpath;\nextern std::string g_lumina_last_error;'
    assert old_ext in utils_h, "g_stderrpath not found in Utils.h"
    utils_h = utils_h.replace(old_ext, new_ext, 1)

    old_pe = 'inline void printError(const char *format, ...){\n\t\tva_list ap;\n\t\tva_start(ap, format);'
    new_pe = '''inline void printError(const char *format, ...){
\t\tva_list ap;
\t\tva_start(ap, format);
\t\t{
\t\t\tchar lbuf[1024];
\t\t\tva_list ap_cap;
\t\t\tva_copy(ap_cap, ap);
\t\t\tint n = vsnprintf(lbuf, sizeof(lbuf), format, ap_cap);
\t\t\tva_end(ap_cap);
\t\t\tif (n > 0) {
\t\t\t\tg_lumina_last_error.append(lbuf, (size_t)(n < (int)sizeof(lbuf) ? n : (int)sizeof(lbuf) - 1));
\t\t\t\tif (g_lumina_last_error.size() > 1024) {
\t\t\t\t\tg_lumina_last_error.erase(0, g_lumina_last_error.size() - 1024);
\t\t\t\t}
\t\t\t}
\t\t}'''
    # Handle both LF and CRLF in Utils.h safely
    utils_h_lf = utils_h.replace('\r\n', '\n')
    assert old_pe in utils_h_lf, "printError marker not found in Utils.h"
    utils_h_lf = utils_h_lf.replace(old_pe, new_pe, 1)
    open(utils_h_path, 'w', encoding='utf-8').write(utils_h_lf)
    print("Patched Utils.h to capture printError into g_lumina_last_error.")

# 0c. Fix upstream FontInfo.cpp double-use of SDL_RWops with SDL_TRUE, key cache by path+size, and add clearFontCache()
font_h_path = os.path.join(src_dir, 'FontInfo.h')
font_h = open(font_h_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'clearFontCache' not in font_h:
    marker_fh = '    void *openFont( char *font_file, int ratio1, int ratio2 );'
    assert marker_fh in font_h, "openFont decl not found in FontInfo.h"
    font_h = font_h.replace(
        marker_fh,
        marker_fh + '\n    static void clearFontCache();',
        1
    )
    open(font_h_path, 'w', encoding='utf-8').write(font_h)
    print("Patched FontInfo.h with clearFontCache().")

font_cpp_path = os.path.join(src_dir, 'FontInfo.cpp')
font_cpp = open(font_cpp_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'clearFontCache' not in font_cpp:
    old_fc_struct = '''static struct FontContainer{
    FontContainer *next;
    int size;
    TTF_Font *font[2];'''
    new_fc_struct = '''static struct FontContainer{
    FontContainer *next;
    int size;
    char font_name[1024];
    TTF_Font *font[2];'''
    assert old_fc_struct in font_cpp, "FontContainer struct marker not found in FontInfo.cpp"
    font_cpp = font_cpp.replace(old_fc_struct, new_fc_struct, 1)

    old_fc_ctor = '''        size = 0;
        next = NULL;
        font[0] = font[1] = NULL;'''
    new_fc_ctor = '''        size = 0;
        font_name[0] = '\\0';
        next = NULL;
        font[0] = font[1] = NULL;'''
    assert old_fc_ctor in font_cpp, "FontContainer ctor marker not found in FontInfo.cpp"
    font_cpp = font_cpp.replace(old_fc_ctor, new_fc_ctor, 1)

    # Replace FontInfo::openFont completely with a leak-free, double-free-free implementation
    fn_start = font_cpp.find('void *FontInfo::openFont( char *font_file, int ratio1, int ratio2 )')
    fn_end = font_cpp.find('void FontInfo::setTateyokoMode(', fn_start)
    assert fn_start != -1 and fn_end != -1, "openFont bounds not found in FontInfo.cpp"
    replacement_open_font = '''void FontInfo::clearFontCache()
{
    FontContainer *fc = root_font_container.next;
    while (fc) {
        FontContainer *next = fc->next;
        if (fc->font[0]) { TTF_CloseFont(fc->font[0]); fc->font[0] = NULL; }
        if (fc->font[1]) { TTF_CloseFont(fc->font[1]); fc->font[1] = NULL; }
        delete fc;
        fc = next;
    }
    root_font_container.next = NULL;
    cache_font_file = NULL;
    font_cache = NULL;
    font_cache_size = 0;
}

void *FontInfo::openFont( char *font_file, int ratio1, int ratio2 )
{
    if ( font_file == NULL || font_file[0] == '\\0' ) return NULL;

    int font_size;
    if ( font_size_xy[0] < font_size_xy[1] )
        font_size = font_size_xy[0];
    else
        font_size = font_size_xy[1];
    if ( font_size < 1 ) font_size = 1;

    FontContainer *fc = &root_font_container;
    while( fc->next ){
        if ( fc->next->size == font_size &&
             fc->next->font[0] != NULL &&
             strcmp(fc->next->font_name, font_file) == 0 ) break;
        fc = fc->next;
    }
    if ( !fc->next ){
        int pt_size = font_size * ratio1 / ratio2;
        if ( pt_size < 1 ) pt_size = 1;

        bool useFile = (cache_font_file == NULL || font_cache == NULL || strcmp(cache_font_file, font_file) != 0);
        TTF_Font *f0 = NULL;
        TTF_Font *f1 = NULL;
        if (useFile) {
            f0 = TTF_OpenFont(font_file, pt_size);
            if (f0 != NULL) {
                f1 = TTF_OpenFont(font_file, pt_size);
            }
        } else {
            SDL_RWops *rw0 = SDL_RWFromConstMem(font_cache, font_cache_size);
            if (rw0) f0 = TTF_OpenFontRW(rw0, SDL_TRUE, pt_size);
            if (f0 != NULL) {
                SDL_RWops *rw1 = SDL_RWFromConstMem(font_cache, font_cache_size);
                if (rw1) f1 = TTF_OpenFontRW(rw1, SDL_TRUE, pt_size);
            }
        }

        if (f0 == NULL) {
            utils::printError("Open font[0] failed (%s, size=%d): %s\\n", font_file, pt_size, TTF_GetError());
            return NULL;
        }
        if (f1 == NULL) {
            utils::printError("Open font[1] failed (%s, size=%d): %s\\n", font_file, pt_size, TTF_GetError());
            TTF_CloseFont(f0);
            return NULL;
        }
        TTF_SetFontOutline(f1, 1);

        fc->next = new FontContainer();
        fc->next->size = font_size;
        strncpy(fc->next->font_name, font_file, sizeof(fc->next->font_name) - 1);
        fc->next->font_name[sizeof(fc->next->font_name) - 1] = '\\0';
        fc->next->font[0] = f0;
        fc->next->font[1] = f1;
    }

    ttf_font[0] = (void*)fc->next->font[0];
    ttf_font[1] = (void*)fc->next->font[1];

    return fc->next->font;
}

'''
    font_cpp = font_cpp[:fn_start] + replacement_open_font + font_cpp[fn_end:]
    open(font_cpp_path, 'w', encoding='utf-8').write(font_cpp)
    print("Patched FontInfo.cpp with safe independent TTF_OpenFont and clearFontCache().")

# 1. Enable SDL_MOUSEMOTION / SDL_MOUSEBUTTONDOWN / SDL_MOUSEBUTTONUP / SDL_MOUSEWHEEL on iOS,
#    unconditional F10 stretch toggle (with black-bar clear), and SDL_WINDOWEVENT_SIZE_CHANGED
ev_path = os.path.join(src_dir, 'ONScripter_event.cpp')
ev = open(ev_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_guard = '#if !defined(ANDROID) && !defined(IOS) && !defined(WINRT)'
new_guard = '#if !defined(ANDROID) && !defined(WINRT)'
if old_guard in ev:
    ev = ev.replace(old_guard, new_guard, 1)
    print("Patched ONScripter_event.cpp to accept mouse/wheel events on iOS.")

old_keyup_hdr = '    if ( event->type == SDL_KEYUP ){'
new_keyup_hdr = '''    if ( event->type == SDL_KEYUP ){
      if (event->keysym.sym == SDLK_F10) {
        stretch_mode = !stretch_mode;
        fullscreen_mode = true;
        calcRenderRect();
        SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
        SDL_RenderClear(renderer);
        repaintCommand();
        return false;
      }'''
if 'stretch_mode = !stretch_mode;' not in ev:
    assert old_keyup_hdr in ev, "SDL_KEYUP block not found in ONScripter_event.cpp"
    ev = ev.replace(old_keyup_hdr, new_keyup_hdr, 1)
    print("Patched ONScripter_event.cpp unconditional F10 stretch toggle.")

old_resize = '''              case SDL_WINDOWEVENT_RESIZED:
                  calcRenderRect();
                  repaintCommand();
                  break;'''
new_resize = '''              case SDL_WINDOWEVENT_SIZE_CHANGED:
              case SDL_WINDOWEVENT_RESIZED:
                  calcRenderRect();
                  SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
                  SDL_RenderClear(renderer);
                  repaintCommand();
                  break;'''
if 'SDL_WINDOWEVENT_SIZE_CHANGED' not in ev:
    assert old_resize in ev, "SDL_WINDOWEVENT_RESIZED block not found in ONScripter_event.cpp"
    ev = ev.replace(old_resize, new_resize, 1)
    print("Patched ONScripter_event.cpp SDL_WINDOWEVENT_SIZE_CHANGED handling.")

open(ev_path, 'w', encoding='utf-8').write(ev)

# 1b. Fix upstream OnscripterYuri playAVI() iOS loop_flag typo + improve music volume/hook & audio logging
snd_path = os.path.join(src_dir, 'ONScripter_sound.cpp')
snd = open(snd_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
avi_idx = snd.find('ONScripter::playAVI(')
if avi_idx != -1:
    head = snd[:avi_idx]
    tail = snd[avi_idx:].replace('playVideoIOS(absolute_filename, click_flag, loop_flag);', 'playVideoIOS(absolute_filename, click_flag, false);', 1)
    snd = head + tail
    print("Patched ONScripter_sound.cpp playAVI iOS loop_flag typo.")

old_mus_block = '''        Mix_VolumeMusic( music_volume );
        if ( music_info && Mix_PlayMusic( music_info, (music_play_loop_flag&&music_loopback_offset==0.0)?-1:0 ) == 0 ){
            music_buffer = buffer;
            music_buffer_length = length;
            return SOUND_MUSIC;
        }
        Mix_HookMusicFinished(musicFinishCallback);'''
new_mus_block = '''        Mix_VolumeMusic( music_volume * MIX_MAX_VOLUME / 100 );
        Mix_HookMusicFinished(musicFinishCallback);
        if ( music_info && Mix_PlayMusic( music_info, (music_play_loop_flag&&music_loopback_offset==0.0)?-1:0 ) == 0 ){
            music_buffer = buffer;
            music_buffer_length = length;
            return SOUND_MUSIC;
        }
        if (music_info) {
            utils::printError("Mix_PlayMusic failed \"%s\": %s\\n", filename, Mix_GetError());
        }'''
if old_mus_block in snd:
    snd = snd.replace(old_mus_block, new_mus_block, 1)
    print("Patched ONScripter_sound.cpp Mix_VolumeMusic & Mix_HookMusicFinished.")
open(snd_path, 'w', encoding='utf-8').write(snd)

# 1c. Fix rendering layering/alpha bugs in ONScripter_image.cpp and AnimationInfo.cpp
img_path = os.path.join(src_dir, 'ONScripter_image.cpp')
img = open(img_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_load_ret = '''    return ret;
}'''
new_load_ret = '''    if (ret) SDL_SetSurfaceBlendMode(ret, SDL_BLENDMODE_NONE);
    return ret;
}'''
if 'SDL_SetSurfaceBlendMode(ret, SDL_BLENDMODE_NONE)' not in img:
    assert old_load_ret in img, "loadImage return marker not found in ONScripter_image.cpp"
    img = img.replace(old_load_ret, new_load_ret, 1)
    print("Patched ONScripter_image.cpp loadImage blend mode.")

old_ab_const = '        *dst_buffer = mask_rb | mask_g;'
new_ab_const = '        *dst_buffer = mask_rb | mask_g | 0xff000000;'
if old_ab_const in img:
    img = img.replace(old_ab_const, new_ab_const, 1)
    print("Patched ONScripter_image.cpp alphaBlendConst32 opaque alpha.")

old_bg_blit = '    SDL_BlitSurface( bg_info.image_surface, &clip, surface, &clip );'
new_bg_blit = '''    if (bg_info.image_surface) {
        SDL_SetSurfaceBlendMode(bg_info.image_surface, SDL_BLENDMODE_NONE);
        SDL_BlitSurface( bg_info.image_surface, &clip, surface, &clip );
    }'''
if 'SDL_SetSurfaceBlendMode(bg_info.image_surface' not in img:
    assert old_bg_blit in img, "bg_info SDL_BlitSurface marker not found in ONScripter_image.cpp"
    img = img.replace(old_bg_blit, new_bg_blit, 1)
    print("Patched ONScripter_image.cpp refreshSurface bg_info blend mode.")
open(img_path, 'w', encoding='utf-8').write(img)

anim_path = os.path.join(src_dir, 'AnimationInfo.cpp')
anim = open(anim_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_set_img = '''    image_surface = surface; // deleteSurface() should be called beforehand
    allocImage(surface->w, surface->h, texture_format);'''
new_set_img = '''    SDL_SetSurfaceBlendMode(surface, SDL_BLENDMODE_NONE);
    image_surface = surface; // deleteSurface() should be called beforehand
    allocImage(surface->w, surface->h, texture_format);'''
if 'SDL_SetSurfaceBlendMode(surface, SDL_BLENDMODE_NONE);' not in anim:
    assert old_set_img in anim, "setImage marker not found in AnimationInfo.cpp"
    anim = anim.replace(old_set_img, new_set_img, 1)
    open(anim_path, 'w', encoding='utf-8').write(anim)
    print("Patched AnimationInfo.cpp setImage blend mode.")

# 2. Ensure ONScripter::quit() is idempotent, clears font cache, destroys SDL_Window cleanly,
#    initialize all SDL_mixer codecs, fix non-SIMD shadow alpha + flushDirect rect clipping, and expose Lumina helpers
ons_h_path = os.path.join(src_dir, 'ONScripter.h')
ons_h = open(ons_h_path, encoding='utf-8', errors='replace').read()
if 'luminaGetDiagnostics' not in ons_h:
    target = 'void setFullscreenMode(int mode=0);'
    inject = '''void setFullscreenMode(int mode=0);
    bool lumina_did_quit = false;
    void luminaQuit();
    void luminaGetOutputSize(int *outW, int *outH);
    SDL_Window *luminaGetSDLWindow();
    void luminaGetDiagnostics(char *outBuf, int bufSize);'''
    assert target in ons_h, "void setFullscreenMode(int mode=0); not found in ONScripter.h"
    ons_h = ons_h.replace(target, inject, 1)
    open(ons_h_path, 'w', encoding='utf-8').write(ons_h)
    print("Patched ONScripter.h with public Lumina helper declarations.")

ons_cpp_path = os.path.join(src_dir, 'ONScripter.cpp')
ons_cpp = open(ons_cpp_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'Mix_Init(' not in ons_cpp:
    old_open_audio = '''void ONScripter::openAudio(int freq)
{
    Mix_CloseAudio();'''
    new_open_audio = '''void ONScripter::openAudio(int freq)
{
    Mix_CloseAudio();
    Mix_Init(MIX_INIT_OGG | MIX_INIT_MP3 | MIX_INIT_OPUS | MIX_INIT_FLAC);'''
    assert old_open_audio in ons_cpp, "openAudio marker not found in ONScripter.cpp"
    ons_cpp = ons_cpp.replace(old_open_audio, new_open_audio, 1)
    print("Patched ONScripter.cpp openAudio to call Mix_Init for OGG/MP3/OPUS/FLAC.")

old_shadow_loop = '''            for ( int j=rect.x ; j<rect.x + rect.w ; j++, buf++ ){
                *buf = (((*buf & fmt->Rmask) >> fmt->Rshift) * color[0] >> 8) << fmt->Rshift |
                    (((*buf & fmt->Gmask) >> fmt->Gshift) * color[1] >> 8) << fmt->Gshift |
                    (((*buf & fmt->Bmask) >> fmt->Bshift) * color[2] >> 8) << fmt->Bshift;
            }'''
new_shadow_loop = '''            for ( int j=rect.x ; j<rect.x + rect.w ; j++, buf++ ){
                *buf = (((*buf & fmt->Rmask) >> fmt->Rshift) * color[0] >> 8) << fmt->Rshift |
                    (((*buf & fmt->Gmask) >> fmt->Gshift) * color[1] >> 8) << fmt->Gshift |
                    (((*buf & fmt->Bmask) >> fmt->Bshift) * color[2] >> 8) << fmt->Bshift |
                    fmt->Amask;
            }'''
if old_shadow_loop in ons_cpp:
    ons_cpp = ons_cpp.replace(old_shadow_loop, new_shadow_loop, 1)
    print("Patched ONScripter.cpp shadowTextDisplay non-SIMD opaque alpha.")

old_flush_upd = '''    refreshSurface(accumulation_surface, &rect, refresh_mode);
    SDL_LockSurface(accumulation_surface);
    int offset = accumulation_surface->pitch * rect.y + rect.x * sizeof(ONSBuf);
    if (offset >= 0) // need to check for update texture
    {
        SDL_UpdateTexture(texture, &rect,
            (unsigned char*)accumulation_surface->pixels + offset,
            accumulation_surface->pitch);
    }'''
new_flush_upd = '''    SDL_Rect upd_rect = rect;
    if (AnimationInfo::doClipping(&upd_rect, &screen_rect)) return;
    refreshSurface(accumulation_surface, &upd_rect, refresh_mode);
    SDL_LockSurface(accumulation_surface);
    int offset = accumulation_surface->pitch * upd_rect.y + upd_rect.x * sizeof(ONSBuf);
    if (offset >= 0)
    {
        SDL_UpdateTexture(texture, &upd_rect,
            (unsigned char*)accumulation_surface->pixels + offset,
            accumulation_surface->pitch);
    }'''
if 'SDL_Rect upd_rect = rect;' not in ons_cpp:
    assert old_flush_upd in ons_cpp, "flushDirect SDL_UpdateTexture marker not found in ONScripter.cpp"
    ons_cpp = ons_cpp.replace(old_flush_upd, new_flush_upd, 1)
    print("Patched ONScripter.cpp flushDirect to clip upd_rect before SDL_UpdateTexture.")

if 'luminaGetDiagnostics' not in ons_cpp:
    old_quit_hdr = 'void ONScripter::quit()\n{'
    new_quit_hdr = 'void ONScripter::quit()\n{\n    if (lumina_did_quit) return;\n    lumina_did_quit = true;\n    FontInfo::clearFontCache();'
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
    if (renderer) {
        int rw = 0, rh = 0;
        if (SDL_GetRendererOutputSize(renderer, &rw, &rh) == 0 && rw > 0 && rh > 0) {
            if (outW) *outW = rw;
            if (outH) *outH = rh;
            return;
        }
    }
    if (outW) *outW = device_width > 0 ? device_width : screen_device_width;
    if (outH) *outH = device_height > 0 ? device_height : screen_device_height;
}

SDL_Window *ONScripter::luminaGetSDLWindow() {
    return window;
}

void ONScripter::luminaGetDiagnostics(char *outBuf, int bufSize) {
    if (!outBuf || bufSize <= 0) return;
    int freq = 0, channels = 0;
    Uint16 fmt = 0;
    int opened = Mix_QuerySpec(&freq, &fmt, &channels);
    const char *drv = SDL_GetCurrentAudioDriver();
    char decs[256];
    decs[0] = '\\0';
    int nd = Mix_GetNumMusicDecoders();
    for (int i = 0; i < nd; ++i) {
        const char *name = Mix_GetMusicDecoder(i);
        if (!name) continue;
        if (strlen(decs) + strlen(name) + 3 < sizeof(decs)) {
            if (decs[0]) strcat(decs, ",");
            strcat(decs, name);
        }
    }
    snprintf(outBuf, (size_t)bufSize,
        "画布: %dx%d -> 输出 %dx%d (视图 %d,%d %dx%d)\\n"
        "音频设备: %s (driver=%s, opened=%d, %dHz %dch)\\n"
        "音量: BGM=%d SE=%d Voice=%d | MixPlayingMusic=%d\\n"
        "当前BGM: %s\\n"
        "音乐解码器: %s\\n"
        "最近Mix错误: %s",
        screen_width, screen_height, device_width, device_height,
        render_view_rect.x, render_view_rect.y, render_view_rect.w, render_view_rect.h,
        audio_open_flag ? "已开启" : "未开启", drv ? drv : "none", opened, freq, channels,
        music_volume, se_volume, voice_volume, Mix_PlayingMusic(),
        music_file_name ? music_file_name : "(无)",
        decs[0] ? decs : "(无)",
        Mix_GetError()[0] ? Mix_GetError() : "(无)");
}
'''
    open(ons_cpp_path, 'w', encoding='utf-8').write(ons_cpp)
    print("Patched ONScripter.cpp quit(), audio init, alpha/rect fixes, and Lumina helpers.")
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
normalize_lib "libogg.a" "libogg*.a"
normalize_lib "libvorbis.a" "libvorbis.a"
normalize_lib "libvorbisfile.a" "libvorbisfile*.a"
normalize_lib "libopus.a" "libopus.a"
normalize_lib "libopusfile.a" "libopusfile*.a"

echo "==> Successfully built all OnscripterYuri iOS static libraries:"
ls -lh "${OUT_LIB}"/*.a
