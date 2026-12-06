#!/usr/bin/env bash
set -euo pipefail

# Builds native iOS ARM64 static libraries for KiriKiri2 / KiriKiriZ (krkrsdl2 main):
# - libkrkrsdl2common.a (KiriKiri2/Z + TJS2 VM + XP3 + TLG5/6 + PNG/JPEG/JXR + Onig + FreeType wrapper,
#   linked against LuminaVN's already-built patched libSDL2.a / libfreetype.a / libogg.a / libvorbis.a / libopus.a / -lz)
# - libFAudio.a (SDL2 32-bit float audio mixer backend)
# - libkrkrplugins.a (12 static commercial KiriKiri plugins: ncbind, KAGParser, wuvorbis, extrans, wutcwf,
#   fstat, json, varfile, scriptsEx, saveStruct, csvParser, layerExBTOA)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${ROOT_DIR}/.thirdparty_build_krkr"
ONS_DIR="${ROOT_DIR}/LuminaVN/Vendor/OnsYuri"
OUT_DIR="${ROOT_DIR}/LuminaVN/Vendor/KrkrSDL2"
OUT_INC="${OUT_DIR}/include/krkrsdl2"
OUT_LIB="${OUT_DIR}/lib"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_MIN="16.0"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

if [ ! -f "${ONS_DIR}/lib/libSDL2.a" ]; then
  echo "ERROR: ${ONS_DIR}/lib/libSDL2.a not found. Run scripts/build_onsyuri_ios.sh first."
  exit 1
fi

echo "==> Building krkrsdl2 + FAudio + 12 static KiriKiri plugins for iOS ARM64"
echo "    SDK: ${SDK_PATH}"
echo "    ONS: ${ONS_DIR}"
echo "    OUT: ${OUT_DIR}"

mkdir -p "${WORK_DIR}/src" "${WORK_DIR}/build" "${OUT_INC}" "${OUT_LIB}"

clone_if_needed() {
  local repo="$1"
  local branch="$2"
  local dest="$3"
  if [ ! -d "${dest}" ]; then
    echo "==> Cloning ${repo} (${branch})"
    git clone --depth 1 --branch "${branch}" "${repo}" "${dest}"
  fi
}

# 1. Clone krkrsdl2 (main) and only required submodules (skip external/SDL, external/zlib, meson_toolchains)
KRKR_SRC="${WORK_DIR}/src/krkrsdl2"
clone_if_needed "https://github.com/krkrsdl2/krkrsdl2.git" "main" "${KRKR_SRC}"
git -C "${KRKR_SRC}" submodule update --init --depth 1 external/krkrz external/simde external/FAudio
git -C "${KRKR_SRC}/external/krkrz" submodule update --init --depth 1 \
  external/freetype external/jxrlib external/libjpeg-turbo external/libogg \
  external/lpng external/onig external/opus external/opusfile

# 2. Clone official krkrsdl2 / uyjulian static-ready commercial plugins (all krkrsdl2 branch)
PLUG_DIR="${KRKR_SRC}/external/lumina_plugins"
mkdir -p "${PLUG_DIR}"
clone_if_needed "https://github.com/krkrsdl2/ncbind.git"       "krkrsdl2" "${PLUG_DIR}/ncbind"
clone_if_needed "https://github.com/krkrsdl2/KAGParser.git"    "krkrsdl2" "${PLUG_DIR}/KAGParser"
clone_if_needed "https://github.com/krkrsdl2/wuvorbis.git"     "krkrsdl2" "${PLUG_DIR}/wuvorbis"
git -C "${PLUG_DIR}/wuvorbis" submodule update --init --depth 1 external/vorbis
clone_if_needed "https://github.com/krkrsdl2/SamplePlugin.git" "krkrsdl2" "${PLUG_DIR}/SamplePlugin"
clone_if_needed "https://github.com/krkrsdl2/fstat.git"        "krkrsdl2" "${PLUG_DIR}/fstat"
clone_if_needed "https://github.com/krkrsdl2/json.git"         "krkrsdl2" "${PLUG_DIR}/json"
clone_if_needed "https://github.com/krkrsdl2/varfile.git"      "krkrsdl2" "${PLUG_DIR}/varfile"
clone_if_needed "https://github.com/uyjulian/scriptsEx.git"    "krkrsdl2" "${PLUG_DIR}/scriptsEx"
clone_if_needed "https://github.com/uyjulian/saveStruct.git"   "krkrsdl2" "${PLUG_DIR}/saveStruct"
clone_if_needed "https://github.com/uyjulian/csvParser.git"    "krkrsdl2" "${PLUG_DIR}/csvParser"
clone_if_needed "https://github.com/uyjulian/layerExBTOA.git"  "krkrsdl2" "${PLUG_DIR}/layerExBTOA"

# 3. Write clean C bridge header (shared between krkrsdl2common and Objective-C++ KrkrBridge.mm)
cat > "${OUT_INC}/LuminaKrkrHooks.h" <<'EOF'
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*LuminaKrkrWindowCallback)(void *sdl_window);

void lumina_krkr_reset_session_state(void);
void lumina_krkr_set_window_callback(LuminaKrkrWindowCallback cb);
int  lumina_krkr_register_system_font(const char *path_utf8, char *out_first_face, int out_cap);
void lumina_krkr_set_stretch(int stretched);
int  lumina_krkr_run_session(int argc, char **argv);
void *lumina_krkr_get_active_window(void);
int  lumina_krkr_get_render_metrics(int *win_w, int *win_h, int *log_w, int *log_h, int *out_w, int *out_h, int *stretched);
void lumina_krkr_request_quit(void);
void lumina_krkr_get_last_error(char *buf, int cap);
void lumina_krkr_get_recent_log(char *buf, int cap);

#ifdef __cplusplus
}
#endif
EOF

cp -f "${OUT_INC}/LuminaKrkrHooks.h" "${KRKR_SRC}/src/core/sdl2/LuminaKrkrHooks.h"

# 3b. Provide forwarding external/zlib/zlib.h shim -> iOS SDK <zlib.h> (since we skip external/zlib and link -lz)
mkdir -p "${KRKR_SRC}/external/zlib"
cat > "${KRKR_SRC}/external/zlib/zlib.h" <<'EOF'
#pragma once
#include <zlib.h>
EOF

# 4. Patch FAudio, krkrsdl2 CMakeLists, and core engine sources for iOS ARM64 & LuminaVN integration
python3 - "${KRKR_SRC}" "${ONS_DIR}" "${PLUG_DIR}" <<'PYEOF'
import os, sys

krkr = sys.argv[1]
ons_dir = sys.argv[2]
plug_dir = sys.argv[3]

def read_lf(rel):
    p = os.path.join(krkr, rel)
    return p, open(p, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')

def write_lf(p, txt):
    open(p, 'w', encoding='utf-8').write(txt)

# -----------------------------------------------------------------------------
# A. Patch external/FAudio/CMakeLists.txt so it never overwrites iOS deployment target with macOS 10.9
# -----------------------------------------------------------------------------
p, txt = read_lf('external/FAudio/CMakeLists.txt')
if 'APPLE AND NOT IOS' not in txt:
    old_fa = 'if(APPLE)\n\tset(CMAKE_MACOSX_RPATH ON)\n\tset(CMAKE_OSX_DEPLOYMENT_TARGET 10.9)'
    new_fa = 'if(APPLE AND NOT IOS)\n\tset(CMAKE_MACOSX_RPATH ON)\n\tset(CMAKE_OSX_DEPLOYMENT_TARGET 10.9)'
    if old_fa in txt:
        txt = txt.replace(old_fa, new_fa, 1)
    else:
        old_fa2 = 'set(CMAKE_OSX_DEPLOYMENT_TARGET 10.9)'
        if old_fa2 in txt:
            txt = txt.replace(old_fa2, 'if(NOT IOS)\n\t\tset(CMAKE_OSX_DEPLOYMENT_TARGET 10.9)\n\tendif()', 1)
    write_lf(p, txt)
    print("Patched external/FAudio/CMakeLists.txt for iOS deployment target.")

# -----------------------------------------------------------------------------
# B. Patch krkrsdl2/CMakeLists.txt:
#    1) Exclude duplicate bundled libs (freetype, libogg, opus, opusfile, zlib) -> reuse OnsYuri static libs + iOS -lz
#    2) Use LuminaVN's patched libSDL2.a directly instead of building external/SDL
#    3) Force FAudio SDL2 backend (BUILD_SDL3=OFF)
#    4) Enable KRKRSDL2_RENDERER_FULL_UPDATES for iOS Metal triple-buffered drawables
#    5) Add krkrplugins static library target with 12 commercial plugins
# -----------------------------------------------------------------------------
p, txt = read_lf('CMakeLists.txt')
if 'LUMINA_EXTERNAL_SDL2' not in txt:
    old_opus_block = '''set(KRKRSDL2OPUS_SRC "")
list(APPEND KRKRSDL2OPUS_SRC ${KRKRSDL2COMMON_SRC})
list(FILTER KRKRSDL2OPUS_SRC INCLUDE REGEX "^external/krkrz/external/opus")
set_source_files_properties(${KRKRSDL2OPUS_SRC} PROPERTIES INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/external/krkrz/external/opus/silk;${CMAKE_CURRENT_SOURCE_DIR}/external/krkrz/external/opus/silk/fixed;${CMAKE_CURRENT_SOURCE_DIR}/external/krkrz/external/opus/silk/float")'''

    new_opus_block = '''# LuminaVN: exclude third-party libraries already linked via Vendor/OnsYuri and iOS SDK (-lz)
list(FILTER KRKRSDL2COMMON_SRC EXCLUDE REGEX "^external/krkrz/external/freetype/")
list(FILTER KRKRSDL2COMMON_SRC EXCLUDE REGEX "^external/krkrz/external/libogg/")
list(FILTER KRKRSDL2COMMON_SRC EXCLUDE REGEX "^external/krkrz/external/opus/")
list(FILTER KRKRSDL2COMMON_SRC EXCLUDE REGEX "^external/krkrz/external/opusfile/")
list(FILTER KRKRSDL2COMMON_SRC EXCLUDE REGEX "^external/zlib/")
list(FILTER KRKRSDL2COMMON_INCLUDES EXCLUDE REGEX "^external/zlib$")'''
    assert old_opus_block in txt, "KRKRSDL2OPUS_SRC block not found in CMakeLists.txt"
    txt = txt.replace(old_opus_block, new_opus_block, 1)

    old_defs = '''list(APPEND KRKRSDL2_DEFINITIONS
\tTVP_COMPILING_KRKRSDL2
\tTVP_OPUS_DECODER_IMPLEMENT
\tTVP_LOG_TO_COMMANDLINE_CONSOLE
\tHAVE_CONFIG_H
\tFT2_BUILD_LIBRARY
\tUSE_ALLOCA
\tOPUS_BUILD
\tHAVE_LRINTF
\tHAVE_LRINT
\tFLOAT_APPROX
\tPNG_ARM_NEON_OPT=0
)'''
    new_defs = '''list(APPEND KRKRSDL2_DEFINITIONS
\tTVP_COMPILING_KRKRSDL2
\tTVP_OPUS_DECODER_IMPLEMENT
\tTVP_LOG_TO_COMMANDLINE_CONSOLE
\tKRKRSDL2_RENDERER_FULL_UPDATES
\tHAVE_CONFIG_H
\tUSE_ALLOCA
\tHAVE_LRINTF
\tHAVE_LRINT
\tFLOAT_APPROX
\tPNG_ARM_NEON_OPT=0
)'''
    assert old_defs in txt, "KRKRSDL2_DEFINITIONS block not found in CMakeLists.txt"
    txt = txt.replace(old_defs, new_defs, 1)

    old_ios_sdl = '''if(IOS)
set(SDL_SHARED_ENABLED_BY_DEFAULT OFF)
set(SDL_SHARED OFF)
set(HAVE_GCC_WDECLARATION_AFTER_STATEMENT OFF CACHE BOOL "Intentionally disabled for SDL on iOS: can declaration-after-statement warning be used" FORCE)
set(HAVE_GCC_WERROR_DECLARATION_AFTER_STATEMENT OFF CACHE BOOL "Intentionally disabled for SDL on iOS: can declaration-after-statement error warning be used" FORCE)
add_subdirectory(external/SDL)
find_library(SDL2 NAMES SDL2-static SDL2main)
list(APPEND KRKRSDL2_LIBS
\tSDL2-static
\tSDL2main
)
list(APPEND KRKRSDL2_DEFINITIONS
\tUSE_SDL_MAIN
)
get_target_property(SDL2_INCLUDE_DIRS SDL2-static INCLUDE_DIRECTORIES)
set(SDL2_LIBRARIES SDL2-static)'''

    new_ios_sdl = f'''if(IOS)
# LUMINA_EXTERNAL_SDL2: reuse LuminaVN patched libSDL2.a from Vendor/OnsYuri
set(SDL2_INCLUDE_DIRS "{ons_dir}/include" "{ons_dir}/include/SDL2")
set(SDL2_LIBRARIES "{ons_dir}/lib/libSDL2.a")
list(APPEND KRKRSDL2COMMON_INCLUDES "{ons_dir}/include" "{ons_dir}/include/SDL2")
list(APPEND KRKRSDL2_LIBS "{ons_dir}/lib/libSDL2.a")'''
    assert old_ios_sdl in txt, "if(IOS) SDL block not found in CMakeLists.txt"
    txt = txt.replace(old_ios_sdl, new_ios_sdl, 1)

    old_faudio = '''set(XNASONG OFF CACHE BOOL "Intentionally disabled for FAudio: enable XNA_Song.c" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Intentionally disabled for FAudio: Build shared libraries" FORCE)'''
    new_faudio = '''set(BUILD_SDL3 OFF CACHE BOOL "Force FAudio SDL2 backend" FORCE)
set(XNASONG OFF CACHE BOOL "Intentionally disabled for FAudio: enable XNA_Song.c" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Intentionally disabled for FAudio: Build shared libraries" FORCE)'''
    assert old_faudio in txt, "FAudio block not found in CMakeLists.txt"
    txt = txt.replace(old_faudio, new_faudio, 1)

    # Append krkrplugins static library right before SDLEntrypoint executable
    old_entry = '''list(APPEND KRKRSDL2_SRC
\tsrc/core/sdl2/SDLEntrypoint.cpp
)'''
    new_plugins_and_entry = f'''# LuminaVN: static built-in commercial KiriKiri plugins library (linked with -force_load)
set(KRKRPLUGINS_SRC
\texternal/lumina_plugins/ncbind/ncbind.cpp
\texternal/lumina_plugins/KAGParser/KAGParser.cpp
\texternal/lumina_plugins/wuvorbis/WuVorbisMainUnit.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/Main.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/mosaic.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/ripple.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/rotatebase.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/rotatetrans.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/turn.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/turntrans_table.cpp
\texternal/lumina_plugins/SamplePlugin/extrans/wave.cpp
\texternal/lumina_plugins/SamplePlugin/wutcwf/WUMainUnit.cpp
\texternal/lumina_plugins/fstat/Main.cpp
\texternal/lumina_plugins/json/Main.cpp
\texternal/lumina_plugins/varfile/Main.cpp
\texternal/lumina_plugins/scriptsEx/Main.cpp
\texternal/lumina_plugins/saveStruct/Main.cpp
\texternal/lumina_plugins/csvParser/Main.cpp
\texternal/lumina_plugins/layerExBTOA/Main.cpp
)
add_library(krkrplugins STATIC ${{KRKRPLUGINS_SRC}})
set_target_properties(krkrplugins PROPERTIES C_STANDARD 11 CXX_STANDARD 14)
target_compile_definitions(krkrplugins PRIVATE ${{KRKRSDL2_DEFINITIONS}})
target_compile_options(krkrplugins PRIVATE $<$<COMPILE_LANGUAGE:C>:${{KRKRSDL2_CFLAGS}}>)
target_compile_options(krkrplugins PRIVATE $<$<COMPILE_LANGUAGE:CXX>:${{KRKRSDL2_CXXFLAGS}}>)
target_include_directories(krkrplugins PRIVATE
\t${{KRKRSDL2COMMON_INCLUDES}}
\texternal/lumina_plugins
\texternal/lumina_plugins/ncbind
\texternal/lumina_plugins/KAGParser
\texternal/lumina_plugins/wuvorbis/external/vorbis/include
\texternal/lumina_plugins/SamplePlugin/extrans
)

list(APPEND KRKRSDL2_SRC
\tsrc/core/sdl2/SDLEntrypoint.cpp
)'''
    assert old_entry in txt, "SDLEntrypoint block not found in CMakeLists.txt"
    txt = txt.replace(old_entry, new_plugins_and_entry, 1)

    write_lf(p, txt)
    print("Patched krkrsdl2/CMakeLists.txt (external SDL2/FreeType/Vorbis/Opus/zlib + krkrplugins).")

# -----------------------------------------------------------------------------
# C. Patch external/lumina_plugins/wuvorbis/WuVorbisMainUnit.cpp:
#    Prevent infinite loop if ov_read() returns fatal negative error != OV_HOLE
# -----------------------------------------------------------------------------
p, txt = read_lf('external/lumina_plugins/wuvorbis/WuVorbisMainUnit.cpp')
if 'res == OV_HOLE' not in txt:
    old_ov = '''\t\tdo
\t\t{
\t\t\tres = ov_read(&InputFile, ((char*)buf + pos), remain,
\t\t\t\t0, pcmsize, 1, &CurrentSection); // decode via ov_read
\t\t} while(res<0); // ov_read would return a negative number
\t\t\t\t\t\t// if the decoding is not ready
\t\tif(res==0) break;'''
    new_ov = '''\t\tdo
\t\t{
\t\t\tres = ov_read(&InputFile, ((char*)buf + pos), remain,
\t\t\t\t0, pcmsize, 1, &CurrentSection); // decode via ov_read
\t\t} while(res == OV_HOLE);
\t\tif(res <= 0) break;'''
    assert old_ov in txt, "ov_read loop not found in WuVorbisMainUnit.cpp"
    txt = txt.replace(old_ov, new_ov, 1)
    write_lf(p, txt)
    print("Patched WuVorbisMainUnit.cpp OV_HOLE guard.")

# -----------------------------------------------------------------------------
# D. Patch src/core/base/sdl2/SysInitImpl.cpp:
#    1) Fix upstream !found_dir.length() bug (line 1353) AND prioritize explicit argv[1..] first!
#    2) Replace exit(code) in TVPTerminateSync with TVPTerminateAsync(code)
#    3) Add lumina_krkr_reset_sysinit_state() for clean multi-game launches
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/base/sdl2/SysInitImpl.cpp')
if 'lumina_krkr_reset_sysinit_state' not in txt:
    old_dir_sel = '''\t// First, try SDL_GetBasePath
\tchar *base_path = SDL_GetBasePath();'''
    new_dir_sel = '''\t// LuminaVN: check explicit positional argv[1..] project path / XP3 archive FIRST
\tfor (tjs_int i = 1; i < _argc; i += 1)
\t{
\t\tif (_wargv[i][0] == TJS_W('-') && _wargv[i][1] == TJS_W('-') && _wargv[i][2] == 0)
\t\t{
\t\t\tbreak;
\t\t}
\t\tif (_wargv[i][0] != TJS_W('-'))
\t\t{
\t\t\tttstr dirbuf = _wargv[i];
\t\t\tif (TVPCheckExistentLocalFolder(dirbuf))
\t\t\t{
\t\t\t\tif (dirbuf.GetLastChar() != TJS_W('/')) dirbuf += TJS_W("/");
\t\t\t\tTVPProjectDirSelected = true;
\t\t\t}
\t\t\telse if (TVPCheckExistentLocalFile(dirbuf))
\t\t\t{
\t\t\t\tdirbuf += TJS_W(">");
\t\t\t\tTVPProjectDirSelected = true;
\t\t\t}
\t\t\tif (TVPProjectDirSelected)
\t\t\t{
\t\t\t\tTVPProjectDir = TVPNormalizeStorageName(dirbuf);
\t\t\t\tTVPSetCurrentDirectory(TVPProjectDir);
\t\t\t\tTVPNativeProjectDir = dirbuf.AsStdString();
\t\t\t\tbreak;
\t\t\t}
\t\t}
\t}

\t// Next, try SDL_GetBasePath
\tchar *base_path = TVPProjectDirSelected ? nullptr : SDL_GetBasePath();'''
    assert old_dir_sel in txt, "SDL_GetBasePath marker not found in SysInitImpl.cpp"
    txt = txt.replace(old_dir_sel, new_dir_sel, 1)

    # Fix inverted !found_dir.length() upstream bug
    old_bug = '''\t\tif (!found_dir.length())
\t\t{
\t\t\tTVPProjectDir = TVPNormalizeStorageName(found_dir);
\t\t\tTVPSetCurrentDirectory(TVPProjectDir);
\t\t\tTVPNativeProjectDir = found_dir;
\t\t\tTVPProjectDirSelected = true;
\t\t}'''
    new_bug = '''\t\tif (found_dir.length())
\t\t{
\t\t\tTVPProjectDir = TVPNormalizeStorageName(found_dir);
\t\t\tTVPSetCurrentDirectory(TVPProjectDir);
\t\t\tTVPNativeProjectDir = found_dir;
\t\t\tTVPProjectDirSelected = true;
\t\t}'''
    assert old_bug in txt, "!found_dir.length() bug block not found in SysInitImpl.cpp"
    txt = txt.replace(old_bug, new_bug, 1)

    old_sync = '''void TVPTerminateSync(int code)
{
\t// do synchronous temination of application (never return)
\tTVPSystemUninit();
\texit(code);
}'''
    new_sync = '''void TVPTerminateSync(int code)
{
\t// LuminaVN: never call process exit() on iOS; trigger clean asynchronous shutdown
\tTVPTerminateAsync(code);
}'''
    assert old_sync in txt, "TVPTerminateSync not found in SysInitImpl.cpp"
    txt = txt.replace(old_sync, new_sync, 1)

    txt += '''
void lumina_krkr_reset_sysinit_state(void)
{
\tTVPProjectDirSelected = false;
\tTVPProjectDir.Clear();
\tTVPDataPath.Clear();
\tTVPNativeProjectDir.clear();
\tTVPNativeDataPath.clear();
\tTVPProgramArguments.clear();
\tTVPProgramArgumentsInit = false;
\tTVPDataPathDirectoryEnsured = false;
\tTVPCommandLineArgumentGeneration++;
\tif (TVPCommandLineArgumentGeneration == 0) TVPCommandLineArgumentGeneration = 1;
\tTVPTerminated = false;
\tTVPTerminateCode = 0;
}
'''
    write_lf(p, txt)
    print("Patched SysInitImpl.cpp (argv[1] priority, !found_dir fix, safe terminate, reset).")

# -----------------------------------------------------------------------------
# E. Patch external/krkrz/base/SysInitIntf.cpp:
#    Preserve TVPAtExitInfos across launches & expose lumina_krkr_reset_atexit_state()
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/base/SysInitIntf.cpp')
if 'lumina_krkr_reset_atexit_state' not in txt:
    old_ae = '''\tstd::sort(TVPAtExitInfos->begin(), TVPAtExitInfos->end()); // descending sort

\tstd::vector<tTVPAtExitInfo>::iterator i;
\tfor(i = TVPAtExitInfos->begin(); i!=TVPAtExitInfos->end(); i++)
\t{
\t\ti->Handler();
\t}

\tdelete TVPAtExitInfos;'''
    new_ae = '''\tif (TVPAtExitInfos)
\t{
\t\tstd::sort(TVPAtExitInfos->begin(), TVPAtExitInfos->end()); // descending sort

\t\tstd::vector<tTVPAtExitInfo>::iterator i;
\t\tfor(i = TVPAtExitInfos->begin(); i!=TVPAtExitInfos->end(); i++)
\t\t{
\t\t\ti->Handler();
\t\t}
\t}'''
    assert old_ae in txt, "TVPCauseAtExit block not found in SysInitIntf.cpp"
    txt = txt.replace(old_ae, new_ae, 1)
    txt += '''
void lumina_krkr_reset_atexit_state(void)
{
\tTVPSystemUninitCalled = false;
\tTVPAtExitShutdown = false;
}
'''
    write_lf(p, txt)
    print("Patched SysInitIntf.cpp (preserve AtExit registry across sessions).")

# -----------------------------------------------------------------------------
# F. Patch external/krkrz/extension/Extension.cpp:
#    Preserve TVPAtClassInstallInfos across launches & expose lumina_krkr_reset_extension_state()
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/extension/Extension.cpp')
if 'lumina_krkr_reset_extension_state' not in txt:
    old_ext = '''\t\tdelete TVPAtClassInstallInfos;
\t\tTVPAtClassInstallInfos = NULL;'''
    new_ext = '''\t\t// LuminaVN: retain TVPAtClassInstallInfos so built-in plugins re-install on subsequent game launches'''
    assert old_ext in txt, "delete TVPAtClassInstallInfos not found in Extension.cpp"
    txt = txt.replace(old_ext, new_ext, 1)
    txt += '''
void lumina_krkr_reset_extension_state(void)
{
\tTVPAtInstallClass = false;
}
'''
    write_lf(p, txt)
    print("Patched Extension.cpp (preserve static plugin class installers across sessions).")

# -----------------------------------------------------------------------------
# G. Patch src/core/base/sdl2/PluginImpl.cpp:
#    1) Log Plugins.link calls when external DLL loading is disabled
#    2) Deduplicate TVPRegisterTSSWaveDecoder across repeated game sessions
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/base/sdl2/PluginImpl.cpp')
if 'Plugins.link (static/builtin)' not in txt:
    old_pl = '''void TVPLoadPlugin(const ttstr & name)
{
#ifdef KRKRSDL2_ENABLE_PLUGINS'''
    new_pl = '''void TVPLoadPlugin(const ttstr & name)
{
#ifndef KRKRSDL2_ENABLE_PLUGINS
\tTVPAddLog(ttstr(TJS_W("(info) Plugins.link (static/builtin): ")) + name);
#endif
#ifdef KRKRSDL2_ENABLE_PLUGINS'''
    assert old_pl in txt, "TVPLoadPlugin marker not found in PluginImpl.cpp"
    txt = txt.replace(old_pl, new_pl, 1)

    old_tss = '''void TVPRegisterTSSWaveDecoder(tTVPGetModuleInstanceProc GetModuleInstance)
{
\ttTVPTSSModuleWrapper * p;'''
    new_tss = '''void TVPRegisterTSSWaveDecoder(tTVPGetModuleInstanceProc GetModuleInstance)
{
\tfor (auto *existing : TVPTSSModuleWrapperVector.Vector)
\t{
\t\tif (existing && existing->GetModuleInstance == GetModuleInstance) return;
\t}
\ttTVPTSSModuleWrapper * p;'''
    assert old_tss in txt, "TVPRegisterTSSWaveDecoder marker not found in PluginImpl.cpp"
    txt = txt.replace(old_tss, new_tss, 1)
    write_lf(p, txt)
    print("Patched PluginImpl.cpp (log static Plugins.link + deduplicate TSS decoders).")

# -----------------------------------------------------------------------------
# H. Patch src/core/base/sdl2/StorageImpl.cpp:
#    1) TVPGetAppPath() must not cache static exepath across different games
#    2) TVPGetTemporaryName() must use TMPDIR on iOS sandbox instead of non-writable /tmp/
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/base/sdl2/StorageImpl.cpp')
if 'getenv("TMPDIR")' not in txt:
    old_app = '''ttstr TVPGetAppPath()
{
\tstatic ttstr exepath(TVPExtractStoragePath(TVPNormalizeStorageName(ExePath())));
\treturn exepath;
}'''
    new_app = '''ttstr TVPGetAppPath()
{
\treturn TVPExtractStoragePath(TVPNormalizeStorageName(ExePath()));
}'''
    assert old_app in txt, "TVPGetAppPath not found in StorageImpl.cpp"
    txt = txt.replace(old_app, new_app, 1)

    old_tmp = '''#else
\t\t\tTVPTempPath = ttstr( "/tmp/" );
#endif'''
    new_tmp = '''#else
\t\t\tconst char *tmpdir = getenv("TMPDIR");
\t\t\tTVPTempPath = ttstr( (tmpdir && tmpdir[0]) ? tmpdir : "/tmp/" );
#endif'''
    assert old_tmp in txt, "TVPTempPath /tmp/ marker not found in StorageImpl.cpp"
    txt = txt.replace(old_tmp, new_tmp, 1)
    write_lf(p, txt)
    print("Patched StorageImpl.cpp (dynamic TVPGetAppPath + iOS TMPDIR).")

# -----------------------------------------------------------------------------
# I. Patch src/core/environ/sdl2/Application.cpp:
#    1) Dynamic ExePath() from _wargv[0] on iOS (never stale across sessions)
#    2) Capture PrintConsole() into thread-safe ring buffer g_lumina_krkr_log
#    3) Capture ShowException() into g_lumina_krkr_last_error + clean terminate without blocking alert box
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/environ/sdl2/Application.cpp')
if 'lumina_krkr_append_log' not in txt:
    old_inc = '#include <SDL.h>'
    new_inc = '''#include <SDL.h>
#include <mutex>
#include "LuminaKrkrHooks.h"

static std::mutex g_lumina_krkr_log_mtx;
static std::string g_lumina_krkr_log;
static std::string g_lumina_krkr_last_error;

void lumina_krkr_clear_logs(void) {
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tg_lumina_krkr_log.clear();
\tg_lumina_krkr_last_error.clear();
}

static void lumina_krkr_append_log(const char *line) {
\tif (!line || !line[0]) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tg_lumina_krkr_log.append(line);
\tg_lumina_krkr_log.push_back('\\n');
\tif (g_lumina_krkr_log.size() > 3500) {
\t\tg_lumina_krkr_log.erase(0, g_lumina_krkr_log.size() - 3500);
\t}
}

extern "C" void lumina_krkr_get_last_error(char *buf, int cap) {
\tif (!buf || cap <= 0) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tsize_t n = g_lumina_krkr_last_error.size();
\tif (n >= (size_t)cap) n = (size_t)cap - 1;
\tmemcpy(buf, g_lumina_krkr_last_error.data(), n);
\tbuf[n] = '\\0';
}

extern "C" void lumina_krkr_get_recent_log(char *buf, int cap) {
\tif (!buf || cap <= 0) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tsize_t n = g_lumina_krkr_log.size();
\tif (n >= (size_t)cap) n = (size_t)cap - 1;
\tmemcpy(buf, g_lumina_krkr_log.data(), n);
\tbuf[n] = '\\0';
}'''
    assert old_inc in txt, "#include <SDL.h> not found in Application.cpp"
    txt = txt.replace(old_inc, new_inc, 1)

    old_exe = '''\tstatic tjs_string exepath(TJS_W(""));'''
    new_exe = '''#if defined(__APPLE__) && TARGET_OS_IPHONE
\tif (_wargv && _argc > 0 && _wargv[0]) {
\t\treturn tjs_string(_wargv[0]);
\t}
\treturn tjs_string(TJS_W(""));
#endif
\tstatic tjs_string exepath(TJS_W(""));'''
    assert old_exe in txt, "ExePath static exepath not found in Application.cpp"
    txt = txt.replace(old_exe, new_exe, 1)

    old_pc = '''\ttjs_int u8len = TVPWideCharToUtf8String( mes, &(console_cache_[0]) );
\tconsole_cache_[u8len] = '\\0';'''
    new_pc = '''\ttjs_int u8len = TVPWideCharToUtf8String( mes, &(console_cache_[0]) );
\tconsole_cache_[u8len] = '\\0';
\tlumina_krkr_append_log(&(console_cache_[0]));'''
    assert old_pc in txt, "PrintConsole u8len marker not found in Application.cpp"
    txt = txt.replace(old_pc, new_pc, 1)

    old_se = '''\tif (TVPUtf16ToUtf8(v_utf8, v_utf16) && TVPUtf16ToUtf8(e_utf8, e_utf16))
\t{
\t\tSDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_ERROR, v_utf8.c_str(), e_utf8.c_str(), nullptr);
\t}'''
    new_se = '''\tif (TVPUtf16ToUtf8(e_utf8, e_utf16))
\t{
\t\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\t\tif (!g_lumina_krkr_last_error.empty()) g_lumina_krkr_last_error.push_back('\\n');
\t\tg_lumina_krkr_last_error.append(e_utf8);
\t}
\tTVPTerminateAsync(1);'''
    assert old_se in txt, "ShowException SDL_ShowSimpleMessageBox not found in Application.cpp"
    txt = txt.replace(old_se, new_se, 1)
    write_lf(p, txt)
    print("Patched Application.cpp (dynamic iOS ExePath, live log capture, non-blocking ShowException).")

# -----------------------------------------------------------------------------
# J. Patch external/krkrz/visual/FreeType.cpp:
#    Fix GetFace() to ALWAYS search faces_ -> systemfont_ -> systemfaces_ aliases -> universal CJK fallback!
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/visual/FreeType.cpp')
if 'LuminaVN universal CJK font fallback' not in txt:
    old_gf = '''\t} else {
\t\tFaceKey key( facename, options&( TVP_TF_ITALIC | TVP_TF_BOLD ) );
\t\tauto i = systemfont_.find( key );
\t\tif( i != systemfont_.end() ) {
\t\t\tFontInfo* font = i->second;
\t\t\treturn new tGenericFreeTypeFace( font->path, ttstr( facename ), font->index );
\t\t}
\t}
\treturn nullptr;
}'''
    new_gf = '''\t}
\t// Search registered system fonts by exact name + style, then exact name ignoring style, then aliases
\t{
\t\tFaceKey key( facename, options&( TVP_TF_ITALIC | TVP_TF_BOLD ) );
\t\tauto i = systemfont_.find( key );
\t\tif( i != systemfont_.end() ) {
\t\t\tFontInfo* font = i->second;
\t\t\treturn new tGenericFreeTypeFace( font->path, ttstr( facename ), font->index );
\t\t}
\t\tFaceKey key_regular( facename, 0 );
\t\ti = systemfont_.find( key_regular );
\t\tif( i != systemfont_.end() ) {
\t\t\tFontInfo* font = i->second;
\t\t\treturn new tGenericFreeTypeFace( font->path, ttstr( facename ), font->index );
\t\t}
\t\tfor (FontInfo *font : systemfaces_) {
\t\t\tif (font->facename == facename ||
\t\t\t    std::find(font->aliases.begin(), font->aliases.end(), facename) != font->aliases.end()) {
\t\t\t\treturn new tGenericFreeTypeFace( font->path, ttstr( font->facename ), font->index );
\t\t\t}
\t\t}
\t}
\t// LuminaVN universal CJK font fallback (handles Windows font names like MS Gothic / SimHei / Meiryo)
\tif( !faces_.empty() ) {
\t\tFontInfo* font = faces_.front();
\t\treturn new tGenericFreeTypeFace( ttstr( font->filename ), TVP_FACE_OPTIONS_FACE_INDEX( font->index ), font->file.get() );
\t}
\tif( !systemfaces_.empty() ) {
\t\tFontInfo* font = systemfaces_.front();
\t\treturn new tGenericFreeTypeFace( font->path, ttstr( font->facename ), font->index );
\t}
\treturn nullptr;
}'''
    assert old_gf in txt, "tTVPFreeTypeFaceList::GetFace fallback block not found in FreeType.cpp"
    txt = txt.replace(old_gf, new_gf, 1)
    write_lf(p, txt)
    print("Patched FreeType.cpp (fall-through system font search + universal CJK fallback).")

# -----------------------------------------------------------------------------
# K. Patch src/core/sdl2/SDLApplication.cpp:
#    1) Fix SDL_UpdateTexture pixel offset for partial rects + clear update_rect + live stretch toggle
#    2) Fire lumina_krkr_notify_window_created when TVPWindowWindow creates its SDL_Window
#    3) Populate TVPGetAllFontList from FreeType system fonts
#    4) Do not call realpath() on virtual argv[0] (<gameRoot>/krkr.exe) on iOS
#    5) Check g_lumina_krkr_force_quit in process_events() for instant clean quit
#    6) Export LuminaKrkrHooks.h C entrypoints
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/sdl2/SDLApplication.cpp')
if 'lumina_krkr_run_session' not in txt:
    old_hdr = '#include "SDLBitmapCompletion.h"'
    new_hdr = '''#include "SDLBitmapCompletion.h"
#include "SDLApplication.h"
#include "LuminaKrkrHooks.h"
#include <atomic>

extern void TVPInitializeFont();
extern void TVPAddSystemFontToFreeType(const std::string& storage, std::vector<tjs_string>* faces);
extern void TVPGetSystemFontListFromFreeType(std::vector<tjs_string>& faces);
extern void lumina_krkr_reset_sysinit_state(void);
extern void lumina_krkr_reset_atexit_state(void);
extern void lumina_krkr_reset_extension_state(void);
extern void lumina_krkr_clear_logs(void);

static std::atomic<LuminaKrkrWindowCallback> g_lumina_win_cb{nullptr};
static std::atomic<bool> g_lumina_krkr_force_quit{false};
static std::atomic<bool> g_lumina_krkr_stretch{false};
static std::atomic<int> g_lumina_krkr_logical_w{1280};
static std::atomic<int> g_lumina_krkr_logical_h{720};'''
    assert old_hdr in txt, "#include SDLBitmapCompletion.h not found in SDLApplication.cpp"
    txt = txt.replace(old_hdr, new_hdr, 1)

    # Expose getters on TVPWindowWindow
    old_wrecv = '\tvoid window_receive_event(SDL_Event event);'
    new_wrecv = '''\tvoid window_receive_event(SDL_Event event);
\tSDL_Window *GetSDLWindow() const { return this->window; }
\tSDL_Renderer *GetSDLRenderer() const { return this->renderer; }
\tvoid ApplyLuminaStretchMode();'''
    assert old_wrecv in txt, "window_receive_event decl not found in SDLApplication.cpp"
    txt = txt.replace(old_wrecv, new_wrecv, 1)

    # Fire window-ready callback right after TVPWindowWindow constructor finishes
    old_addwin = '\tApplication->AddWindow(this);\n}'
    new_addwin = '''\tApplication->AddWindow(this);
\tif (this->window)
\t{
\t\tLuminaKrkrWindowCallback cb = g_lumina_win_cb.load();
\t\tif (cb) cb((void *)this->window);
\t}
}

void TVPWindowWindow::ApplyLuminaStretchMode()
{
\tif (!this->renderer) return;
\tint lw = g_lumina_krkr_logical_w.load();
\tint lh = g_lumina_krkr_logical_h.load();
\tif (g_lumina_krkr_stretch.load())
\t{
\t\tSDL_RenderSetLogicalSize(this->renderer, 0, 0);
\t}
\telse if (lw > 0 && lh > 0)
\t{
\t\tSDL_RenderSetLogicalSize(this->renderer, lw, lh);
\t}
\tthis->needsGraphicUpdate = true;
}'''
    assert old_addwin in txt, "Application->AddWindow(this) not found in SDLApplication.cpp"
    txt = txt.replace(old_addwin, new_addwin, 1)

    # Track logical dimensions & honor stretch mode inside SetPaintBoxSize
    old_setlog = '\t\tSDL_RenderSetLogicalSize(this->renderer, w, h);'
    new_setlog = '''\t\tg_lumina_krkr_logical_w.store(w);
\t\tg_lumina_krkr_logical_h.store(h);
\t\tif (g_lumina_krkr_stretch.load())
\t\t{
\t\t\tSDL_RenderSetLogicalSize(this->renderer, 0, 0);
\t\t}
\t\telse
\t\t{
\t\t\tSDL_RenderSetLogicalSize(this->renderer, w, h);
\t\t}'''
    assert old_setlog in txt, "SDL_RenderSetLogicalSize in SetPaintBoxSize not found"
    txt = txt.replace(old_setlog, new_setlog, 1)

    # Fix GetSize / GetWidth / GetHeight when stretched (SDL_RenderGetLogicalSize returns 0,0 when stretched!)
    old_gs = '''#ifdef KRKRSDL2_ENABLE_ZOOM
\t\tSDL_GetRendererOutputSize(this->renderer, &w, &h);
#else
\t\tSDL_RenderGetLogicalSize(this->renderer, &w, &h);
#endif'''
    new_gs = '''#ifdef KRKRSDL2_ENABLE_ZOOM
\t\tSDL_GetRendererOutputSize(this->renderer, &w, &h);
#else
\t\tSDL_RenderGetLogicalSize(this->renderer, &w, &h);
\t\tif (w <= 0 || h <= 0) { w = g_lumina_krkr_logical_w.load(); h = g_lumina_krkr_logical_h.load(); }
#endif'''
    assert old_gs in txt, "GetSize/GetWidth/GetHeight logical fallback not found"
    txt = txt.replace(old_gs, new_gs)

    # Fix SDL_UpdateTexture pixel offset bug & clear update_rect in TickBeat
    old_upd = '''\t\t\t\t\tif (this->surface)
\t\t\t\t\t{
\t\t\t\t\t\tif ((rect.w + rect.x) > this->surface->w)
\t\t\t\t\t\t{
\t\t\t\t\t\t\trect.w = this->surface->w;
\t\t\t\t\t\t}
\t\t\t\t\t\tif ((rect.h + rect.y) > this->surface->h)
\t\t\t\t\t\t{
\t\t\t\t\t\t\trect.h = this->surface->h;
\t\t\t\t\t\t}
\t\t\t\t\t\tSDL_UpdateTexture(this->texture, &rect, this->surface->pixels, this->surface->pitch);
\t\t\t\t\t}'''
    new_upd = '''\t\t\t\t\tif (this->surface)
\t\t\t\t\t{
\t\t\t\t\t\tif (rect.x < 0) { rect.w += rect.x; rect.x = 0; }
\t\t\t\t\t\tif (rect.y < 0) { rect.h += rect.y; rect.y = 0; }
\t\t\t\t\t\tif (rect.x + rect.w > this->surface->w) rect.w = this->surface->w - rect.x;
\t\t\t\t\t\tif (rect.y + rect.h > this->surface->h) rect.h = this->surface->h - rect.y;
\t\t\t\t\t\tif (rect.w > 0 && rect.h > 0)
\t\t\t\t\t\t{
\t\t\t\t\t\t\tconst Uint8 *src_ptr = (const Uint8 *)this->surface->pixels
\t\t\t\t\t\t\t\t+ (size_t)rect.y * (size_t)this->surface->pitch
\t\t\t\t\t\t\t\t+ (size_t)rect.x * (size_t)this->surface->format->BytesPerPixel;
\t\t\t\t\t\t\tSDL_UpdateTexture(this->texture, &rect, src_ptr, this->surface->pitch);
\t\t\t\t\t\t}
\t\t\t\t\t\tthis->bitmapCompletion->update_rect.clear();
\t\t\t\t\t}'''
    assert old_upd in txt, "SDL_UpdateTexture block not found in TickBeat"
    txt = txt.replace(old_upd, new_upd, 1)

    # Check g_lumina_krkr_force_quit in process_events()
    old_pe = '''\t\t\t::Application->Run();
\t\t\tif (::Application->IsTarminate())'''
    new_pe = '''\t\t\t::Application->Run();
\t\t\tif (g_lumina_krkr_force_quit.load())
\t\t\t{
\t\t\t\t::Application->Terminate();
\t\t\t}
\t\t\tif (::Application->IsTarminate())'''
    assert old_pe in txt, "Application->Run()/IsTarminate block not found in SDLApplication.cpp"
    txt = txt.replace(old_pe, new_pe, 1)

    # Skip realpath(argv[0]) on iOS so virtual <gameRoot>/krkr.exe stays intact
    old_rp = '#if !defined(__EMSCRIPTEN__) && !defined(__vita__) && !defined(__SWITCH__) && !defined(_WIN32)'
    new_rp = '#if !defined(__EMSCRIPTEN__) && !defined(__vita__) && !defined(__SWITCH__) && !defined(_WIN32) && !defined(__IPHONEOS__)'
    assert txt.count(old_rp) == 2, f"Expected 2 realpath guards in SDLApplication.cpp, found {txt.count(old_rp)}"
    txt = txt.replace(old_rp, new_rp)

    # Populate TVPGetAllFontList from FreeType system fonts
    old_fl = 'void TVPGetAllFontList(std::vector<tjs_string>& list) {}'
    new_fl = '''void TVPGetAllFontList(std::vector<tjs_string>& list)
{
\tTVPInitializeFont();
\tTVPGetSystemFontListFromFreeType(list);
}'''
    assert old_fl in txt, "TVPGetAllFontList empty stub not found in SDLApplication.cpp"
    txt = txt.replace(old_fl, new_fl, 1)

    # Append C hook implementations
    txt += '''
// ============================================================================
// LuminaVN iOS Bridge C Hooks
// ============================================================================
extern "C" void lumina_krkr_reset_session_state(void)
{
\tg_lumina_krkr_force_quit.store(false);
\tlumina_krkr_clear_logs();
\tlumina_krkr_reset_sysinit_state();
\tlumina_krkr_reset_atexit_state();
\tlumina_krkr_reset_extension_state();
\tTVPDefaultFaceNames.Clear();
\tmemset(sdl_system_cursors, 0, sizeof(sdl_system_cursors));
}

extern "C" void lumina_krkr_set_window_callback(LuminaKrkrWindowCallback cb)
{
\tg_lumina_win_cb.store(cb);
}

extern "C" int lumina_krkr_register_system_font(const char *path_utf8, char *out_first_face, int out_cap)
{
\tif (!path_utf8 || !path_utf8[0]) return 0;
\tTVPInitializeFont();
\tstd::vector<tjs_string> faces;
\tTVPAddSystemFontToFreeType(std::string(path_utf8), &faces);
\tif (faces.empty()) return 0;
\tif (out_first_face && out_cap > 0)
\t{
\t\tstd::string u8;
\t\tif (TVPUtf16ToUtf8(u8, faces.front()))
\t\t{
\t\t\tsize_t n = u8.size();
\t\t\tif (n >= (size_t)out_cap) n = (size_t)out_cap - 1;
\t\t\tmemcpy(out_first_face, u8.data(), n);
\t\t\tout_first_face[n] = '\\0';
\t\t}
\t\telse
\t\t{
\t\t\tout_first_face[0] = '\\0';
\t\t}
\t}
\treturn (int)faces.size();
}

extern "C" void lumina_krkr_set_stretch(int stretched)
{
\tg_lumina_krkr_stretch.store(stretched != 0);
\tif (_currentWindowWindow)
\t{
\t\t_currentWindowWindow->ApplyLuminaStretchMode();
\t}
}

extern "C" void *lumina_krkr_get_active_window(void)
{
\treturn _currentWindowWindow ? (void *)_currentWindowWindow->GetSDLWindow() : nullptr;
}

extern "C" int lumina_krkr_get_render_metrics(int *win_w, int *win_h, int *log_w, int *log_h, int *out_w, int *out_h, int *stretched)
{
\tif (!_currentWindowWindow || !_currentWindowWindow->GetSDLWindow()) return 0;
\tSDL_Window *w = _currentWindowWindow->GetSDLWindow();
\tSDL_Renderer *r = _currentWindowWindow->GetSDLRenderer();
\tint ww = 0, wh = 0, lw = g_lumina_krkr_logical_w.load(), lh = g_lumina_krkr_logical_h.load(), ow = 0, oh = 0;
\tSDL_GetWindowSize(w, &ww, &wh);
\tif (r)
\t{
\t\tSDL_GetRendererOutputSize(r, &ow, &oh);
\t\tint rlw = 0, rlh = 0;
\t\tSDL_RenderGetLogicalSize(r, &rlw, &rlh);
\t\tif (rlw > 0 && rlh > 0) { lw = rlw; lh = rlh; }
\t}
\tif (win_w) *win_w = ww;
\tif (win_h) *win_h = wh;
\tif (log_w) *log_w = lw;
\tif (log_h) *log_h = lh;
\tif (out_w) *out_w = ow;
\tif (out_h) *out_h = oh;
\tif (stretched) *stretched = g_lumina_krkr_stretch.load() ? 1 : 0;
\treturn 1;
}

extern "C" void lumina_krkr_request_quit(void)
{
\tg_lumina_krkr_force_quit.store(true);
\tSDL_Event ev;
\tSDL_zero(ev);
\tev.type = SDL_QUIT;
\tSDL_PushEvent(&ev);
}

extern "C" int lumina_krkr_run_session(int argc, char **argv)
{
\tint code = 0;
\ttry
\t{
\t\tkrkrsdl2_pre_init_platform();
\t\tkrkrsdl2_convert_set_args(argc, argv);
\t\tif (!krkrsdl2_init_platform())
\t\t{
\t\t\tkrkrsdl2_run_main_loop();
\t\t}
\t\telse
\t\t{
\t\t\tTVPSystemUninit();
\t\t\tif (TVPSystemControl) { delete TVPSystemControl; TVPSystemControl = nullptr; }
\t\t}
\t\tcode = TVPTerminateCode;
\t\tkrkrsdl2_cleanup();
\t}
\tcatch (...)
\t{
\t\tcode = 2;
\t\ttry { TVPSystemUninit(); } catch (...) {}
\t\ttry { krkrsdl2_cleanup(); } catch (...) {}
\t}
\tif (_wargv)
\t{
\t\tfor (int i = 0; i < _argc; i++) delete[] _wargv[i];
\t\tdelete[] _wargv;
\t\t_wargv = nullptr;
\t\t_argc = 0;
\t}
\tSDL_Quit();
\tmemset(sdl_system_cursors, 0, sizeof(sdl_system_cursors));
\treturn code;
}
'''
    write_lf(p, txt)
    print("Patched SDLApplication.cpp (LuminaVN hooks, Metal update_rect fix, virtual mouse & clean shutdown).")
PYEOF

# 5. Configure & build ONLY static targets: FAudio (via krkrsdl2common dep), krkrsdl2common, krkrplugins
mkdir -p "${KRKR_SRC}/data"
echo "==> Configuring krkrsdl2 CMake for iOS ARM64..."
cmake -S "${KRKR_SRC}" -B "${WORK_DIR}/build/krkrsdl2" \
  -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="${SDK_PATH}" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_MIN}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DOPTION_ENABLE_EXTERNAL_PLUGINS=OFF \
  -DOPTION_ENABLE_CASEINSENSITIVITY=OFF \
  -DOPTION_ENABLE_ASYNC_IMAGE_LOAD=ON \
  -DKRKRSDL2_ENABLE_PRECOMPILED_HEADERS=OFF \
  -DBUILD_SDL3=OFF \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5

echo "==> Building FAudio, krkrsdl2common, and krkrplugins (j=${JOBS})..."
cmake --build "${WORK_DIR}/build/krkrsdl2" --target krkrsdl2common krkrplugins -j"${JOBS}"

# 6. Collect static libraries into LuminaVN/Vendor/KrkrSDL2/lib
find "${WORK_DIR}/build/krkrsdl2" -name "libkrkrsdl2common.a" -exec cp -f {} "${OUT_LIB}/libkrkrsdl2common.a" \;
find "${WORK_DIR}/build/krkrsdl2" -name "libFAudio*.a" -exec cp -f {} "${OUT_LIB}/libFAudio.a" \;
find "${WORK_DIR}/build/krkrsdl2" -name "libkrkrplugins.a" -exec cp -f {} "${OUT_LIB}/libkrkrplugins.a" \;

for lib in libkrkrsdl2common.a libFAudio.a libkrkrplugins.a; do
  if [ ! -f "${OUT_LIB}/${lib}" ]; then
    echo "ERROR: Missing expected static library ${OUT_LIB}/${lib}"
    find "${WORK_DIR}/build/krkrsdl2" -name "*.a"
    exit 1
  fi
done

echo "==> krkrsdl2 iOS ARM64 build complete!"
ls -lh "${OUT_LIB}" "${OUT_INC}"
