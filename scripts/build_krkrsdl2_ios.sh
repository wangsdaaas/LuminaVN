#!/usr/bin/env bash
set -euo pipefail

# Builds native iOS ARM64 static libraries for KiriKiri2 / KiriKiriZ (krkrsdl2 main):
# - libkrkrsdl2common.a (KiriKiri2/Z + TJS2 VM + XP3 + TLG5/6 + PNG/JPEG/JXR + Onig + FreeType wrapper,
#   linked against LuminaVN's already-built patched libSDL2.a / libfreetype.a / libogg.a / libvorbis.a / libopus.a / -lz)
# - libFAudio.a (SDL2 32-bit float audio mixer backend)
# - libkrkrplugins.a (22 static commercial KiriKiri / Kirikiroid2 plugins: ncbind, KAGParser, wuvorbis,
#   extrans, wutcwf, fstat, json, varfile, scriptsEx, saveStruct, csvParser, layerExBTOA, LuminaXP3Filter,
#   layerExImage, layerExSave, layerExRaster, shrinkCopy, addFont, win32dialog, getSample, fftgraph, getabout)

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

# 2b. Sparse-clone 9 additional portable MIT-licensed Kirikiroid2 plugins from DrFlyingPig/krkr-ns
KRKRNS_DIR="${PLUG_DIR}/krkr_ns_plugins"
if [ ! -d "${KRKRNS_DIR}" ]; then
  echo "==> Sparse-cloning portable Kirikiroid2 plugins from DrFlyingPig/krkr-ns (MIT)"
  git clone --depth 1 --filter=blob:none --sparse --branch main https://github.com/DrFlyingPig/krkr-ns.git "${KRKRNS_DIR}"
  git -C "${KRKRNS_DIR}" sparse-checkout set \
    krkrsdl2/src/plugins/layereximage \
    krkrsdl2/src/plugins/layerexsave \
    krkrsdl2/src/plugins/layerexraster \
    krkrsdl2/src/plugins/shrinkcopy \
    krkrsdl2/src/plugins/addfont \
    krkrsdl2/src/plugins/win32dialog \
    krkrsdl2/src/plugins/getsample \
    krkrsdl2/src/plugins/fftgraph \
    krkrsdl2/src/plugins/getabout
fi

# 2c. Write LuminaXP3Filter.cpp (Kirikiroid2 xp3filter.tjs + CBinaryAccessor + Storages.setXP3ArchiveExtractionFilter)
cat > "${PLUG_DIR}/LuminaXP3Filter.cpp" <<'EOF'
#include "tjsCommHead.h"
#include "tjs.h"
#include "tjsObject.h"
#include "tjsNative.h"
#include "tjsHashSearch.h"
#include "tjsDebug.h"
#include "XP3Archive.h"
#include "StorageIntf.h"
#include "StorageImpl.h"
#include "TextStream.h"
#include "SysInitIntf.h"
#include "SystemIntf.h"
#include "DebugIntf.h"
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>

// Thread-local current in-archive filename passed from XP3Archive.cpp before extraction filter call
static thread_local tjs_string g_lumina_tls_xp3_filename;

void lumina_xp3_set_current_filename(const tjs_char *name)
{
	g_lumina_tls_xp3_filename = name ? name : TJS_W("");
}

// Kirikiroid2-compatible binary buffer accessor exposed to xp3filter.tjs callbacks
class LuminaBinaryAccessor : public tTJSDispatch
{
	unsigned char *m_buff;
	unsigned int m_length;
	unsigned int m_curPos;

public:
	LuminaBinaryAccessor(unsigned char *buff, unsigned int len)
		: m_buff(buff), m_length(len), m_curPos(0)
	{}

	// The underlying storage buffer belongs to the callback's caller.
	// A script retaining the accessor must not retain use of that buffer.
	void DetachBuffer() noexcept
	{
		m_buff = nullptr;
		m_length = 0;
		m_curPos = 0;
	}

	tjs_error TJS_INTF_METHOD IsValid(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, iTJSDispatch2 *objthis) override
	{
		return m_buff ? TJS_S_TRUE : TJS_S_FALSE;
	}

	tjs_error TJS_INTF_METHOD Invalidate(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, iTJSDispatch2 *objthis) override
	{
		DetachBuffer();
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD GetCount(tjs_int *result, const tjs_char *membername, tjs_uint32 *hint, iTJSDispatch2 *objthis) override
	{
		if (membername) return TJS_E_MEMBERNOTFOUND;
		if (result) *result = (tjs_int)m_length;
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD PropGetByNum(tjs_uint32 flag, tjs_int num, tTJSVariant *result, iTJSDispatch2 *objthis) override
	{
		tjs_int64 idx = (tjs_int64)num + (tjs_int64)m_curPos;
		if (!m_buff || idx < 0 || idx >= (tjs_int64)m_length) return TJS_E_MEMBERNOTFOUND;
		if (result) *result = (tjs_int32)m_buff[idx];
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD PropSetByNum(tjs_uint32 flag, tjs_int num, const tTJSVariant *param, iTJSDispatch2 *objthis) override
	{
		tjs_int64 idx = (tjs_int64)num + (tjs_int64)m_curPos;
		if (!m_buff || idx < 0 || idx >= (tjs_int64)m_length) return TJS_E_MEMBERNOTFOUND;
		m_buff[idx] = (unsigned char)param->AsInteger();
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD OperationByNum(tjs_uint32 flag, tjs_int num, tTJSVariant *result, const tTJSVariant *param, iTJSDispatch2 *objthis) override
	{
		tjs_int64 idx = (tjs_int64)num + (tjs_int64)m_curPos;
		if (!m_buff || idx < 0 || idx >= (tjs_int64)m_length) return TJS_E_MEMBERNOTFOUND;
		unsigned char opnum = param ? (unsigned char)param->AsInteger() : 0;
		switch (flag & TJS_OP_MASK) {
		case TJS_OP_BAND: m_buff[idx] &= opnum; break;
		case TJS_OP_BOR:  m_buff[idx] |= opnum; break;
		case TJS_OP_BXOR: m_buff[idx] ^= opnum; break;
		case TJS_OP_SUB:  m_buff[idx] -= opnum; break;
		case TJS_OP_ADD:  m_buff[idx] += opnum; break;
		case TJS_OP_MOD:  if (opnum) m_buff[idx] %= opnum; break;
		case TJS_OP_DIV:  if ((signed char)opnum) m_buff[idx] = (unsigned char)((signed char)m_buff[idx] / (signed char)opnum); break;
		case TJS_OP_IDIV: if (opnum) m_buff[idx] /= opnum; break;
		case TJS_OP_MUL:  m_buff[idx] *= opnum; break;
		case TJS_OP_LOR:  m_buff[idx] = (m_buff[idx] || opnum) ? 1 : 0; break;
		case TJS_OP_LAND: m_buff[idx] = (m_buff[idx] && opnum) ? 1 : 0; break;
		case TJS_OP_SAR:  m_buff[idx] = (unsigned char)((signed char)m_buff[idx] >> opnum); break;
		case TJS_OP_SAL:  m_buff[idx] <<= opnum; break;
		case TJS_OP_SR:   m_buff[idx] >>= opnum; break;
		case TJS_OP_INC:  m_buff[idx]++; break;
		case TJS_OP_DEC:  m_buff[idx]--; break;
		default: return TJS_E_NOTIMPL;
		}
		if (result) *result = (tjs_int32)m_buff[idx];
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD PropGet(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, tTJSVariant *result, iTJSDispatch2 *objthis) override
	{
		if (!membername) return TJS_E_NOTIMPL;
		if (!TJS_strcmp(membername, TJS_W("count")) || !TJS_strcmp(membername, TJS_W("size"))) {
			if (result) *result = (tjs_int64)m_length;
			return TJS_S_OK;
		}
		if (!TJS_strcmp(membername, TJS_W("ptr"))) {
			if (result) *result = (tjs_int64)m_curPos;
			return TJS_S_OK;
		}
		if (result) result->Clear();
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD PropSet(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, const tTJSVariant *param, iTJSDispatch2 *objthis) override
	{
		if (!membername) return TJS_E_NOTIMPL;
		if (!TJS_strcmp(membername, TJS_W("ptr"))) {
			tjs_int64 v = param ? param->AsInteger() : 0;
			if (v < 0) v = 0;
			m_curPos = (unsigned int)v;
			return TJS_S_OK;
		}
		return TJS_E_NOTIMPL;
	}

	tjs_error TJS_INTF_METHOD Operation(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, tTJSVariant *result, const tTJSVariant *param, iTJSDispatch2 *objthis) override
	{
		if (membername && TJS_strcmp(membername, TJS_W("ptr")) != 0) return TJS_E_NOTIMPL;
		tjs_int64 delta = param ? param->AsInteger() : 0;
		switch (flag & TJS_OP_MASK) {
		case TJS_OP_ADD: m_curPos = (unsigned int)((tjs_int64)m_curPos + delta); break;
		case TJS_OP_SUB: m_curPos = (unsigned int)((tjs_int64)m_curPos - delta); break;
		case TJS_OP_INC: ++m_curPos; break;
		case TJS_OP_DEC: --m_curPos; break;
		default: return TJS_E_NOTIMPL;
		}
		if (result) *result = (tjs_int64)m_curPos;
		return TJS_S_OK;
	}

	tjs_error TJS_INTF_METHOD FuncCall(tjs_uint32 flag, const tjs_char *membername, tjs_uint32 *hint, tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *objthis) override
	{
		if (!membername || !m_buff) return TJS_E_NOTIMPL;
		if (numparams < 3) return TJS_E_BADPARAMCOUNT;
		tjs_int64 start = (tjs_int64)m_curPos + param[0]->AsInteger();
		tjs_int64 len = param[1]->AsInteger();
		unsigned char val = (unsigned char)param[2]->AsInteger();
		if (start < 0) { len += start; start = 0; }
		if (len <= 0 || start >= (tjs_int64)m_length) return TJS_S_OK;
		if (start + len > (tjs_int64)m_length) len = (tjs_int64)m_length - start;

		unsigned char *buf = m_buff + start;
		if (!TJS_strcmp(membername, TJS_W("xor"))) {
			unsigned char *pend = buf + len;
			if (len > 32) {
				int pre = (int)((unsigned char *)((((uintptr_t)buf) + 7) & ~(uintptr_t)7) - buf);
				for (int i = 0; i < pre; i++) *(buf++) ^= val;
				uint64_t k = val;
				k |= k << 8; k |= k << 16; k |= k << 32;
				unsigned char *vecEnd = (unsigned char *)(((uintptr_t)pend) & ~(uintptr_t)7);
				while (buf < vecEnd) {
					*(uint64_t *)buf ^= k;
					buf += 8;
				}
			}
			while (buf < pend) *(buf++) ^= val;
			return TJS_S_OK;
		}
		if (!TJS_strcmp(membername, TJS_W("add"))) {
			for (tjs_int64 i = 0; i < len; ++i) buf[i] += val;
			return TJS_S_OK;
		}
		if (!TJS_strcmp(membername, TJS_W("sub"))) {
			for (tjs_int64 i = 0; i < len; ++i) buf[i] -= val;
			return TJS_S_OK;
		}
		if (!TJS_strcmp(membername, TJS_W("and"))) {
			for (tjs_int64 i = 0; i < len; ++i) buf[i] &= val;
			return TJS_S_OK;
		}
		if (!TJS_strcmp(membername, TJS_W("or"))) {
			for (tjs_int64 i = 0; i < len; ++i) buf[i] |= val;
			return TJS_S_OK;
		}
		return TJS_E_NOTIMPL;
	}
};

static std::mutex g_lumina_xp3_mtx;
static tTJS *g_lumina_xp3_engine = nullptr;
static tTJSVariantClosure g_lumina_xp3_decoder(nullptr);
static tTJSVariantClosure g_lumina_xp3_content_filter(nullptr);
static bool g_lumina_xp3_loaded = false;

static void TVP_tTVPXP3ArchiveExtractionFilter_CONVENTION
lumina_xp3_extraction_filter(tTVPXP3ExtractionFilterInfo *info)
{
	if (!info || info->SizeOfSelf != sizeof(tTVPXP3ExtractionFilterInfo)) return;
	std::lock_guard<std::mutex> lk(g_lumina_xp3_mtx);
	if (!g_lumina_xp3_decoder.Object) return;

	tTJSVariant vHash((tjs_int64)info->FileHash);
	tTJSVariant vOffset((tjs_int64)info->Offset);
	auto detachAndRelease = [](LuminaBinaryAccessor *accessor) noexcept {
		accessor->DetachBuffer();
		accessor->Release();
	};
	std::unique_ptr<LuminaBinaryAccessor, decltype(detachAndRelease)> acc(
		new LuminaBinaryAccessor((unsigned char *)info->Buffer, info->BufferSize), detachAndRelease);
	tTJSVariant vBuf(acc.get());
	tTJSVariant vLen((tjs_int64)info->BufferSize);
	ttstr fname(g_lumina_tls_xp3_filename);
	tTJSVariant vName(fname);
	tTJSVariant *vars[5] = { &vHash, &vOffset, &vBuf, &vLen, &vName };

	try {
		g_lumina_xp3_decoder.FuncCall(0, nullptr, nullptr, nullptr, 5, vars, nullptr);
	} catch (...) {
		// Never crash background image/audio loader thread on filter script error
	}
}

void lumina_xp3_set_extraction_filter_variant(const tTJSVariant *param)
{
	std::lock_guard<std::mutex> lk(g_lumina_xp3_mtx);
	if (g_lumina_xp3_decoder.Object) {
		g_lumina_xp3_decoder.Release();
		g_lumina_xp3_decoder = tTJSVariantClosure(nullptr);
	}
	if (param && param->Type() == tvtObject && param->AsObjectNoAddRef() != nullptr) {
		tTJSVariant tmp(*param);
		g_lumina_xp3_decoder = tmp.AsObjectClosure();
		TVPSetXP3ArchiveExtractionFilter(lumina_xp3_extraction_filter);
	} else {
		TVPSetXP3ArchiveExtractionFilter(nullptr);
	}
}

void lumina_xp3_set_content_filter_variant(const tTJSVariant *param)
{
	std::lock_guard<std::mutex> lk(g_lumina_xp3_mtx);
	if (g_lumina_xp3_content_filter.Object) {
		g_lumina_xp3_content_filter.Release();
		g_lumina_xp3_content_filter = tTJSVariantClosure(nullptr);
	}
	if (param && param->Type() == tvtObject && param->AsObjectNoAddRef() != nullptr) {
		tTJSVariant tmp(*param);
		g_lumina_xp3_content_filter = tmp.AsObjectClosure();
	}
}

void lumina_krkr_reset_xp3filter(void)
{
	std::lock_guard<std::mutex> lk(g_lumina_xp3_mtx);
	TVPSetXP3ArchiveExtractionFilter(nullptr);
	if (g_lumina_xp3_decoder.Object) {
		g_lumina_xp3_decoder.Release();
		g_lumina_xp3_decoder = tTJSVariantClosure(nullptr);
	}
	if (g_lumina_xp3_content_filter.Object) {
		g_lumina_xp3_content_filter.Release();
		g_lumina_xp3_content_filter = tTJSVariantClosure(nullptr);
	}
	if (g_lumina_xp3_engine) {
		g_lumina_xp3_engine->Shutdown();
		g_lumina_xp3_engine->Release();
		g_lumina_xp3_engine = nullptr;
	}
	g_lumina_xp3_loaded = false;
}

void lumina_krkr_load_xp3filter(void)
{
	if (g_lumina_xp3_loaded) return;
	g_lumina_xp3_loaded = true;

	ttstr path = TVPGetAppPath() + TJS_W("xp3filter.tjs");
	if (!TVPIsExistentStorageNoSearch(path)) {
		return;
	}

	TVPAddImportantLog(ttstr(TJS_W("(info) Loading Kirikiroid2 XP3 decryption filter : ")) + path);
	ttstr scriptContent;
	iTJSTextReadStream *stream = nullptr;
	try {
		stream = TVPCreateTextStreamForRead(path, TJS_W(""));
		stream->Read(scriptContent, 0);
		stream->Destruct();
		stream = nullptr;
	} catch (...) {
		if (stream) stream->Destruct();
		TVPAddImportantLog(TJS_W("(warn) Failed reading xp3filter.tjs"));
		return;
	}

	if (scriptContent.IsEmpty()) return;

	{
		std::lock_guard<std::mutex> lk(g_lumina_xp3_mtx);
		g_lumina_xp3_engine = new tTJS();
		iTJSDispatch2 *global = g_lumina_xp3_engine->GetGlobalNoAddRef();
		auto regObj = [global](const tjs_char *name, iTJSDispatch2 *dsp) {
			tTJSVariant val(dsp);
			dsp->Release();
			global->PropSet(TJS_MEMBERENSURE | TJS_IGNOREPROP, name, nullptr, &val, global);
		};
		regObj(TJS_W("Debug"), TVPCreateNativeClass_Debug());
		regObj(TJS_W("System"), TVPCreateNativeClass_System());
		regObj(TJS_W("Storages"), TVPCreateNativeClass_Storages());
	}

	// Lock is released while ExecScript runs because xp3filter.tjs calls Storages.setXP3ArchiveExtractionFilter
	try {
		g_lumina_xp3_engine->ExecScript(scriptContent, nullptr, nullptr, &path);
		TVPAddImportantLog(TJS_W("(info) Kirikiroid2 xp3filter.tjs initialized successfully."));
	} catch (const eTJS &e) {
		TVPAddImportantLog(ttstr(TJS_W("(error) xp3filter.tjs error: ")) + e.GetMessage());
	} catch (...) {
		TVPAddImportantLog(TJS_W("(error) xp3filter.tjs threw unknown exception."));
	}
}
EOF

# 3. Write clean C bridge header (shared between krkrsdl2common and Objective-C++ KrkrBridge.mm)
cat > "${OUT_INC}/LuminaKrkrHooks.h" <<'EOF'
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*LuminaKrkrWindowCallback)(void *sdl_window);

typedef enum {
    LuminaKrkrStartupArguments,
    LuminaKrkrStartupPlatform,
    LuminaKrkrStartupTJS,
    LuminaKrkrStartupExtensions,
    LuminaKrkrStartupProject,
    LuminaKrkrStartupSubsystems,
    LuminaKrkrStartupCompatibility,
    LuminaKrkrStartupPreload,
    LuminaKrkrStartupEntryScript,
    LuminaKrkrStartupVideo,
    LuminaKrkrStartupRenderer,
    LuminaKrkrStartupEventLoop,
    LuminaKrkrStartupEntryLookup,
    LuminaKrkrStartupEntryByteCode,
    LuminaKrkrStartupEntryTextRead,
    LuminaKrkrStartupEntryTextExecute
} LuminaKrkrStartupStage;
typedef void (*LuminaKrkrStartupCallback)(LuminaKrkrStartupStage stage);

void lumina_krkr_set_startup_callback(LuminaKrkrStartupCallback cb);
void lumina_krkr_report_startup_stage(LuminaKrkrStartupStage stage);

void lumina_krkr_reset_session_state(void);
void lumina_krkr_set_window_callback(LuminaKrkrWindowCallback cb);
void lumina_krkr_mark_window_ready(void);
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

def annotate_startup(txt, line, stage):
    assert txt.count(line) == 1, f"Expected one startup anchor for {stage}: {line!r}"
    indent = line[:len(line) - len(line.lstrip())]
    return txt.replace(line, f'{indent}lumina_krkr_report_startup_stage({stage});\n'+line, 1)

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
    new_plugins_and_entry = f'''# LuminaVN: static built-in commercial KiriKiri / Kirikiroid2 plugins library (linked with -force_load)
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
\texternal/lumina_plugins/LuminaXP3Filter.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/layereximage/LayerExImage.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/layerexsave/LayerExSave.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/layerexraster/LayerExRaster.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/shrinkcopy/ShrinkCopy.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/addfont/AddFont.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/win32dialog/Win32Dialog.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/getsample/GetSample.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/fftgraph/FftGraph.cpp
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/getabout/GetAbout.cpp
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
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/layereximage
\texternal/lumina_plugins/krkr_ns_plugins/krkrsdl2/src/plugins/layerexraster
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
# F2. ncbind holds a static class-info record per native C++ type. Its raw
#     class objects are owned by the TJS VM; only reset that metadata after
#     destroying the VM. Include registered, attached, and required classes.
# -----------------------------------------------------------------------------
p, txt = read_lf('external/lumina_plugins/ncbind/ncbind.hpp')
if 'lumina_krkr_track_ncbind_class' not in txt:
    old_info = 'template <class T>\nstruct ncbClassInfo {'
    new_info = '''#ifdef TVP_COMPILING_KRKRSDL2
void lumina_krkr_track_ncbind_class(void (*clear_class)());
#endif

template <class T>
struct ncbClassInfo {'''
    assert txt.count(old_info) == 1, "ncbind class-info definition not found"
    txt = txt.replace(old_info, new_info, 1)
    old_set = '\t\tif (_info.initialized) return false;\n\t\t_info.name = name;'
    new_set = '''\t\tif (_info.initialized) return false;
#ifdef TVP_COMPILING_KRKRSDL2
\t\tlumina_krkr_track_ncbind_class(&Clear);
#endif
\t\t_info.name = name;'''
    assert txt.count(old_set) == 1, "ncbind registration state not found"
    txt = txt.replace(old_set, new_set, 1)
    # Include the class in a real same-session registration error.
    old_dup_attach = 'TVPThrowExceptionMessage(TJS_W("Already registerd class:"), ttstr(_className));'
    old_dup_other = 'TVPThrowExceptionMessage(TJS_W("Already registerd class."));'
    new_dup = 'TVPThrowExceptionMessage(TJS_W("Already registered class: %1"), ttstr(_className));'
    assert txt.count(old_dup_attach) == 1 and txt.count(old_dup_other) == 2, "ncbind diagnostics changed upstream"
    txt = txt.replace(old_dup_attach, new_dup).replace(old_dup_other, new_dup)
    write_lf(p, txt)

p, txt = read_lf('external/lumina_plugins/ncbind/ncbind.cpp')
if 'void lumina_krkr_reset_ncbind_classes()' not in txt:
    txt += '''
#ifdef TVP_COMPILING_KRKRSDL2
#include <vector>

namespace {
using LuminaNCBindResetter = void (*)();
std::vector<LuminaNCBindResetter>& luminaNCBindSessionClasses()
{
\tstatic std::vector<LuminaNCBindResetter> classes;
\treturn classes;
}
}

void lumina_krkr_track_ncbind_class(void (*clear_class)())
{
\tluminaNCBindSessionClasses().push_back(clear_class);
}

void lumina_krkr_reset_ncbind_classes() noexcept
{
\tauto &classes = luminaNCBindSessionClasses();
\tfor (auto clear_class : classes) clear_class();
\tclasses.clear();
}
#endif
'''
    write_lf(p, txt)
    print("Patched ncbind class metadata for repeated native sessions.")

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
\tif (g_lumina_krkr_log.size() > 12000) {
\t\tg_lumina_krkr_log.erase(0, g_lumina_krkr_log.size() - 12000);
\t}
}

void lumina_krkr_record_error(const char *msg) {
\tif (!msg || !msg[0]) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tif (!g_lumina_krkr_last_error.empty()) g_lumina_krkr_last_error.push_back('\\n');
\tg_lumina_krkr_last_error.append(msg);
\tif (g_lumina_krkr_last_error.size() > 6000) {
\t\tg_lumina_krkr_last_error.erase(0, g_lumina_krkr_last_error.size() - 6000);
\t}
}

extern "C" void lumina_krkr_get_last_error(char *buf, int cap) {
\tif (!buf || cap <= 0) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tsize_t total = g_lumina_krkr_last_error.size();
\tsize_t maxn = (size_t)cap - 1;
\tsize_t start = (total > maxn) ? (total - maxn) : 0;
\tsize_t n = total - start;
\tmemcpy(buf, g_lumina_krkr_last_error.data() + start, n);
\tbuf[n] = '\\0';
}

extern "C" void lumina_krkr_get_recent_log(char *buf, int cap) {
\tif (!buf || cap <= 0) return;
\tstd::lock_guard<std::mutex> lk(g_lumina_krkr_log_mtx);
\tsize_t total = g_lumina_krkr_log.size();
\tsize_t maxn = (size_t)cap - 1;
\tsize_t start = (total > maxn) ? (total - maxn) : 0;
\t// Avoid slicing in the middle of a UTF-8 multi-byte character
\twhile (start > 0 && start < total && (((unsigned char)g_lumina_krkr_log[start]) & 0xC0) == 0x80) {
\t\tstart++;
\t}
\tsize_t n = total - start;
\tmemcpy(buf, g_lumina_krkr_log.data() + start, n);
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
\t\tlumina_krkr_record_error(e_utf8.c_str());
\t}
\tTVPTerminateAsync(1);'''
    assert old_se in txt, "ShowException SDL_ShowSimpleMessageBox not found in Application.cpp"
    txt = txt.replace(old_se, new_se, 1)

    txt = annotate_startup(txt, '\t\tTVPInitScriptEngine();\n', 'LuminaKrkrStartupTJS')
    txt = annotate_startup(txt, '\t\tTVPInitializeBaseSystems();\n', 'LuminaKrkrStartupProject')
    txt = annotate_startup(txt, '\t\tTVPSystemInit();\n', 'LuminaKrkrStartupSubsystems')

    # Keep the host startup/exit flow responsive if no SDL event ever arrives.
    old_wait = '\t\tSDL_WaitEvent(NULL);'
    new_wait = '''#if defined(__APPLE__) && TARGET_OS_IPHONE
\t\tSDL_WaitEventTimeout(NULL, 16);
#else
\t\tSDL_WaitEvent(NULL);
#endif'''
    assert txt.count(old_wait) == 1, "SDL event wait anchor not found in Application.cpp"
    txt = txt.replace(old_wait, new_wait, 1)
    write_lf(p, txt)
    print("Patched Application.cpp (dynamic iOS ExePath, tail log capture, non-blocking ShowException).")

# -----------------------------------------------------------------------------
# I2. Patch src/core/environ/sdl2/Application.h:
#     Capture Application::MessageDlg (called by TVPShowScriptException) into g_lumina_krkr_last_error
#     instead of blocking/failing SDL_ShowSimpleMessageBox on iOS!
# -----------------------------------------------------------------------------
p, txt = read_lf('src/core/environ/sdl2/Application.h')
if 'lumina_krkr_record_error' not in txt:
    old_mdlg = '''\tstatic inline int MessageDlg( const tjs_string& string, const tjs_string& caption, int type, int button ) {
#if 0
\t\treturn ::MessageBox( nullptr, string.c_str(), caption.c_str(), type|button  );
#endif
\t\ttjs_string s_utf16 = string;
\t\tstd::string s_utf8;
\t\ttjs_string c_utf16 = caption;
\t\tstd::string c_utf8;
\t\tif (TVPUtf16ToUtf8(s_utf8, s_utf16) && TVPUtf16ToUtf8(c_utf8, c_utf16))
\t\t{
\t\t\treturn SDL_ShowSimpleMessageBox(type, c_utf8.c_str(), s_utf8.c_str(), nullptr);
\t\t}
\t\treturn 0;
\t}'''
    new_mdlg = '''\tstatic inline int MessageDlg( const tjs_string& string, const tjs_string& caption, int type, int button ) {
\t\textern void lumina_krkr_record_error(const char *msg);
\t\ttjs_string s_utf16 = string;
\t\tstd::string s_utf8;
\t\tif (TVPUtf16ToUtf8(s_utf8, s_utf16))
\t\t{
\t\t\tlumina_krkr_record_error(s_utf8.c_str());
\t\t}
\t\treturn 0;
\t}'''
    assert old_mdlg in txt, "MessageDlg block not found in Application.h"
    txt = txt.replace(old_mdlg, new_mdlg, 1)
    write_lf(p, txt)
    print("Patched Application.h (capture MessageDlg script exceptions into g_lumina_krkr_last_error).")

# -----------------------------------------------------------------------------
# I3. Patch external/krkrz/base/XP3Archive.cpp:
#     Pass current in-archive filename to LuminaXP3Filter before invoking TVPXP3ArchiveExtractionFilter
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/base/XP3Archive.cpp')
if 'lumina_xp3_set_current_filename' not in txt:
    old_ef = '''\t\t// execute filter (for encryption method)
\t\tif(TVPXP3ArchiveExtractionFilter)
\t\t{
\t\t\ttTVPXP3ExtractionFilterInfo info(CurPos, (tjs_uint8*)buffer + write_size,
\t\t\t\tone_size, Owner->GetFileHash(StorageIndex));
\t\t\tTVPXP3ArchiveExtractionFilter
\t\t\t\t( (tTVPXP3ExtractionFilterInfo*) &info );
\t\t}'''
    new_ef = '''\t\t// execute filter (for encryption method)
\t\tif(TVPXP3ArchiveExtractionFilter)
\t\t{
\t\t\textern void lumina_xp3_set_current_filename(const tjs_char *name);
\t\t\tlumina_xp3_set_current_filename(Owner->GetName(StorageIndex).c_str());
\t\t\ttTVPXP3ExtractionFilterInfo info(CurPos, (tjs_uint8*)buffer + write_size,
\t\t\t\tone_size, Owner->GetFileHash(StorageIndex));
\t\t\tTVPXP3ArchiveExtractionFilter
\t\t\t\t( (tTVPXP3ExtractionFilterInfo*) &info );
\t\t}'''
    assert old_ef in txt, "TVPXP3ArchiveExtractionFilter block not found in XP3Archive.cpp"
    txt = txt.replace(old_ef, new_ef, 1)
    write_lf(p, txt)
    print("Patched XP3Archive.cpp (pass in-archive filename to xp3filter).")

# -----------------------------------------------------------------------------
# I4. Patch external/krkrz/base/TextStream.cpp:
#     Full UTF-8 / CP932 (Shift-JIS) / GB18030 (GBK) multi-encoding support via Apple iconv
#     with automatic fallback so non-BOM Shift-JIS & GBK scripts never throw NarrowToWide errors!
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/base/TextStream.cpp')
if 'lumina_iconv_convert' not in txt:
    old_tinc = '#include "CharacterSet.h"'
    new_tinc = '''#include "CharacterSet.h"
#include <iconv.h>
#include <errno.h>
#include <vector>

static bool lumina_iconv_convert(const char *from_code, const char *src, size_t src_len, std::vector<tjs_char> &out, bool lossy)
{
\ticonv_t cd = iconv_open("UTF-16LE", from_code);
\tif (cd == (iconv_t)-1) return false;
\tout.clear();
\tout.resize(src_len + 16);
\tchar *inbuf = const_cast<char *>(src);
\tsize_t inleft = src_len;
\tsize_t out_chars = 0;
\twhile (inleft > 0) {
\t\tif (out_chars + 16 >= out.size()) {
\t\t\tout.resize(out.size() * 2 + 64);
\t\t}
\t\tchar *outbuf = reinterpret_cast<char *>(out.data() + out_chars);
\t\tsize_t outleft = (out.size() - out_chars) * sizeof(tjs_char);
\t\tsize_t before = outleft;
\t\tsize_t res = iconv(cd, &inbuf, &inleft, &outbuf, &outleft);
\t\tout_chars += (before - outleft) / sizeof(tjs_char);
\t\tif (res == (size_t)-1) {
\t\t\tif (errno == E2BIG) {
\t\t\t\tcontinue;
\t\t\t}
\t\t\tif (!lossy) {
\t\t\t\ticonv_close(cd);
\t\t\t\treturn false;
\t\t\t}
\t\t\tif (out_chars + 4 >= out.size()) out.resize(out.size() * 2 + 16);
\t\t\tout[out_chars++] = (tjs_char)'?';
\t\t\tinbuf++;
\t\t\tinleft--;
\t\t}
\t}
\ticonv_close(cd);
\tout.resize(out_chars);
\treturn true;
}'''
    assert old_tinc in txt, "#include CharacterSet.h not found in TextStream.cpp"
    txt = txt.replace(old_tinc, new_tinc, 1)

    old_mbcs = '''\t\t\t\t\t// ansi/mbcs
\t\t\t\t\t// read whole and hold it
\t\t\t\t\tStream->SetPosition(ofs);
\t\t\t\t\ttjs_uint size = (tjs_uint)(Stream->GetSize());
\t\t\t\t\ttjs_uint8 *nbuf = new tjs_uint8[size + 1];
\t\t\t\t\ttry
\t\t\t\t\t{
\t\t\t\t\t\tStream->ReadBuffer(nbuf, size);
\t\t\t\t\t\tnbuf[size] = 0; // terminater
\t\t\t\t\t\tif( encoding == TJS_W("UTF-8") ) {
\t\t\t\t\t\t\tBufferLen = TVPUtf8ToWideCharString((const char*)nbuf, NULL);
\t\t\t\t\t\t\tif(BufferLen == (size_t)-1) TVPThrowExceptionMessage(TJSNarrowToWideConversionError);
\t\t\t\t\t\t\tBuffer = new tjs_char [ BufferLen +1];
\t\t\t\t\t\t\tTVPUtf8ToWideCharString((const char*)nbuf, Buffer);
\t\t\t\t\t\t} else if( encoding == TJS_W("Shift_JIS") ) {
\t\t\t\t\t\t\tBufferLen = TJS_narrowtowidelen((tjs_nchar*)nbuf);
\t\t\t\t\t\t\tif(BufferLen == (size_t)-1) TVPThrowExceptionMessage(TJSNarrowToWideConversionError);
\t\t\t\t\t\t\tBuffer = new tjs_char [ BufferLen +1];
\t\t\t\t\t\t\tTJS_narrowtowide(Buffer, (tjs_nchar*)nbuf, BufferLen);
\t\t\t\t\t\t} else {
\t\t\t\t\t\t\tTVPThrowExceptionMessage(TVPUnsupportedEncoding, encoding);
\t\t\t\t\t\t}
\t\t\t\t\t}'''
    new_mbcs = '''\t\t\t\t\t// ansi/mbcs (LuminaVN smart UTF-8 / CP932 Shift-JIS / GB18030 GBK decoder)
\t\t\t\t\tStream->SetPosition(ofs);
\t\t\t\t\ttjs_uint size = (tjs_uint)(Stream->GetSize() > ofs ? (Stream->GetSize() - ofs) : 0);
\t\t\t\t\ttjs_uint8 *nbuf = new tjs_uint8[size + 1];
\t\t\t\t\ttry
\t\t\t\t\t{
\t\t\t\t\t\tif (size > 0) Stream->ReadBuffer(nbuf, size);
\t\t\t\t\t\tnbuf[size] = 0;
\t\t\t\t\t\tttstr encLower = encoding;
\t\t\t\t\t\tencLower.ToLowerCase();
\t\t\t\t\t\tstd::vector<tjs_char> decoded;
\t\t\t\t\t\tbool ok = false;

\t\t\t\t\t\tif (encLower == TJS_W("gbk") || encLower == TJS_W("gb18030") || encLower == TJS_W("gb2312") || encLower == TJS_W("cp936")) {
\t\t\t\t\t\t\tok = lumina_iconv_convert("GB18030", (const char*)nbuf, size, decoded, false);
\t\t\t\t\t\t\tif (!ok) {
\t\t\t\t\t\t\t\tsize_t ulen = TVPUtf8ToWideCharString((const char*)nbuf, NULL);
\t\t\t\t\t\t\t\tif (ulen != (size_t)-1) {
\t\t\t\t\t\t\t\t\tdecoded.resize(ulen);
\t\t\t\t\t\t\t\t\tTVPUtf8ToWideCharString((const char*)nbuf, decoded.data());
\t\t\t\t\t\t\t\t\tok = true;
\t\t\t\t\t\t\t\t}
\t\t\t\t\t\t\t}
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("GB18030", (const char*)nbuf, size, decoded, true);
\t\t\t\t\t\t} else if (encLower == TJS_W("shift_jis") || encLower == TJS_W("sjis") || encLower == TJS_W("shiftjis") || encLower == TJS_W("shift-jis") || encLower == TJS_W("cp932")) {
\t\t\t\t\t\t\tok = lumina_iconv_convert("CP932", (const char*)nbuf, size, decoded, false);
\t\t\t\t\t\t\tif (!ok) {
\t\t\t\t\t\t\t\tsize_t ulen = TVPUtf8ToWideCharString((const char*)nbuf, NULL);
\t\t\t\t\t\t\t\tif (ulen != (size_t)-1) {
\t\t\t\t\t\t\t\t\tdecoded.resize(ulen);
\t\t\t\t\t\t\t\t\tTVPUtf8ToWideCharString((const char*)nbuf, decoded.data());
\t\t\t\t\t\t\t\t\tok = true;
\t\t\t\t\t\t\t\t}
\t\t\t\t\t\t\t}
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("GB18030", (const char*)nbuf, size, decoded, false);
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("CP932", (const char*)nbuf, size, decoded, true);
\t\t\t\t\t\t} else {
\t\t\t\t\t\t\tsize_t ulen = TVPUtf8ToWideCharString((const char*)nbuf, NULL);
\t\t\t\t\t\t\tif (ulen != (size_t)-1) {
\t\t\t\t\t\t\t\tdecoded.resize(ulen);
\t\t\t\t\t\t\t\tTVPUtf8ToWideCharString((const char*)nbuf, decoded.data());
\t\t\t\t\t\t\t\tok = true;
\t\t\t\t\t\t\t}
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("CP932", (const char*)nbuf, size, decoded, false);
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("GB18030", (const char*)nbuf, size, decoded, false);
\t\t\t\t\t\t\tif (!ok) ok = lumina_iconv_convert("CP932", (const char*)nbuf, size, decoded, true);
\t\t\t\t\t\t}
\t\t\t\t\t\tif (!ok) TVPThrowExceptionMessage(TJSNarrowToWideConversionError);
\t\t\t\t\t\tBufferLen = decoded.size();
\t\t\t\t\t\tBuffer = new tjs_char[BufferLen + 1];
\t\t\t\t\t\tif (BufferLen > 0) memcpy(Buffer, decoded.data(), BufferLen * sizeof(tjs_char));
\t\t\t\t\t}'''
    assert old_mbcs in txt, "ansi/mbcs decoding block not found in TextStream.cpp"
    txt = txt.replace(old_mbcs, new_mbcs, 1)
    write_lf(p, txt)
    print("Patched TextStream.cpp (UTF-8 + CP932 Shift-JIS + GB18030 GBK auto-decoding via iconv).")

# -----------------------------------------------------------------------------
# I5. Patch external/krkrz/base/StorageIntf.cpp:
#     Add Kirikiroid2 Storages.setTextEncoding / getTextEncoding /
#     setXP3ArchiveExtractionFilter / setXP3ArchiveContentFilter
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/base/StorageIntf.cpp')
if 'setXP3ArchiveExtractionFilter' not in txt:
    old_st_end = '''TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/getFileProperty )
//----------------------------------------------------------------------
\tTJS_END_NATIVE_MEMBERS'''
    new_st_end = '''TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/getFileProperty )
//----------------------------------------------------------------------
TJS_BEGIN_NATIVE_METHOD_DECL(/*func. name*/setTextEncoding) {
\tif (numparams < 1) return TJS_E_BADPARAMCOUNT;
\tttstr enc = *param[0];
\textern void TVPSetDefaultReadEncoding(const ttstr& encoding);
\textern void lumina_krkr_set_script_text_encoding(const ttstr& encoding);
\tTVPSetDefaultReadEncoding(enc);
\tlumina_krkr_set_script_text_encoding(enc);
\treturn TJS_S_OK;
}
TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/setTextEncoding)
//----------------------------------------------------------------------
TJS_BEGIN_NATIVE_METHOD_DECL(/*func. name*/getTextEncoding) {
\textern const tjs_char* TVPGetDefaultReadEncoding();
\tif (result) *result = TVPGetDefaultReadEncoding();
\treturn TJS_S_OK;
}
TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/getTextEncoding)
//----------------------------------------------------------------------
TJS_BEGIN_NATIVE_METHOD_DECL(/*func. name*/setXP3ArchiveExtractionFilter) {
\tif (numparams < 1) return TJS_E_BADPARAMCOUNT;
\textern void lumina_xp3_set_extraction_filter_variant(const tTJSVariant *param);
\tlumina_xp3_set_extraction_filter_variant(param[0]);
\treturn TJS_S_OK;
}
TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/setXP3ArchiveExtractionFilter)
//----------------------------------------------------------------------
TJS_BEGIN_NATIVE_METHOD_DECL(/*func. name*/setXP3ArchiveContentFilter) {
\tif (numparams < 1) return TJS_E_BADPARAMCOUNT;
\textern void lumina_xp3_set_content_filter_variant(const tTJSVariant *param);
\tlumina_xp3_set_content_filter_variant(param[0]);
\treturn TJS_S_OK;
}
TJS_END_NATIVE_STATIC_METHOD_DECL(/*func. name*/setXP3ArchiveContentFilter)
//----------------------------------------------------------------------
\tTJS_END_NATIVE_MEMBERS'''
    assert old_st_end in txt, "getFileProperty end block not found in StorageIntf.cpp"
    txt = txt.replace(old_st_end, new_st_end, 1)
    write_lf(p, txt)
    print("Patched StorageIntf.cpp (Kirikiroid2 setTextEncoding + setXP3ArchiveExtractionFilter).")

# -----------------------------------------------------------------------------
# I6. Patch external/krkrz/base/ScriptMgnIntf.cpp:
#     1) Load Kirikiroid2 xp3filter.tjs + auto-execute patch.tjs before startup.tjs
#     2) Fallback to System/Initialize.tjs if startup.tjs cannot be opened
#     3) Include full stack trace in TVPShowScriptException MessageDlg payload
#     4) Export lumina_krkr_set_script_text_encoding & lumina_krkr_reset_script_engine_state
# -----------------------------------------------------------------------------
p, txt = read_lf('external/krkrz/base/ScriptMgnIntf.cpp')
if 'lumina_krkr_reset_script_engine_state' not in txt:
    script_header = '#include "ScriptMgnIntf.h"'
    assert txt.count(script_header) == 1, "ScriptMgnIntf header anchor not found"
    txt = txt.replace(script_header, script_header + '\n#include "LuminaKrkrHooks.h"', 1)
    txt = annotate_startup(txt, '\tTVPCauseAtInstallExtensionClass( global );\n', 'LuminaKrkrStartupExtensions')

    old_shutdown = '''static bool TVPScriptEngineUninit = false;
void TVPUninitScriptEngine()
{
\tif(TVPScriptEngineUninit) return;
\tTVPScriptEngineUninit = true;

\tTVPScriptEngine->Shutdown();'''
    new_shutdown = '''extern void lumina_krkr_reset_ncbind_classes() noexcept;

static bool TVPScriptEngineUninit = false;
void TVPUninitScriptEngine()
{
\tif(TVPScriptEngineUninit) return;
\tTVPScriptEngineUninit = true;

\t// Keep class metadata available to TJS finalizers until the VM is done.
\tstruct ResetNCBindClasses {
\t\t~ResetNCBindClasses() { lumina_krkr_reset_ncbind_classes(); }
\t} resetNCBindClasses;

\tif (!TVPScriptEngine) return;
\tTVPScriptEngine->Shutdown();'''
    assert txt.count(old_shutdown) == 1, "TJS VM shutdown anchor not found"
    txt = txt.replace(old_shutdown, new_shutdown, 1)

    # Tag only the top-level entry script, not patch.tjs or nested include calls.
    storage_overload = '''void TVPExecuteStorage(const ttstr &name, iTJSDispatch2 *context, tTJSVariant *result, bool isexpression,
\tconst tjs_char * modestr)
{
\t// execute storage which contains script'''
    traced_overload = '''static thread_local bool g_lumina_trace_entry_storage = false;

void TVPExecuteStorage(const ttstr &name, iTJSDispatch2 *context, tTJSVariant *result, bool isexpression,
\tconst tjs_char * modestr)
{
\tconst bool traceEntry = g_lumina_trace_entry_storage;
\tg_lumina_trace_entry_storage = false;
\t// execute storage which contains script'''
    assert txt.count(storage_overload) == 1, "TJS entry storage overload changed upstream"
    txt = txt.replace(storage_overload, traced_overload, 1)

    storage_start = txt.index(traced_overload)
    storage_end = txt.index('\n//---------------------------------------------------------------------------', storage_start)
    entry_storage = txt[storage_start:storage_end]
    entry_markers = [
        ('\t\ttTJSBinaryStream* stream = TVPCreateBinaryStreamForRead(place, modestr);', 'LuminaKrkrStartupEntryByteCode'),
        ('\tiTJSTextReadStream * stream = TVPCreateTextStreamForReadByEncoding(place, modestr,TVPScriptTextEncoding);', 'LuminaKrkrStartupEntryTextRead'),
        ('\t\tif(!isexpression)\n', 'LuminaKrkrStartupEntryTextExecute'),
    ]
    for anchor, stage in entry_markers:
        assert entry_storage.count(anchor) == 1, f"TJS storage phase anchor not found: {stage}"
        indent = anchor[:len(anchor) - len(anchor.lstrip())]
        entry_storage = entry_storage.replace(anchor, f'{indent}if (traceEntry) lumina_krkr_report_startup_stage({stage});\n' + anchor, 1)
    txt = txt[:storage_start] + entry_storage + txt[storage_end:]
    old_exec_st = '''void TVPExecuteStartupScript()
{
\t// execute "startup.tjs"
\ttry
\t{
\t\ttry
\t\t{
\t\t\tTVPAddLog( TVPInfoLoadingStartupScript + TVPStartupScriptName );
\t\t\tTVPExecuteStorage(TVPStartupScriptName);
\t\t\tTVPAddLog( (const tjs_char*)TVPInfoStartupScriptEnded );
\t\t}
\t\tTJS_CONVERT_TO_TJS_EXCEPTION
\t}
\tTVP_CATCH_AND_SHOW_SCRIPT_EXCEPTION(TJS_W("startup"))
}'''
    new_exec_st = '''extern void lumina_krkr_load_xp3filter(void);
extern ttstr TVPGetAppPath();

void lumina_krkr_set_script_text_encoding(const ttstr& encoding)
{
\tTVPScriptTextEncoding = encoding;
}

void lumina_krkr_reset_script_engine_state(void)
{
\tTVPScriptEngineInit = false;
\tTVPScriptEngineUninit = false;
\tTVPScriptTextEncoding = TJS_W("UTF-8");
\tTVPStartupScriptName = TJS_W("startup.tjs");
}

static void lumina_krkr_execute_entry_script(const ttstr &entry)
{
\tg_lumina_trace_entry_storage = true;
\tTVPExecuteStorage(entry);
}

void TVPExecuteStartupScript()
{
\t// 1. Load Kirikiroid2 xp3filter.tjs BEFORE opening any encrypted XP3 archive
\tlumina_krkr_report_startup_stage(LuminaKrkrStartupCompatibility);
\tlumina_krkr_load_xp3filter();

\t// 2. Auto-execute Kirikiroid2 patch.tjs (from game root or entry archive) BEFORE startup.tjs
\tlumina_krkr_report_startup_stage(LuminaKrkrStartupPreload);
\ttry
\t{
\t\tttstr patchPath = TVPGetAppPath() + TJS_W("patch.tjs");
\t\tif (!TVPIsExistentStorageNoSearch(patchPath))
\t\t{
\t\t\tttstr projPatch = TVPProjectDir + TJS_W("patch.tjs");
\t\t\tif (TVPIsExistentStorageNoSearch(projPatch)) patchPath = projPatch;
\t\t\telse patchPath.Clear();
\t\t}
\t\tif (!patchPath.IsEmpty())
\t\t{
\t\t\tTVPAddImportantLog(ttstr(TJS_W("(info) Executing Kirikiroid2 patch.tjs : ")) + patchPath);
\t\t\tTVPExecuteStorage(patchPath);
\t\t}
\t}
\tcatch (const TJS::eTJSScriptError &e)
\t{
\t\tTVPAddImportantLog(ttstr(TJS_W("(warn) patch.tjs script error: ")) + e.GetMessage());
\t\tif (e.GetTrace().GetLen() != 0)
\t\t\tTVPAddImportantLog(ttstr(TJS_W("trace : ")) + e.GetTrace());
\t}
\tcatch (const TJS::eTJS &e)
\t{
\t\tTVPAddImportantLog(ttstr(TJS_W("(warn) patch.tjs error: ")) + e.GetMessage());
\t}
\tcatch (...)
\t{
\t\tTVPAddImportantLog(TJS_W("(warn) patch.tjs threw unknown exception."));
\t}

\t// 3. Execute startup.tjs (with Kirikiroid2 fallback to System/Initialize.tjs if missing)
\tlumina_krkr_report_startup_stage(LuminaKrkrStartupEntryScript);
\ttry
\t{
\t\ttry
\t\t{
\t\t\tTVPAddLog( TVPInfoLoadingStartupScript + TVPStartupScriptName );
\t\t\tlumina_krkr_report_startup_stage(LuminaKrkrStartupEntryLookup);
\t\t\tif (TVPIsExistentStorage(TVPStartupScriptName))
\t\t\t{
\t\t\t\tlumina_krkr_execute_entry_script(TVPStartupScriptName);
\t\t\t}
\t\t\telse if (TVPIsExistentStorage(TJS_W("System/Initialize.tjs")))
\t\t\t{
\t\t\t\tTVPAddImportantLog(TJS_W("(info) startup.tjs not found; falling back to System/Initialize.tjs"));
\t\t\t\tlumina_krkr_execute_entry_script(TJS_W("System/Initialize.tjs"));
\t\t\t}
\t\t\telse
\t\t\t{
\t\t\t\tlumina_krkr_execute_entry_script(TVPStartupScriptName);
\t\t\t}
\t\t\tTVPAddLog( (const tjs_char*)TVPInfoStartupScriptEnded );
\t\t}
\t\tTJS_CONVERT_TO_TJS_EXCEPTION
\t}
\tTVP_CATCH_AND_SHOW_SCRIPT_EXCEPTION(TJS_W("startup"))
}'''
    assert old_exec_st in txt, "TVPExecuteStartupScript block not found in ScriptMgnIntf.cpp"
    txt = txt.replace(old_exec_st, new_exec_st, 1)

    old_se_dlg = '''\t\tttstr errstr = (ttstr(TVPScriptExceptionRaised) + TJS_W("\\n") + e.GetMessage());
\t\tTVPAddLog(ttstr(TVPScriptExceptionRaised) + TJS_W("\\n") + e.GetMessage());
\t\tif(e.GetTrace().GetLen() != 0)
\t\t\tTVPAddLog(ttstr(TJS_W("trace : ")) + e.GetTrace());
\t\tApplication->MessageDlg( errstr.AsStdString(), Application->GetTitle(), mtStop, mbOK );'''
    new_se_dlg = '''\t\tttstr errstr = (ttstr(TVPScriptExceptionRaised) + TJS_W("\\n") + e.GetMessage());
\t\tTVPAddLog(ttstr(TVPScriptExceptionRaised) + TJS_W("\\n") + e.GetMessage());
\t\tif(e.GetTrace().GetLen() != 0)
\t\t{
\t\t\tTVPAddLog(ttstr(TJS_W("trace : ")) + e.GetTrace());
\t\t\terrstr += TJS_W("\\ntrace : ") + e.GetTrace();
\t\t}
\t\tApplication->MessageDlg( errstr.AsStdString(), Application->GetTitle(), mtStop, mbOK );'''
    assert old_se_dlg in txt, "TVPShowScriptException MessageDlg block not found in ScriptMgnIntf.cpp"
    txt = txt.replace(old_se_dlg, new_se_dlg, 1)
    write_lf(p, txt)
    print("Patched ScriptMgnIntf.cpp (xp3filter.tjs + patch.tjs auto-load, trace capture, session reset).")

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
#include <chrono>

extern void TVPInitializeFont();
extern void TVPAddSystemFontToFreeType(const std::string& storage, std::vector<tjs_string>* faces);
extern void TVPGetSystemFontListFromFreeType(std::vector<tjs_string>& faces);
extern void lumina_krkr_reset_sysinit_state(void);
extern void lumina_krkr_reset_atexit_state(void);
extern void lumina_krkr_reset_extension_state(void);
extern void lumina_krkr_reset_script_engine_state(void);
extern void lumina_krkr_reset_ncbind_classes() noexcept;
extern void lumina_krkr_reset_xp3filter(void);
extern void TVPSetDefaultReadEncoding(const ttstr& encoding);
extern void lumina_krkr_clear_logs(void);
extern void lumina_krkr_record_error(const char *msg);

static std::atomic<LuminaKrkrWindowCallback> g_lumina_win_cb{nullptr};
static std::atomic<LuminaKrkrStartupCallback> g_lumina_startup_cb{nullptr};
static std::atomic<bool> g_lumina_krkr_force_quit{false};
static std::atomic<bool> g_lumina_krkr_ui_ready{false};
using LuminaStartupClock = std::chrono::steady_clock;
static LuminaStartupClock::time_point g_lumina_krkr_window_deadline{};
static LuminaStartupClock::time_point g_lumina_krkr_next_window_probe{};

static bool lumina_krkr_window_timed_out(LuminaStartupClock::time_point now)
{
\treturn !g_lumina_krkr_ui_ready.load()
\t\t&& g_lumina_krkr_window_deadline != LuminaStartupClock::time_point{}
\t\t&& now >= g_lumina_krkr_window_deadline;
}

static std::atomic<bool> g_lumina_krkr_stretch{false};
static std::atomic<int> g_lumina_krkr_logical_w{1280};
static std::atomic<int> g_lumina_krkr_logical_h{720};'''
    assert old_hdr in txt, "#include SDLBitmapCompletion.h not found in SDLApplication.cpp"
    txt = txt.replace(old_hdr, new_hdr, 1)

    txt = annotate_startup(txt, '\tif (!SDL_WasInit(SDL_INIT_VIDEO))\n', 'LuminaKrkrStartupVideo')
    window_creation = '\tthis->window = SDL_CreateWindow("krkrsdl2", new_window_x, new_window_y, new_window_w, new_window_h, window_flags);\n'
    txt = annotate_startup(txt, window_creation, 'LuminaKrkrStartupRenderer')

    # Permit cleanup of partially decoded arguments if allocation/conversion throws.
    old_wargs = '_wargv = new tjs_char*[argc];'
    assert txt.count(old_wargs) == 1, "Wide argv allocation anchor not found"
    txt = txt.replace(old_wargs, '_wargv = new tjs_char*[argc]();', 1)

    # Expose getters on TVPWindowWindow
    old_wrecv = '\tvoid window_receive_event(SDL_Event event);'
    new_wrecv = '''\tvoid window_receive_event(SDL_Event event);
\tSDL_Window *GetSDLWindow() const { return this->window; }
\tSDL_Renderer *GetSDLRenderer() const { return this->renderer; }
\tvoid ApplyLuminaStretchMode();'''
    assert old_wrecv in txt, "window_receive_event decl not found in SDLApplication.cpp"
    txt = txt.replace(old_wrecv, new_wrecv, 1)

    # Keep an unfinished window out of the global list. SDL initialization can
    # throw, and C++ will not call this class's destructor if construction fails.
    early_window_link = """\tthis->_nextWindow = nullptr;
\tthis->_prevWindow = _lastWindowWindow;
\t_lastWindowWindow = this;
\tif (this->_prevWindow)
\t{
\t\tthis->_prevWindow->_nextWindow = this;
\t}
\tif (!_currentWindowWindow)
\t{
\t\t_currentWindowWindow = this;
\t}
"""
    assert early_window_link in txt, "Window list setup not found in TVPWindowWindow constructor"
    txt = txt.replace(early_window_link, '', 1)

    # Release the SDL window on explicit graphics initialization errors.
    old_gl_error = '\t\t\tTVPThrowExceptionMessage(TJS_W("Cannot create SDL context: %1"), ttstr(SDL_GetError()));'
    new_gl_error = """\t\t\tconst ttstr message(SDL_GetError());
\t\t\tSDL_DestroyWindow(this->window);
\t\t\tthis->window = nullptr;
\t\t\tTVPThrowExceptionMessage(TJS_W("Cannot create SDL context: %1"), message);"""
    assert old_gl_error in txt, "SDL context failure handler not found"
    txt = txt.replace(old_gl_error, new_gl_error, 1)

    old_bitmap_init = """\t\tthis->bitmapCompletion = new TVPSDLBitmapCompletion();
\t\tif (!this->renderer)
\t\t{
\t\t\tthis->surface = SDL_GetWindowSurface(this->window);
\t\t\tif (!this->surface)
\t\t\t{
\t\t\t\tTVPAddLog(ttstr("Cannot get surface from SDL window: ") + ttstr(SDL_GetError()));
\t\t\t}
\t\t\tthis->bitmapCompletion->surface = this->surface;
\t\t}
\t\tif (!this->renderer && !this->surface)
\t\t{
\t\t\tTVPThrowExceptionMessage(TJS_W("Cannot get surface or renderer from SDL window"));
\t\t}"""
    new_bitmap_init = """\t\tif (!this->renderer)
\t\t{
\t\t\tthis->surface = SDL_GetWindowSurface(this->window);
\t\t\tif (!this->surface)
\t\t\t{
\t\t\t\tconst ttstr message(SDL_GetError());
\t\t\t\tSDL_DestroyWindow(this->window);
\t\t\t\tthis->window = nullptr;
\t\t\t\tTVPThrowExceptionMessage(TJS_W("Cannot get surface or renderer from SDL window: %1"), message);
\t\t\t}
\t\t}
\t\tthis->bitmapCompletion = new TVPSDLBitmapCompletion();
\t\tif (this->surface) this->bitmapCompletion->surface = this->surface;"""
    assert old_bitmap_init in txt, "SDL bitmap initialization block not found"
    txt = txt.replace(old_bitmap_init, new_bitmap_init, 1)

    # Publish the window and notify the host only after SDL setup succeeded.
    old_addwin = '\tApplication->AddWindow(this);\n}'
    new_addwin = '\tApplication->AddWindow(this);\n' + early_window_link + '''\tif (this->window)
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
\t\t\telse if (!::Application->IsTarminate() && !g_lumina_krkr_ui_ready.load()
\t\t\t\t&& g_lumina_krkr_window_deadline != LuminaStartupClock::time_point{})
\t\t\t{
\t\t\t\tconst auto now = LuminaStartupClock::now();
\t\t\t\tSDL_Window *window = _currentWindowWindow ? _currentWindowWindow->GetSDLWindow() : nullptr;
\t\t\t\t// UIKit may not have attached the SDL window to a scene during its
\t\t\t\t// constructor. Give the host another chance on the event loop.
\t\t\t\tif (window && now >= g_lumina_krkr_next_window_probe)
\t\t\t\t{
\t\t\t\t\tg_lumina_krkr_next_window_probe = now + std::chrono::milliseconds(150);
\t\t\t\t\tif (auto cb = g_lumina_win_cb.load()) cb((void *)window);
\t\t\t\t}
\t\t\t\tif (lumina_krkr_window_timed_out(now))
\t\t\t\t{
\t\t\t\t\tlumina_krkr_record_error(window
\t\t\t\t\t\t? "[K12] SDL 已创建游戏窗口，但 12 秒内未能显示 UIKit 窗口。"
\t\t\t\t\t\t: "[K12] 进入事件循环后 12 秒内未创建 SDL 游戏窗口。");
\t\t\t\t\tTVPTerminateAsync(1);
\t\t\t\t}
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
\tg_lumina_krkr_ui_ready.store(false);
\tg_lumina_krkr_window_deadline = {};
\tg_lumina_krkr_next_window_probe = {};
\tlumina_krkr_clear_logs();
\tlumina_krkr_reset_xp3filter();
\t// Also cover partial initialization paths where shutdown couldn't run.
\tlumina_krkr_reset_ncbind_classes();
\tlumina_krkr_reset_script_engine_state();
\tTVPSetDefaultReadEncoding(TJS_W("UTF-8"));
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

extern "C" void lumina_krkr_mark_window_ready(void)
{
\tg_lumina_krkr_ui_ready.store(true);
}

extern "C" void lumina_krkr_set_startup_callback(LuminaKrkrStartupCallback cb)
{
\tg_lumina_startup_cb.store(cb);
}

extern "C" void lumina_krkr_report_startup_stage(LuminaKrkrStartupStage stage)
{
\tif (auto cb = g_lumina_startup_cb.load()) cb(stage);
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
\t\tlumina_krkr_report_startup_stage(LuminaKrkrStartupArguments);
\t\tkrkrsdl2_pre_init_platform();
\t\tkrkrsdl2_convert_set_args(argc, argv);
\t\tlumina_krkr_report_startup_stage(LuminaKrkrStartupPlatform);
\t\tif (!krkrsdl2_init_platform())
\t\t{
\t\t\tif (!::Application->IsTarminate() && !g_lumina_krkr_ui_ready.load())
\t\t\t{
\t\t\t\tlumina_krkr_report_startup_stage(LuminaKrkrStartupEventLoop);
\t\t\t\tg_lumina_krkr_window_deadline = LuminaStartupClock::now() + std::chrono::seconds(12);
\t\t\t}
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
  -DCMAKE_C_FLAGS=-gline-tables-only \
  -DCMAKE_CXX_FLAGS=-gline-tables-only \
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
